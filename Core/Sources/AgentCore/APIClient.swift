import Foundation
import ServerCore

/// アプリの API（この Mac の中）に頼む。CLI が使う
public final class APIClient: ModelClient, @unchecked Sendable {
    public let port: Int
    public let token: String?
    private let session: URLSession
    private let lock = NSLock()
    private var limits: [String: Int] = [:]

    public init(port: Int, token: String?) {
        self.port = port; self.token = token
        let c = URLSessionConfiguration.ephemeral
        // 保護で止まっている間や順番待ちも待つ
        c.timeoutIntervalForRequest = 3600; c.timeoutIntervalForResource = 6 * 3600
        c.httpAdditionalHeaders = ["User-Agent": "lisorizon-cli"]
        session = URLSession(configuration: c)
    }

    public var base: String { "http://127.0.0.1:\(port)" }

    private func request(_ method: String, _ path: String, _ body: JSON?) -> URLRequest {
        var r = URLRequest(url: URL(string: base + path)!)
        r.httpMethod = method
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = Data(body.text.utf8) }
        return r
    }

    static func error(_ status: Int, _ data: Data) -> APIError {
        let j = JSON(text: String(decoding: data, as: UTF8.self))
        return APIError(status, j?["error"]?["message"]?.string ?? "HTTP \(status)", code: j?["error"]?["code"]?.string)
    }

    public func get(_ path: String) async throws -> JSON { try await send("GET", path, nil) }
    public func post(_ path: String, _ body: JSON = .object([:])) async throws -> JSON { try await send("POST", path, body) }

    private func send(_ method: String, _ path: String, _ body: JSON?) async throws -> JSON {
        let (d, r) = try await session.data(for: request(method, path, body))
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Self.error(status, d) }
        return JSON(text: String(decoding: d, as: UTF8.self)) ?? .null
    }

    /// 動いているか
    public func reachable() async -> Bool {
        var r = request("GET", "/api/v1/status", nil)
        r.timeoutInterval = 2
        guard let (_, resp) = try? await session.data(for: r) else { return false }
        return (resp as? HTTPURLResponse) != nil
    }

    public func contextLimit(model: String?, task: TaskKind) async -> Int {
        let key = "\(model ?? "")/\(task.rawValue)"
        if let v = lock.withLock({ limits[key] }) { return v }
        guard let s = try? await get("/api/v1/status"), case .array(let models)? = s["models"] else { return ContextPlanner.unknown }
        let m = models.first { $0["id"]?.string == model } ?? models.first { $0["state"]?.string != "not_loaded" }
        guard case .int(let v)? = m?["context"]?[task.rawValue] else { return ContextPlanner.unknown }
        lock.withLock { limits[key] = v }
        return v
    }

    public func complete(_ body: CompletionBody) -> AsyncThrowingStream<ModelEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, r) = try await session.bytes(for: request("POST", "/v1/chat/completions", body.json(stream: true)))
                    let status = (r as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var d = Data(); for try await b in bytes { d.append(b) }
                        throw Self.error(status, d)
                    }
                    var parser = SSEParser()
                    for try await line in bytes.lines {
                        for e in try parser.push(line) { continuation.yield(e) }
                        if parser.done { break }
                    }
                    for e in parser.finish() { continuation.yield(e) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// /v1/chat/completions の少しずつの返事を読む
public struct SSEParser: Sendable {
    private var calls: [Int: (id: String, name: String, args: String)] = [:]
    private var model = ""
    private var reason = "stop"
    private var promptTokens = 0
    private var speed = 0.0
    private var finished = false
    public private(set) var done = false
    public init() {}

    public mutating func push(_ line: String) throws -> [ModelEvent] {
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { done = true; return [] }
        guard let j = JSON(text: payload) else { return [] }
        if let e = j["error"] { throw APIError(400, e["message"]?.string ?? "error", code: e["code"]?.string) }
        if let m = j["model"]?.string { model = m }
        if let u = j["usage"] {
            if case .int(let p)? = u["prompt_tokens"] { promptTokens = p }
            if case .double(let s)? = u["tokens_per_second"] { speed = s } else if case .int(let s)? = u["tokens_per_second"] { speed = Double(s) }
        }
        var out: [ModelEvent] = []
        guard case .array(let choices)? = j["choices"], let c = choices.first else { return out }
        let d = c["delta"]
        if let t = d?["reasoning_content"]?.string, !t.isEmpty { out.append(.reasoning(t)) }
        if let t = d?["content"]?.string, !t.isEmpty { out.append(.text(t)) }
        if case .array(let tc)? = d?["tool_calls"] {
            for (n, t) in tc.enumerated() {
                let i: Int = { if case .int(let v)? = t["index"] { return v }; return n }()
                var cur = calls[i] ?? ("", "", "")
                if let id = t["id"]?.string { cur.id = id }
                if let name = t["function"]?["name"]?.string { cur.name += name }
                if let a = t["function"]?["arguments"]?.string { cur.args += a }
                calls[i] = cur
            }
        }
        if let r = c["finish_reason"]?.string { reason = r; finished = true }
        return out
    }

    public func finish() -> [ModelEvent] {
        var out: [ModelEvent] = []
        if !calls.isEmpty {
            out.append(.toolCalls(calls.keys.sorted().compactMap { k in
                let c = calls[k]!
                return c.name.isEmpty ? nil : FunctionCall(id: c.id.isEmpty ? "call_\(k)" : c.id, name: c.name, arguments: c.args.isEmpty ? "{}" : c.args)
            }))
        }
        out.append(.finished(model: model, reason: reason, promptTokens: promptTokens, tokensPerSecond: speed))
        return out
    }
}
