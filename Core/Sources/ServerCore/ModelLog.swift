import Foundation

/// モデルを降ろした理由（記録と /api/v1/status の last_unload に出す）
public enum UnloadReason: String, Sendable, Equatable {
    /// しばらく使っていない
    case idle
    /// 別のモデルに入れ替えるため
    case replaced
    /// アプリの画面・API で頼まれた（終了を含む）
    case requested
    /// macOS がメモリの圧迫を知らせた
    case memoryPressure = "memory_pressure"
    /// スワップへ書き出していた
    case swapping
    /// 読み込んでからスワップが増えた
    case swapGrew = "swap_grew"
    /// スワップ・メモリの保護で止まったままだった
    case protection

    /// Mac を守るために降ろしたか（このあとしばらく、ほかのアプリの頼みで読み込み直さない）
    public var isProtective: Bool { switch self { case .idle, .replaced, .requested: false; default: true } }
}

/// 最後に降ろしたときのこと
public struct LastUnload: Sendable, Equatable {
    public var models: [String]
    public var reason: UnloadReason
    /// そのときの空き・スワップなど
    public var detail: String
    public var at: Date
    public init(models: [String], reason: UnloadReason, detail: String, at: Date) { self.models = models; self.reason = reason; self.detail = detail; self.at = at }
}

/// モデルの読み込み・待ち・降ろしの記録（1 行 1 件の文字のファイル）。モデルの名前と理由だけを書き、会話の中身は書かない。
/// 大きくなったら 1 つ前の分だけ残して新しくする
public final class ModelLog: @unchecked Sendable {
    public let url: URL
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "lisorizon.model-log", qos: .utility)

    public init(url: URL, maxBytes: Int = 1_000_000) { self.url = url; self.maxBytes = maxBytes }

    /// 1 つ前の分の場所（models.log → models.1.log）
    public var previous: URL { url.deletingPathExtension().appendingPathExtension("1." + url.pathExtension) }

    public func write(_ text: String, at date: Date = Date()) {
        queue.async { [self] in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let line = Data("\(f.string(from: date)) \(text.replacingOccurrences(of: "\n", with: " "))\n".utf8)
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
            if size > 0, size + line.count > maxBytes {
                try? fm.removeItem(at: previous)
                try? fm.moveItem(at: url, to: previous)
            }
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
        }
    }
    /// 書き終わるのを待つ（試験・終了のとき）
    public func flush() { queue.sync {} }

    // 行の形（Mac 版と Windows 版で同じにする）

    public static func waiting(_ model: String, _ reason: LoadQueue.Reason, needGB: Double?, freeGB: Double?) -> String {
        var s = "wait model=\(model) reason=\(reason.rawValue)"
        if let needGB { s += String(format: " need_gb=%.1f", needGB) }
        if let freeGB { s += String(format: " free_gb=%.1f", freeGB) }
        return s
    }
    public static func loaded(_ model: String, waited: Double, took: Double, freeGB: Double?) -> String {
        "load model=\(model) waited_s=\(Int(waited)) took_s=\(Int(took))" + (freeGB.map { String(format: " free_gb=%.1f", $0) } ?? "")
    }
    public static func failed(_ model: String, waited: Double, why: String) -> String { "fail model=\(model) waited_s=\(Int(waited)) why=\(why)" }
    public static func unloaded(_ u: LastUnload) -> String {
        "unload model=\(u.models.joined(separator: ",")) reason=\(u.reason.rawValue)" + (u.detail.isEmpty ? "" : " \(u.detail)")
    }
}
