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
    static let color = isatty(1) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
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
}
