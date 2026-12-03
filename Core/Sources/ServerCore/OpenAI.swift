import Foundation

public struct APIError: Error, Sendable, Equatable {
    public var status: Int, message: String
    public init(_ status: Int, _ message: String) { self.status = status; self.message = message }
}

public struct ChatTurn: Codable, Sendable, Equatable {
    public var role: String, content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}

public struct ChatRequest: Sendable, Equatable {
    public var model: String?
    public var messages: [ChatTurn]
    public var maxTokens: Int?
    public var temperature: Float
    public var topP: Float
    public var stop: [String]
    public var stream: Bool
    public var includeUsage: Bool

    public init(json data: Data) throws {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw APIError(400, "body must be a JSON object") }
        guard let raw = body["messages"] as? [[String: Any]], !raw.isEmpty else { throw APIError(400, "messages is required") }
        if let tools = body["tools"] as? [Any], !tools.isEmpty { throw APIError(400, "tools are not supported in this version") }
        messages = try raw.map { m in
            guard let role = m["role"] as? String, ["system", "developer", "user", "assistant"].contains(role) else { throw APIError(400, "unsupported role") }
            let text: String
            if let s = m["content"] as? String { text = s }
            else if let parts = m["content"] as? [[String: Any]] {
                text = try parts.map { p in
                    guard p["type"] as? String == "text", let t = p["text"] as? String else { throw APIError(400, "only text content is supported in this version") }
                    return t
                }.joined()
            } else { throw APIError(400, "content must be text") }
            return ChatTurn(role: role == "developer" ? "system" : role, content: text)
        }
        func number(_ key: String, _ range: ClosedRange<Double>) throws -> Double? {
            guard let value = body[key], !(value is NSNull) else { return nil }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), range.contains(n.doubleValue) else { throw APIError(400, "\(key) is out of range") }
            return n.doubleValue
        }
        model = body["model"] as? String
        maxTokens = try (number("max_completion_tokens", 1...1_000_000) ?? number("max_tokens", 1...1_000_000)).map { Int($0) }
        temperature = Float(try number("temperature", 0...2) ?? 0.7)
        topP = Float(try number("top_p", 0...1) ?? 1)
        if let s = body["stop"] as? String { stop = [s] } else { stop = body["stop"] as? [String] ?? [] }
        stop.removeAll { $0.isEmpty }
        stream = body["stream"] as? Bool ?? false
        includeUsage = (body["stream_options"] as? [String: Any])?["include_usage"] as? Bool ?? false
    }
}

/// 止める言葉を、区切れて届いても外に出さずに見つける
public struct StopFilter: Sendable {
    private let stops: [String]
    private var held = ""
    public private(set) var stopped = false
    public init(_ stops: [String]) { self.stops = stops }

    public mutating func push(_ text: String) -> String {
        guard !stopped else { return "" }
        held += text
        if let hit = stops.compactMap({ held.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
            stopped = true
            let out = String(held[..<hit.lowerBound]); held = ""
            return out
        }
        var keep = 0
        for s in stops {
            for n in stride(from: min(s.count - 1, held.count), to: 0, by: -1) where held.hasSuffix(s.prefix(n)) { keep = max(keep, n); break }
        }
        let out = String(held.dropLast(keep)); held = String(held.suffix(keep))
        return out
    }
    public mutating func finish() -> String { defer { held = "" }; return stopped ? "" : held }
}

public struct Usage: Sendable, Equatable {
    public var prompt: Int, completion: Int
    public init(prompt: Int, completion: Int) { self.prompt = prompt; self.completion = completion }
    var json: [String: Any] { ["prompt_tokens": prompt, "completion_tokens": completion, "total_tokens": prompt + completion] }
}

public enum OpenAIJSON {
    public static func data(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8) }
    public static func error(_ e: APIError) -> Data {
        data(["error": ["message": e.message, "type": e.status < 500 ? "invalid_request_error" : "server_error", "code": NSNull(), "param": NSNull()]])
    }
    public static func models(_ names: [String]) -> Data {
        data(["object": "list", "data": names.map { ["id": $0, "object": "model", "created": 0, "owned_by": "local"] }])
    }
    public static func completion(id: String, model: String, created: Int, text: String, finish: String, usage: Usage) -> Data {
        data(["id": id, "object": "chat.completion", "created": created, "model": model, "usage": usage.json,
              "choices": [["index": 0, "message": ["role": "assistant", "content": text], "finish_reason": finish]]])
    }
    /// 少しずつ返すときの 1 回分（Server-Sent Events）
    public static func event(_ body: Data) -> Data { Data("data: ".utf8) + body + Data("\n\n".utf8) }
    public static let doneEvent = Data("data: [DONE]\n\n".utf8)
    public static func chunk(id: String, model: String, created: Int, delta: [String: String], finish: String? = nil) -> Data {
        event(data(["id": id, "object": "chat.completion.chunk", "created": created, "model": model,
                    "choices": [["index": 0, "delta": delta, "finish_reason": finish.map { $0 as Any } ?? NSNull()]]]))
    }
    public static func usageChunk(id: String, model: String, created: Int, usage: Usage) -> Data {
        event(data(["id": id, "object": "chat.completion.chunk", "created": created, "model": model, "choices": [[String: Any]](), "usage": usage.json]))
    }
}
