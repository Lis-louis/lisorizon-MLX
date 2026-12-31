import Foundation
import ServerCore

/// MCP の道具をくれるものと話す。プログラムなら標準入出力（1 行 1 つの JSON-RPC）、url なら HTTP（Streamable HTTP）
public final class MCPClient: @unchecked Sendable {
    public static let protocolVersion = "2025-06-18"
    private var http: MCPHTTP?
    public let server: MCPServer
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var buffer = Data()
    private var closed = false

    public init(_ server: MCPServer) { self.server = server }

    public func start() async throws {
        if let url = server.httpURL {
            let h = try MCPHTTP(server: server, url: url)
            http = h
            let r = try await h.request(lock.withLock { defer { nextID += 1 }; return nextID }, method: "initialize", params: Self.initParams, timeout: 60)
            h.setVersion(r["protocolVersion"]?.string ?? Self.protocolVersion)
            try await h.notify(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
            return
        }
        guard !server.command.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ToolError("The MCP server \(server.name) has no command or address.")
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [server.command] + server.args
        var env = ProcessInfo.processInfo.environment
        // アプリから動かすと PATH が短いので、よく使う場所を足す
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        for (k, v) in server.env { env[k] = v }
        process.environment = env
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        // 相手が先に終わったときに、書き込みでアプリごと落ちないようにする
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; self?.fail(ToolError("The MCP server \(self?.server.name ?? "") stopped.")) } else { self?.receive(d) }
        }
        errors.fileHandleForReading.readabilityHandler = { h in _ = h.availableData }   // 読み捨てる（詰まらないように）
        process.terminationHandler = { [weak self] _ in self?.fail(ToolError("The MCP server \(self?.server.name ?? "") stopped.")) }
        try process.run()
        _ = try await request("initialize", Self.initParams)
        try send(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
    }

    static let initParams: JSON = .object([
        "protocolVersion": .string(protocolVersion),
        "capabilities": .object([:]),
        "clientInfo": .object(["name": .string("lisorizon-MLX"), "version": .string("1")]),
    ])

    public func stop() {
        if let h = http { h.close(); return }
        lock.withLock { closed = true }
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        fail(CancellationError())
    }

    /// 道具の一覧
    public func tools() async throws -> [MCPTool] {
        var out: [MCPTool] = [], cursor: String?
        repeat {
            let r = try await request("tools/list", cursor.map { .object(["cursor": .string($0)]) } ?? .object([:]))
            if case .array(let list)? = r["tools"] {
                for t in list {
                    guard let name = t["name"]?.string else { continue }
                    let readOnly = t["annotations"]?["readOnlyHint"] == .bool(true)
                    out.append(MCPTool(client: self, remoteName: name, description: t["description"]?.string ?? "",
                                       schema: t["inputSchema"] ?? .object(["type": .string("object")]), readOnly: readOnly))
                }
            }
            cursor = r["nextCursor"]?.string
        } while cursor != nil && out.count < 500
        return out
    }

    public func call(_ name: String, _ args: JSON) async throws -> String {
        let r = try await request("tools/call", .object(["name": .string(name), "arguments": args]))
        var text: [String] = []
        if case .array(let parts)? = r["content"] {
            for p in parts {
                switch p["type"]?.string {
                case "text": text.append(p["text"]?.string ?? "")
                case "resource": text.append(p["resource"]?["text"]?.string ?? "(resource)")
                case let t?: text.append("(\(t) content)")
                default: break
                }
            }
        }
        let joined = text.joined(separator: "\n")
        if r["isError"] == .bool(true) { throw ToolError(joined.isEmpty ? "The tool failed." : joined) }
        return joined
    }

    private func request(_ method: String, _ params: JSON, timeout: Double = 60) async throws -> JSON {
        let id: Int = lock.withLock { defer { nextID += 1 }; return nextID }
        if let h = http { return try await h.request(id, method: method, params: params, timeout: timeout) }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            self?.finish(id, .failure(ToolError("The MCP server did not answer in time.")))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSON, Error>) in
                let ok: Bool = lock.withLock { if closed { return false }; pending[id] = c; return true }
                guard ok else { c.resume(throwing: CancellationError()); return }
                do { try send(.object(["jsonrpc": .string("2.0"), "id": .int(id), "method": .string(method), "params": params])) }
                catch { finish(id, .failure(error)) }
            }
        } onCancel: { [weak self] in self?.finish(id, .failure(CancellationError())) }
    }

    private func send(_ message: JSON) throws {
        try input.fileHandleForWriting.write(contentsOf: Data((message.text + "\n").utf8))
    }

    private func finish(_ id: Int, _ r: Result<JSON, Error>) {
        let c = lock.withLock { pending.removeValue(forKey: id) }
        c?.resume(with: r)
    }

    private func fail(_ e: Error) {
        let all = lock.withLock { () -> [CheckedContinuation<JSON, Error>] in closed = true; defer { pending = [:] }; return Array(pending.values) }
        for c in all { c.resume(throwing: e) }
    }

    private func receive(_ d: Data) {
        let lines: [Data] = lock.withLock {
            buffer.append(d)
            var out: [Data] = []
            while let nl = buffer.firstIndex(of: 0x0A) {
                out.append(buffer[buffer.startIndex..<nl])
                buffer = Data(buffer[buffer.index(after: nl)...])
            }
            return out
        }
        for line in lines {
            guard let msg = JSON(text: String(decoding: line, as: UTF8.self)), case .int(let id)? = msg["id"] else { continue }
            if let e = msg["error"] { finish(id, .failure(ToolError(e["message"]?.string ?? "MCP error"))) }
            else if msg["method"] == nil { finish(id, .success(msg["result"] ?? .object([:]))) }
            else {
                // 相手からの頼み（使っていない）には「無い」と答える
                try? send(.object(["jsonrpc": .string("2.0"), "id": .int(id), "error": .object(["code": .int(-32601), "message": .string("not supported")])]))
            }
        }
    }
}

public struct MCPTool: AgentTool {
    let client: MCPClient
    public let remoteName: String
    public let spec: ToolSpec

    init(client: MCPClient, remoteName: String, description: String, schema: JSON, readOnly: Bool) {
        self.client = client; self.remoteName = remoteName
        // モデルのテンプレートが読める名前にする
        let raw = "\(client.server.name)_\(remoteName)"
        let safe = String(raw.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" }.prefix(64))
        spec = ToolSpec(name: safe, description: "[\(client.server.name)] " + description, parameters: schema, risk: readOnly ? .read : .execute)
    }
    public func summary(_ a: JSON) -> String { "MCP \(client.server.name)：\(remoteName)" }
    public func preview(_ a: JSON, _ ctx: ToolContext) async -> String? { a.text.count > 2000 ? String(a.text.prefix(2000)) + "…" : a.text }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput { ToolOutput(try await client.call(remoteName, a)) }
}

/// MCP を HTTP（Streamable HTTP）で使う。返事は JSON か、SSE（text/event-stream）
final class MCPHTTP: @unchecked Sendable {
    let url: URL
    let headers: [String: String]
    private let session: URLSession
    private let lock = NSLock()
    private var sessionID: String?
    private var version: String?

    init(server: MCPServer, url raw: String) throws {
        guard let u = URL(string: raw), let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http", u.host != nil else {
            throw ToolError("The MCP address \(raw) is not valid. It must start with https:// or http://.")
        }
        url = u
        var h: [String: String] = [:]
        for (k, v) in server.headers {
            let name = k.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }) else { throw ToolError("Bad header name: \(k)") }
            h[name] = v.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        headers = h
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 300
        session = URLSession(configuration: c)
    }

    func setVersion(_ v: String) { lock.withLock { version = v } }

    private func make(_ body: JSON) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        r.setValue("lisorizon-MLX", forHTTPHeaderField: "User-Agent")
        let (sid, ver) = lock.withLock { (sessionID, version) }
        if let sid { r.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        if let ver { r.setValue(ver, forHTTPHeaderField: "MCP-Protocol-Version") }
        r.httpBody = Data(body.text.utf8)
        return r
    }

    private func check(_ resp: URLResponse) throws -> HTTPURLResponse {
        guard let h = resp as? HTTPURLResponse else { throw ToolError("Could not reach the MCP server.") }
        if let sid = h.value(forHTTPHeaderField: "Mcp-Session-Id") { lock.withLock { sessionID = sid } }
        if h.statusCode == 401 || h.statusCode == 403 {
            throw ToolError("The MCP server refused access (\(h.statusCode)). Check the Authorization header or token.")
        }
        return h
    }

    func notify(_ msg: JSON) async throws {
        let (data, resp) = try await session.data(for: make(msg))
        let h = try check(resp)
        guard (200..<300).contains(h.statusCode) else {
            throw ToolError("The MCP server answered \(h.statusCode): \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
    }

    func request(_ id: Int, method: String, params: JSON, timeout: Double) async throws -> JSON {
        let msg = JSON.object(["jsonrpc": .string("2.0"), "id": .int(id), "method": .string(method), "params": params])
        return try await withThrowingTaskGroup(of: JSON.self) { g in
            g.addTask { try await self.send(id, msg) }
            g.addTask { try await Task.sleep(for: .seconds(timeout)); throw ToolError("The MCP server did not answer in time.") }
            let r = try await g.next()!
            g.cancelAll()
            return r
        }
    }

    private func send(_ id: Int, _ msg: JSON) async throws -> JSON {
        let (bytes, resp) = try await session.bytes(for: make(msg))
        let h = try check(resp)
        guard (200..<300).contains(h.statusCode) else {
            var body = Data()
            for try await b in bytes { body.append(b); if body.count > 300 { break } }
            throw ToolError("The MCP server answered \(h.statusCode): \(String(decoding: body.prefix(300), as: UTF8.self))")
        }
        if h.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/event-stream") == true {
            var data: [String] = []
            for try await line in bytes.lines {
                // URLSession の lines は空の行を飛ばすので、data: が来るたびに読めるか試す
                if line.hasPrefix("data:") {
                    data.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                    if let m = JSON(text: data.joined(separator: "\n")) {
                        data = []
                        if case .int(let got)? = m["id"], got == id, m["method"] == nil { return try Self.answer(m) }
                    }
                } else if line.hasPrefix("event:") || line.hasPrefix("id:") || line.hasPrefix(":") {
                    data = []
                }
            }
            throw ToolError("The MCP server closed the stream without answering.")
        }
        var body = Data()
        for try await b in bytes { body.append(b) }
        guard let v = JSON(text: String(decoding: body, as: UTF8.self)) else { throw ToolError("The MCP server sent something unreadable.") }
        if case .array(let list) = v {
            guard let m = list.first(where: { if case .int(let got)? = $0["id"] { return got == id }; return false }) else { throw ToolError("The MCP server did not answer.") }
            return try Self.answer(m)
        }
        return try Self.answer(v)
    }

    static func answer(_ m: JSON) throws -> JSON {
        if let e = m["error"] { throw ToolError(e["message"]?.string ?? "MCP error") }
        return m["result"] ?? .object([:])
    }

    /// 話し終わり（できれば相手にも知らせる）
    func close() {
        guard let sid = lock.withLock({ sessionID }) else { return }
        var r = URLRequest(url: url)
        r.httpMethod = "DELETE"
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id")
        session.dataTask(with: r).resume()
    }
}

/// 設定にある MCP のプログラムを起こし、道具を集める
public actor MCPHub {
    private var clients: [String: MCPClient] = [:]
    private var cache: [String: [MCPTool]] = [:]
    public private(set) var problems: [String: String] = [:]
    public init() {}

    public func tools(for servers: [MCPServer]) async -> [any AgentTool] {
        let wanted = servers.filter(\.enabled)
        // 設定から消えたものは止める
        for (name, c) in clients where !wanted.contains(where: { $0.name == name && $0 == c.server }) {
            c.stop(); clients[name] = nil; cache[name] = nil
        }
        var out: [any AgentTool] = []
        for s in wanted {
            if let t = cache[s.name] { out += t as [any AgentTool]; continue }
            let c = MCPClient(s)
            do {
                try await c.start()
                let t = try await c.tools()
                clients[s.name] = c; cache[s.name] = t; problems[s.name] = nil
                out += t as [any AgentTool]
            } catch {
                c.stop(); problems[s.name] = "\(error)"
            }
        }
        return out
    }

    public func stopAll() { for c in clients.values { c.stop() }; clients = [:]; cache = [:] }
}
