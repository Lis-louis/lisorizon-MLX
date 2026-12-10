import AgentCore
import AppKit
import Foundation
import ServerCore

/// 言葉（Mac の言語が日本語なら日本語）
func L(_ ja: String, _ en: String) -> String { AgentRunner.say(ja, en) }

struct CLIError: Error, CustomStringConvertible {
    var description: String
    var code: Int32 = 1
    init(_ d: String, code: Int32 = 1) { description = d; self.code = code }
}

/// アプリの API につなぐ。動いていなければ起こす
enum Connection {
    static let bundleID = "com.lisorizon.mlx"

    static func connect(_ config: AppConfig, launch: Bool) async throws -> APIClient {
        let token = (try? String(contentsOf: Paths.cliToken, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        var client = APIClient(port: config.api.port, token: token)
        if await client.reachable() { return client }
        guard launch else {
            throw CLIError(L("lisorizon-MLX の API につながりません。アプリを開いて「ほかのアプリから使う」をオンにするか、lisorizon serve を実行してください。",
                             "Can't reach the lisorizon-MLX API. Open the app and turn on \"Allow other apps\", or run lisorizon serve."))
        }
        try start()
        Terminal.note(L("lisorizon-MLX を起こしています…", "Starting lisorizon-MLX…"))
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(500))
            // 初めて起こしたときは、鍵のファイルがあとからできる
            let t = (try? String(contentsOf: Paths.cliToken, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            if t != client.token { client = APIClient(port: config.api.port, token: t) }
            if await client.reachable() { return client }
        }
        throw CLIError(L("lisorizon-MLX が API を始めませんでした。ポート \(config.api.port) がほかで使われていないか確かめてください。",
                         "lisorizon-MLX didn't start the API. Check that port \(config.api.port) is free."))
    }

    /// アプリが動いていれば API を始めてもらい、動いていなければ窓を出さずに起こす
    static func start() throws {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            DistributedNotificationCenter.default().postNotificationName(.init("com.lisorizon.mlx.serve"), object: nil, userInfo: nil, deliverImmediately: true)
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // CLI はアプリの中（Contents/MacOS）にある。その場所のアプリを優先する
        let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let app = me.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if app.pathExtension == "app" { p.arguments = ["-g", "-j", app.path, "--args", "-serve", "YES", "-hidden", "YES"] }
        else { p.arguments = ["-g", "-j", "-b", bundleID, "--args", "-serve", "YES", "-hidden", "YES"] }
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CLIError(L("lisorizon-MLX のアプリが見つかりません。アプリケーションに入れてから、もう一度試してください。", "The lisorizon-MLX app was not found. Put it in Applications and try again.")) }
    }

    /// 使うモデルを決める：指定 → 設定の前のモデル → 最後に使ったモデル → 読み込み済みの最初
    static func model(_ client: APIClient, wanted: String?) async throws -> String {
        if let wanted, !wanted.isEmpty { return wanted }
        let s = try await client.get("/api/v1/status")
        guard case .array(let models)? = s["models"] else { throw CLIError("bad status") }
        let loaded = models.filter { ["loaded", "busy"].contains($0["state"]?.string ?? "") }.compactMap { $0["id"]?.string }
        if let r = s["recent"]?.string { return r }
        if let first = loaded.first { return first }
        if let m = ConfigFile.load()?.chat.model, models.contains(where: { $0["id"]?.string == m }) { return m }
        throw CLIError(L("読み込んだモデルがありません。lisorizon models で一覧を見て、lisorizon models load <名前> で読み込むか、-m <名前> で選んでください。",
                         "No model is loaded. See lisorizon models, then run lisorizon models load <name> or pass -m <name>."))
    }
}

/// 端末への表示
enum Terminal {
    /// NO_COLOR があれば色なし。CLICOLOR_FORCE=1 なら、パイプでも色をつける（試験用）
    static let color = ProcessInfo.processInfo.environment["NO_COLOR"] == nil
        && (isatty(1) == 1 || (ProcessInfo.processInfo.environment["CLICOLOR_FORCE"].map { $0 != "0" } ?? false))
    static let interactive = isatty(0) == 1
    static func paint(_ s: String, _ code: String) -> String { color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    static func dim(_ s: String) -> String { paint(s, "2") }
    static func bold(_ s: String) -> String { paint(s, "1") }
    static func green(_ s: String) -> String { paint(s, "32") }
    static func red(_ s: String) -> String { paint(s, "31") }
    static func yellow(_ s: String) -> String { paint(s, "33") }
    static func cyan(_ s: String) -> String { paint(s, "36") }

    static func out(_ s: String) { FileHandle.standardOutput.write(Data(s.utf8)) }
    static func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
    static func note(_ s: String) { err(dim(s)) }

    static func diff(_ d: String) -> String {
        d.components(separatedBy: "\n").map { l in
            if l.hasPrefix("+"), !l.hasPrefix("+++") { return green(l) }
            if l.hasPrefix("-"), !l.hasPrefix("---") { return red(l) }
            if l.hasPrefix("@@") { return cyan(l) }
            return l
        }.joined(separator: "\n")
    }

    /// 端末から 1 行読む（標準入力が端末でなくても /dev/tty から）
    static func ask(_ prompt: String) -> String? {
        err(prompt)
        if interactive { return readLine() }
        guard let tty = FileHandle(forReadingAtPath: "/dev/tty") else { return nil }
        var line = Data()
        while true {
            let d = tty.readData(ofLength: 1)
            if d.isEmpty || d == Data([0x0A]) { break }
            line.append(d)
        }
        return String(decoding: line, as: UTF8.self)
    }
    static var hasTTY: Bool { interactive || FileHandle(forReadingAtPath: "/dev/tty") != nil }

    /// 同じ行で 1 行読む（印のすぐ後ろに打つ）
    static func askInline(_ prompt: String) -> String? {
        FileHandle.standardError.write(Data(prompt.utf8))
        if interactive { return readLine() }
        guard let tty = FileHandle(forReadingAtPath: "/dev/tty") else { return nil }
        var line = Data()
        while true {
            let d = tty.readData(ofLength: 1)
            if d.isEmpty || d == Data([0x0A]) { break }
            line.append(d)
        }
        return String(decoding: line, as: UTF8.self)
    }

    // MARK: 見た目（枠・線・アクセントの色・鈴のくるくる。Windows 版と同じ）

    /// lisorizon の色（青紫）
    static func accent(_ s: String) -> String { paint(s, "38;2;125;135;255") }
    static func gray(_ s: String) -> String { paint(s, "38;2;140;140;150") }
    static func rgb(_ s: String, _ r: Int, _ g: Int, _ b: Int) -> String { paint(s, "38;2;\(r);\(g);\(b)") }
    /// 鈴の金色・桜色・水色・若葉色
    static func gold(_ s: String) -> String { rgb(s, 245, 196, 92) }
    static func pink(_ s: String) -> String { rgb(s, 255, 143, 186) }
    static func sky(_ s: String) -> String { rgb(s, 110, 200, 240) }
    static func leaf(_ s: String) -> String { rgb(s, 150, 210, 130) }

    /// 青紫から桜色へ、1 文字ずつ色を変える（太字）
    static func gradient(_ s: String) -> String {
        guard color else { return s }
        let chars = Array(s), n = Double(max(chars.count, 2) - 1)
        var out = ""
        for (i, c) in chars.enumerated() {
            let t = Double(i) / n
            func mix(_ a: Double, _ b: Double) -> Int { Int(a + (b - a) * t) }
            out += "\u{1B}[1;38;2;\(mix(125, 255));\(mix(135, 143));\(mix(255, 186))m\(c)"
        }
        return out + "\u{1B}[0m"
    }

    /// 端末の幅（分からなければ 80）
    static var width: Int {
        var w = winsize()
        if ioctl(2, TIOCGWINSZ, &w) == 0, w.ws_col >= 20 { return Int(w.ws_col) }
        if let c = ProcessInfo.processInfo.environment["COLUMNS"].flatMap(Int.init), c >= 20 { return c }
        return 80
    }

    /// 表示の幅（全角は 2）
    static func cols(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { n, c in
            let u = c.value
            if (0x300...0x36F).contains(u) || u == 0xFE0F || u == 0x200D { return n }
            let wide = (0x1100...0x115F).contains(u) || (0x2E80...0xA4CF).contains(u) || (0xAC00...0xD7A3).contains(u) || (0xF900...0xFAFF).contains(u)
                || (0xFE30...0xFE4F).contains(u) || (0xFF00...0xFF60).contains(u) || (0xFFE0...0xFFE6).contains(u) || (0x1F300...0x1FAFF).contains(u)
            return n + (wide ? 2 : 1)
        }
    }

    /// 幅に収まるように切る
    static func fit(_ s: String, _ max: Int) -> String {
        guard cols(s) > max else { return s }
        var out = "", w = 0
        for c in s {
            let cw = cols(String(c))
            if w + cw + 1 > max { break }
            out.append(c); w += cw
        }
        return out + "…"
    }

    /// 角の丸い枠（行は、色をつける前の文と、つけた後の文の組）
    static func boxed(_ lines: [(plain: String, shown: String)], _ color: (String) -> String) -> String {
        let inner = min(max(lines.map { cols($0.plain) }.max() ?? 0, 20), max(width - 4, 20))
        var s = color("╭" + String(repeating: "─", count: inner + 2) + "╮") + "\n"
        for l in lines {
            var plain = l.plain, shown = l.shown
            if cols(plain) > inner { plain = fit(plain, inner); shown = plain }
            s += color("│") + " " + shown + String(repeating: " ", count: max(0, inner - cols(plain))) + " " + color("│") + "\n"
        }
        return s + color("╰" + String(repeating: "─", count: inner + 2) + "╯")
    }

    /// 端末いっぱいの細い線
    /// 端末いっぱいの細い線（薄い青紫から薄い桜色へ）
    static var rule: String {
        let n = max(width - 1, 1)
        guard color else { return String(repeating: "─", count: n) }
        var out = ""
        for i in 0..<n {
            let t = Double(i) / Double(max(n, 1))
            func mix(_ a: Double, _ b: Double) -> Int { Int(a + (b - a) * t) }
            out += "\u{1B}[38;2;\(mix(85, 170));\(mix(90, 100));\(mix(170, 130))m─"
        }
        return out + "\u{1B}[0m"
    }
}

/// 考えている間に回す印：鈴が鳴って、音が広がる
final class Spinner: @unchecked Sendable {
    static let frames = ["     ", " ·   ", " ·∘  ", " ·∘○ ", "  ∘○ ", "   ○ ", "     ", "     "]
    /// 波紋は 1 文字ずつ色を変える（桜・青紫・水色）
    static func ripple(_ f: String) -> String {
        f.enumerated().map { k, c in k % 3 == 1 ? Terminal.accent(String(c)) : k % 3 == 2 ? Terminal.sky(String(c)) : Terminal.pink(String(c)) }.joined()
    }
    private let lock = NSLock()
    private var stopped = false
    private let done = DispatchSemaphore(value: 0)

    /// 色が使えない（NO_COLOR・パイプ）ときは出さない
    static func start(_ label: String) -> Spinner? {
        // 端末に出すときだけ回す（ファイルやパイプに書くと行が残る）
        guard Terminal.color, isatty(2) == 1 else { return nil }
        let s = Spinner()
        Thread.detachNewThread {
            let t0 = Date()
            var i = 0
            while !s.lock.withLock({ s.stopped }) {
                let secs = Int(Date().timeIntervalSince(t0))
                let line = "\r\u{1B}[2K🔔" + ripple(frames[i % frames.count]) + " " + Terminal.gold(label) + " "
                    + Terminal.gray("(\(secs)s · " + L("Ctrl-C で止める", "Ctrl-C to stop") + ")")
                FileHandle.standardError.write(Data(line.utf8))
                i += 1
                Thread.sleep(forTimeInterval: 0.12)
            }
            FileHandle.standardError.write(Data("\r\u{1B}[2K".utf8))
            s.done.signal()
        }
        return s
    }

    /// 止めて、行を消す（消し終わるまで待つ）
    func stop() {
        let first = lock.withLock { defer { stopped = true }; return !stopped }
        if first { done.wait() }
    }
}
