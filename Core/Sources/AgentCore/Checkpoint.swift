import Foundation
import ServerCore

/// ファイルの変更の控え（チェックポイント。Windows 版と同じ考え方）
///
/// 頼みごとに、AI が道具でファイルを変える前の中身を残す。
/// 「この頼みの前に戻す」で、逆の順に戻す。コマンド（run_command）による変更は追えない
public enum Checkpoints {
    /// 控えを取るファイルの大きさの上限（これより大きいものは戻せない）
    static let maxBlob = 200 * 1024 * 1024

    enum Op: Codable, Equatable {
        /// ファイルを書く前。blob はもとの中身の控え（nil はもとは無かった）
        case file(path: String, blob: String?, tooLarge: Bool)
        /// 動かした
        case moved(from: String, to: String)
        /// 新しく作ったフォルダ
        case madeDir(path: String)
    }

    public static var root: URL { Paths.checkpoints }
    static func convDir(_ conv: UUID, _ base: URL) -> URL { base.appending(path: conv.uuidString) }
    static func turnDir(_ conv: UUID, _ turn: UUID, _ base: URL) -> URL { convDir(conv, base).appending(path: turn.uuidString) }

    static func readOps(_ dir: URL) -> [Op] {
        (try? Data(contentsOf: dir.appending(path: "manifest.json"))).flatMap { try? JSONDecoder().decode([Op].self, from: $0) } ?? []
    }

    /// 1 つの頼みのあいだに、変える前の中身を残すもの
    public final class Recorder: @unchecked Sendable {
        let dir: URL
        private let lock = NSLock()
        private var seen: Set<String> = []
        private var ops: [Op]

        public convenience init(conversation: UUID, turn: UUID, root: URL = Checkpoints.root) { self.init(dir: Checkpoints.turnDir(conversation, turn, root)) }
        init(dir: URL) { self.dir = dir; ops = Checkpoints.readOps(dir) }

        private func push(_ op: Op) {
            lock.withLock {
                ops.append(op)
                if let d = try? JSONEncoder().encode(ops) { try? Paths.writePrivate(d, to: dir.appending(path: "manifest.json")) }
            }
        }
        private func firstTime(_ p: String) -> Bool { lock.withLock { seen.insert(p).inserted } }

        /// まだ無いフォルダを、上から順に記す
        private func missingDirs(_ d: URL?) {
            guard var x = d?.standardizedFileURL else { return }
            var missing: [URL] = []
            while !FileManager.default.fileExists(atPath: x.path), x.path != "/" {
                missing.append(x)
                x = x.deletingLastPathComponent()
            }
            for m in missing.reversed() where firstTime(m.path) { push(.madeDir(path: m.path)) }
        }

        /// ファイルを書く・書き換える前に呼ぶ
        public func beforeWrite(_ url: URL) {
            let p = url.standardizedFileURL
            missingDirs(p.deletingLastPathComponent())
            guard firstTime(p.path) else { return }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: p.path, isDirectory: &isDir), !isDir.boolValue {
                let size = (try? FileManager.default.attributesOfItem(atPath: p.path)[.size] as? Int) ?? 0
                if size > Checkpoints.maxBlob { push(.file(path: p.path, blob: nil, tooLarge: true)); return }
                let name = "\(lock.withLock { ops.count }).bin"
                let blobs = dir.appending(path: "blobs")
                try? FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
                if (try? FileManager.default.copyItem(at: p, to: blobs.appending(path: name))) != nil {
                    push(.file(path: p.path, blob: name, tooLarge: false))
                }
            } else if !FileManager.default.fileExists(atPath: p.path) {
                push(.file(path: p.path, blob: nil, tooLarge: false))
            }
        }
        /// 動かす前に呼ぶ
        public func beforeMove(_ from: URL, _ to: URL) {
            missingDirs(to.standardizedFileURL.deletingLastPathComponent())
            push(.moved(from: from.standardizedFileURL.path, to: to.standardizedFileURL.path))
        }
        /// フォルダを作る前に呼ぶ
        public func beforeMakeDir(_ url: URL) { missingDirs(url) }
    }

    /// 控えのある頼み（発言の id）
    public static func turns(_ conv: UUID, root: URL = root) -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(at: convDir(conv, root), includingPropertiesForKeys: nil)) ?? [])
            .filter { !readOps($0).isEmpty }
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
    }

    /// 戻した結果
    public struct Restored: Sendable, Equatable {
        /// 戻したファイル・フォルダの数
        public var changed = 0
        /// 戻せなかったもの
        public var failed: [String] = []
    }

    /// 頼みを新しいものから逆の順に戻し、控えを消す。turns は会話の順（古い順）
    public static func restore(_ conv: UUID, turns: [UUID], root: URL = root) -> Restored {
        var r = Restored()
        for turn in turns.reversed() {
            let dir = turnDir(conv, turn, root)
            for op in readOps(dir).reversed() {
                do { if try undo(op, dir) { r.changed += 1 } } catch { r.failed.append("\(error)") }
            }
            try? FileManager.default.removeItem(at: dir)
        }
        return r
    }

    static func undo(_ op: Op, _ dir: URL) throws -> Bool {
        let fm = FileManager.default
        switch op {
        case .file(let path, let blob?, _):
            let u = URL(fileURLWithPath: path)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: path) { try fm.removeItem(at: u) }
            try fm.copyItem(at: dir.appending(path: "blobs").appending(path: blob), to: u)
            return true
        case .file(let path, nil, true):
            throw ToolError("\(path): too large to restore")
        case .file(let path, nil, false):
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue { try fm.removeItem(atPath: path); return true }
            return false
        case .moved(let from, let to):
            guard fm.fileExists(atPath: to) else { return false }
            if fm.fileExists(atPath: from) { throw ToolError("\(from): already exists") }
            try? fm.createDirectory(at: URL(fileURLWithPath: from).deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(atPath: to, toPath: from)
            return true
        case .madeDir(let path):
            // 空のときだけ消す（あとから人が入れたものは消さない）
            guard ((try? fm.contentsOfDirectory(atPath: path)) ?? ["x"]).isEmpty else { return false }
            return (try? fm.removeItem(atPath: path)) != nil
        }
    }

    /// 控えを捨てる（戻さない）
    public static func discard(_ conv: UUID, turns: [UUID], root: URL = root) {
        for t in turns { try? FileManager.default.removeItem(at: turnDir(conv, t, root)) }
    }
    /// 会話を消したとき
    public static func deleteAll(_ conv: UUID, root: URL = root) { try? FileManager.default.removeItem(at: convDir(conv, root)) }
}
