import Foundation
import ServerCore

/// フック：利用者が決めたコマンドを、道具を使う前・後や、返事が終わったときに動かす（Windows 版と同じ形）
///
/// コマンドは /bin/sh で動き、標準入力に JSON（何が起きたか）を受け取る。
/// 道具の前のフックが終了コード 2 で終われば、道具を使わずに止める（標準エラーの文を AI に伝える）
public enum HookEvent: String, Codable, Sendable, CaseIterable {
    /// 道具を使う前（終了コード 2 で止められる）
    case beforeTool
    /// 道具を使った後（終了コード 2 なら、標準エラーの文を結果に足して AI に伝える）
    case afterTool
    /// 返事が終わったとき
    case stop
}

public struct Hook: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var event: HookEvent
    /// 対象の道具（空か * ならすべて。「,」で区切る。「mcp_*」のように終わりに * で前方一致）
    public var tools: String
    public var command: String
    public var enabled: Bool

    public init(event: HookEvent = .beforeTool, tools: String = "", command: String, enabled: Bool = true) {
        self.event = event; self.tools = tools; self.command = command; self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case event, tools, command, enabled }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        event = (try? c.decodeIfPresent(HookEvent.self, forKey: .event)) ?? .beforeTool
        tools = try c.decodeIfPresent(String.self, forKey: .tools) ?? ""
        command = try c.decode(String.self, forKey: .command)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(event, forKey: .event); try c.encode(tools, forKey: .tools)
        try c.encode(command, forKey: .command); try c.encode(enabled, forKey: .enabled)
    }
    // id は画面で並べるためだけ。比べるときは中身で
    public static func == (a: Hook, b: Hook) -> Bool {
        a.event == b.event && a.tools == b.tools && a.command == b.command && a.enabled == b.enabled
    }

    public func matches(_ e: HookEvent, tool: String) -> Bool {
        guard enabled, event == e, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let t = tools.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t == "*" || e == .stop { return true }
        return t.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.contains { p in
            p.hasSuffix("*") ? tool.hasPrefix(String(p.dropLast())) : p == tool
        }
    }
}

public enum Hooks {
    /// 時間の上限（秒）
    public static let timeout: Double = 60

    public struct Outcome: Sendable, Equatable {
        /// 止める理由（道具の前のフックが 2 で終わった）
        public var blocked: String?
        /// AI に伝えること（道具の後のフックが 2 で終わった）
        public var feedback: [String] = []
    }

    /// 合うフックを順に動かす
    public static func run(_ hooks: [Hook], _ event: HookEvent, tool: String, payload: JSON, cwd: URL?) async -> Outcome {
        var out = Outcome()
        for h in hooks where h.matches(event, tool: tool) {
            guard let (code, stderr) = try? await exec(h.command, payload: payload, cwd: cwd) else { continue }
            guard code == 2 else { continue }
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "A hook stopped this." : stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if event == .beforeTool { out.blocked = msg; return out }
            out.feedback.append(msg)
        }
        return out
    }

    /// 何が起きたかを JSON にする
    public static func payload(_ event: HookEvent, tool: String, args: JSON, result: String?, conversation: String, workspace: URL?) -> JSON {
        var o: [String: JSON] = ["event": .string(event.rawValue), "tool": .string(tool), "arguments": args,
                                 "conversation": .string(conversation), "workspace": workspace.map { .string($0.path) } ?? .null]
        if let r = result { o["result"] = .string(String(r.prefix(20_000))) }
        return .object(o)
    }

    static func exec(_ command: String, payload: JSON, cwd: URL?) async throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        if let d = cwd, (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { p.currentDirectoryURL = d }
        let input = Pipe(), errors = Pipe()
        p.standardInput = input; p.standardOutput = FileHandle.nullDevice; p.standardError = errors
        // 相手が先に終わったときに、書き込みでアプリごと落ちないようにする
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let collected = Collector()
        errors.fileHandleForReading.readabilityHandler = { h in collected.add(h.availableData) }
        return try await withCheckedThrowingContinuation { cont in
            let once = Once()
            p.terminationHandler = { proc in
                errors.fileHandleForReading.readabilityHandler = nil
                collected.add(errors.fileHandleForReading.readDataToEndOfFile())
                if once.claim() { cont.resume(returning: (proc.terminationStatus, collected.text(4000))) }
            }
            do { try p.run() } catch { if once.claim() { cont.resume(throwing: error) }; return }
            let data = Data(payload.text.utf8)
            DispatchQueue.global().async {
                try? input.fileHandleForWriting.write(contentsOf: data)
                try? input.fileHandleForWriting.close()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard p.isRunning else { return }
                p.terminate()
                if once.claim() { cont.resume(throwing: ToolError("The hook took longer than \(Int(timeout)) seconds.")) }
            }
        }
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock(); private var data = Data()
        func add(_ d: Data) { lock.withLock { if data.count < 64 * 1024 { data.append(d) } } }
        func text(_ n: Int) -> String { lock.withLock { String(String(decoding: data, as: UTF8.self).prefix(n)) } }
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }
}
