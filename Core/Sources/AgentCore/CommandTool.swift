import Foundation
import ServerCore

/// コマンドを囲い（macOS の sandbox）の中で動かす。書き込みは作業フォルダと一時フォルダだけ。ネットは設定でオンにしたときだけ
public enum Sandbox {
    public static func profile(network: Bool) -> String {
        var p = """
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write*
          (subpath (param "WORKSPACE"))
          (subpath "/private/tmp") (subpath "/private/var/folders")
          (literal "/dev/null") (literal "/dev/zero") (literal "/dev/stdout") (literal "/dev/stderr") (literal "/dev/dtracehelper")
          (regex #"^/dev/tty") (regex #"^/dev/fd/"))
        """
        // この Mac の中の受け口（lisorizon の API など）にも、外にもつながせない
        if !network { p += "\n(deny network-outbound (remote ip))" }
        return p
    }

    public struct Result: Sendable { public var output: String; public var status: Int32; public var timedOut: Bool }

    public static func run(_ command: String, in dir: URL, network: Bool, timeout: Int, maxOutput: Int = 64 * 1024) async throws -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", profile(network: network), "-D", "WORKSPACE=\(dir.path)", "/bin/zsh", "-c", command]
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "dumb"; env["NO_COLOR"] = "1"; env["GIT_PAGER"] = "cat"; env["PAGER"] = "cat"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        let buffer = Buffer(limit: maxOutput)
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { buffer.append(d) }
        }
        let done = Flag()
        try p.run()
        let pid = p.processIdentifier
        let killer = Task {
            try? await Task.sleep(for: .seconds(timeout))
            if p.isRunning { done.set(); kill(-pid, SIGTERM); p.terminate(); try? await Task.sleep(for: .seconds(2)); if p.isRunning { kill(pid, SIGKILL) } }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async { p.waitUntilExit(); c.resume() }
            }
        } onCancel: { p.terminate() }
        killer.cancel()
        pipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? pipe.fileHandleForReading.readToEnd() { buffer.append(rest) }
        try Task.checkCancellation()
        return Result(output: buffer.text, status: p.terminationStatus, timedOut: done.value)
    }

    final class Buffer: @unchecked Sendable {
        private let lock = NSLock(); private var data = Data(); private var dropped = 0; let limit: Int
        init(limit: Int) { self.limit = limit }
        func append(_ d: Data) {
            lock.withLock {
                data.append(d)
                // 長すぎる出力は、頭と終わりを残す
                if data.count > limit * 2 { dropped += data.count - limit; data = data.prefix(limit / 2) + data.suffix(limit / 2) }
            }
        }
        var text: String {
            lock.withLock {
                let s = String(decoding: data, as: UTF8.self)
                return dropped > 0 ? s + "\n…(\(dropped) bytes of output omitted)" : s
            }
        }
    }
    final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        func set() { lock.withLock { v = true } }
        var value: Bool { lock.withLock { v } }
    }
}

public struct RunCommandTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(
        name: "run_command",
        description: "Run a shell command (zsh) in the work folder, for example to build, test, or use git. It can write only inside the work folder. Do not start servers or commands that never end.",
        parameters: .object(["type": .string("object"),
                             "properties": .object(["command": .object(["type": .string("string"), "description": .string("The command to run.")])]),
                             "required": .array([.string("command")])]),
        risk: .execute)
    public func summary(_ a: JSON) -> String { AgentRunner.say("コマンド", "Command") + "：" + (a["command"]?.string ?? "") }
    public func preview(_ a: JSON, _ ctx: ToolContext) async -> String? { a["command"]?.string }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let cmd = a["command"]?.string, !cmd.trimmingCharacters(in: .whitespaces).isEmpty else { throw ToolError("command is required.") }
        guard ctx.mode == .work, let dir = ctx.workspace else { throw ToolError("Commands can run only in work mode.") }
        let r = try await Sandbox.run(cmd, in: dir, network: ctx.config.agent.commandNetwork, timeout: ctx.config.agent.commandTimeout)
        var out = r.output.isEmpty ? "(no output)" : r.output
        if r.timedOut { out += "\n(stopped: took longer than \(ctx.config.agent.commandTimeout) seconds)" }
        out += "\n(exit code \(r.status))"
        return ToolOutput(out)
    }
}
