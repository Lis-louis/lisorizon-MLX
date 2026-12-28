import Foundation

public struct APIError: Error, Sendable, Equatable {
    public var status: Int, message: String
    /// 失敗の種類（OpenAI の code。会話が長すぎるときは context_length_exceeded）
    public var code: String?
    /// 何秒後に試してよいか（Retry-After で返す）
    public var retryAfter: Int?
    public init(_ status: Int, _ message: String, code: String? = nil, retryAfter: Int? = nil) {
        self.status = status; self.message = message; self.code = code; self.retryAfter = retryAfter.map { max(1, $0) }
    }
    public static let contextLengthExceeded = "context_length_exceeded"
    /// Mac の保護のため止まっている
    public static let protectionPaused = "protection_paused"
    /// Web の検索が設定で切ってある
    public static let webDisabled = "web_disabled"
    /// 空いているメモリが足りない
    public static let memoryLow = "memory_low"
    /// 保護のためモデルを降ろした直後で、まだ読み込み直せない
    public static let modelCooldown = "model_cooldown"
    /// 使ったばかりのモデルなので、まだ入れ替えられない
    public static let modelInUse = "model_in_use"
    public static let queueTimeout = "queue_timeout"
    /// 待っている頼みが多すぎる
    public static let tooManyRequests = "too_many_requests"
}

/// 道具の呼び出し（返事の中のもの・会話の履歴の中のもの）。arguments は JSON の文
public struct FunctionCall: Sendable, Equatable {
    public var id: String, name: String, arguments: String
    public init(id: String, name: String, arguments: String) { self.id = id; self.name = name; self.arguments = arguments }
}

/// 会話の 1 つの発言
public struct ChatTurn: Sendable, Equatable {
    public var role: String, content: String
    /// 画像（data: URL から取り出した中身）
    public var images: [Data]
    /// assistant が出した道具の呼び出し
    public var toolCalls: [FunctionCall]
    /// role が tool のとき、どの呼び出しへの答えか
    public var toolCallID: String?
    public var name: String?
    public init(role: String, content: String, images: [Data] = [], toolCalls: [FunctionCall] = [], toolCallID: String? = nil, name: String? = nil) {
        self.role = role; self.content = content; self.images = images; self.toolCalls = toolCalls; self.toolCallID = toolCallID; self.name = name
    }
}

public struct ChatRequest: Sendable, Equatable {
    public var model: String?
    public var messages: [ChatTurn]
    /// 道具の定義（OpenAI の形のまま）
    public var tools: [JSON]
    /// テンプレートに渡す値（chat_template_kwargs と reasoning_effort）
    public var templateContext: [String: JSON]
    public var maxTokens: Int?
    public var temperature: Float
    public var topP: Float
    public var stop: [String]
    public var stream: Bool
    public var includeUsage: Bool
    /// 頼みの種類（lisorizon だけの "lisorizon_task"。無ければ作業として大きい上限を使う）
    public var task: TaskKind
    /// 入力の長さの上限（字句数）。受け口がモデルとメモリから決める
    public var contextLimit: Int?
    public var hasImages: Bool { messages.contains { !$0.images.isEmpty } }

    /// 画像 1 枚の上限（バイト）
    public static let maxImageBytes = 20 * 1024 * 1024
    static let imageTypes = ["image/png", "image/jpeg", "image/webp", "image/gif"]

    public init(json data: Data) throws {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw APIError(400, "body must be a JSON object") }
        guard let raw = body["messages"] as? [[String: Any]], !raw.isEmpty else { throw APIError(400, "messages is required") }
        messages = try raw.map(Self.turn)
        var tools: [JSON] = []
        if let list = body["tools"], !(list is NSNull) {
            guard let list = list as? [Any] else { throw APIError(400, "tools must be an array") }
            tools = try list.map { t in
                let tool = JSON(t)
                guard tool["type"]?.string == "function", let name = tool["function"]?["name"]?.string, !name.isEmpty else {
                    throw APIError(400, "each tool must be {\"type\": \"function\", \"function\": {\"name\": ...}}")
                }
                return tool
            }
        }
        if let choice = body["tool_choice"], !(choice is NSNull) {
            switch choice as? String {
            case "none": tools = []
            case "auto": break
            default: throw APIError(400, "tool_choice supports only \"auto\" and \"none\"")
            }
        }
        self.tools = tools
        var context: [String: JSON] = [:]
        if let kwargs = body["chat_template_kwargs"], !(kwargs is NSNull) {
            guard let kwargs = kwargs as? [String: Any] else { throw APIError(400, "chat_template_kwargs must be an object") }
            for (k, v) in kwargs { context[k] = JSON(v) }
        }
        if let effort = body["reasoning_effort"], !(effort is NSNull) {
            guard let e = effort as? String, ["low", "medium", "high"].contains(e) else { throw APIError(400, "reasoning_effort must be low, medium or high") }
            context["reasoning_effort"] = .string(e)
        }
        templateContext = context
        func number(_ key: String, _ range: ClosedRange<Double>) throws -> Double? {
            guard let value = body[key], !(value is NSNull) else { return nil }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), range.contains(n.doubleValue) else { throw APIError(400, "\(key) is out of range") }
            return n.doubleValue
        }
        model = (body["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        maxTokens = try (number("max_completion_tokens", 1...1_000_000) ?? number("max_tokens", 1...1_000_000)).map { Int($0) }
        temperature = Float(try number("temperature", 0...2) ?? 0.7)
        topP = Float(try number("top_p", 0...1) ?? 1)
        if let s = body["stop"] as? String { stop = [s] } else { stop = body["stop"] as? [String] ?? [] }
        stop.removeAll { $0.isEmpty }
        stream = body["stream"] as? Bool ?? false
        includeUsage = (body["stream_options"] as? [String: Any])?["include_usage"] as? Bool ?? false
        if let t = body["lisorizon_task"], !(t is NSNull) {
            guard let s = t as? String, let k = TaskKind(rawValue: s) else { throw APIError(400, "lisorizon_task must be chat or work") }
            task = k
        } else { task = .work }
        contextLimit = nil
    }

    static func turn(_ m: [String: Any]) throws -> ChatTurn {
        guard let role = m["role"] as? String, ["system", "developer", "user", "assistant", "tool"].contains(role) else { throw APIError(400, "unsupported role") }
        var turn = ChatTurn(role: role == "developer" ? "system" : role, content: "")
        let content = m["content"]
        if let s = content as? String { turn.content = s }
        else if let parts = content as? [[String: Any]] {
            for p in parts {
                switch p["type"] as? String {
                case "text":
                    guard let t = p["text"] as? String else { throw APIError(400, "text content needs text") }
                    turn.content += t
                case "image_url":
                    guard role == "user" else { throw APIError(400, "images are allowed only in user messages") }
                    let url = (p["image_url"] as? [String: Any])?["url"] as? String ?? p["image_url"] as? String
                    turn.images.append(try image(url))
                default: throw APIError(400, "only text and image_url content are supported")
                }
            }
        } else if content == nil || content is NSNull {
            // 道具を呼んだだけの assistant の発言は、中身が空でよい
            guard role == "assistant" else { throw APIError(400, "content is required") }
        } else { throw APIError(400, "content must be text or an array of parts") }
        if role == "assistant", let calls = m["tool_calls"], !(calls is NSNull) {
            guard let calls = calls as? [[String: Any]] else { throw APIError(400, "tool_calls must be an array") }
            turn.toolCalls = try calls.map { c in
                guard let f = c["function"] as? [String: Any], let name = f["name"] as? String else { throw APIError(400, "tool_calls need function.name") }
                let args: String
                if let s = f["arguments"] as? String { args = s }
                else if let o = f["arguments"] { args = JSON(o).text } else { args = "{}" }
                return FunctionCall(id: c["id"] as? String ?? "", name: name, arguments: args)
            }
        }
        if role == "tool" { turn.toolCallID = m["tool_call_id"] as? String }
        turn.name = m["name"] as? String
        return turn
    }

    /// 画像は data: URL だけ。この Mac のファイルやネットの画像は読まない
    static func image(_ url: String?) throws -> Data {
        guard let url, url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else {
            throw APIError(400, "images must be data: URLs (base64). Files and web addresses are not read")
        }
        let head = url[url.index(url.startIndex, offsetBy: 5)..<comma].lowercased()
        let parts = head.split(separator: ";")
        guard let type = parts.first, imageTypes.contains(String(type)), parts.contains("base64") else {
            throw APIError(400, "images must be base64 PNG, JPEG, WebP or GIF")
        }
        let payload = url[url.index(after: comma)...]
        guard payload.utf8.count <= maxImageBytes / 3 * 4 + 4, let data = Data(base64Encoded: String(payload), options: .ignoreUnknownCharacters), !data.isEmpty else {
            throw APIError(400, "the image is too large or not valid base64")
        }
        return data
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

extension FunctionCall {
    var json: [String: Any] { ["id": id, "type": "function", "function": ["name": name, "arguments": arguments]] }
}

public struct Usage: Sendable, Equatable {
    public var prompt: Int, completion: Int
    public init(prompt: Int, completion: Int) { self.prompt = prompt; self.completion = completion }
    var json: [String: Any] { ["prompt_tokens": prompt, "completion_tokens": completion, "total_tokens": prompt + completion] }
}

/// 埋め込みの頼み（POST /v1/embeddings。OpenAI と同じ形）
public struct EmbeddingRequest: Sendable, Equatable {
    public var model: String?
    /// 埋め込む文（1 つでも、並びでもよい）
    public var input: [String]
    /// 返す数の個数（モデルの数より少なければ、前から切って長さを 1 にそろえ直す。Matryoshka の形のモデル向け）
    public var dimensions: Int?
    /// float（数の並び）か base64（little-endian の float32）
    public var base64: Bool
    /// 1 回に受ける文の数の上限
    public static let maxInputs = 256

    public init(json data: Data) throws {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw APIError(400, "body must be a JSON object") }
        if let m = body["model"], !(m is NSNull) {
            guard let s = m as? String, !s.isEmpty else { throw APIError(400, "model must be a model id") }
            model = s
        } else { model = nil }
        switch body["input"] {
        case let s as String: input = [s]
        case let list as [Any]:
            guard !list.isEmpty, let strings = list as? [String] else { throw APIError(400, "input must be a string or an array of strings") }
            input = strings
        default: throw APIError(400, "input is required (a string or an array of strings)")
        }
        guard input.count <= Self.maxInputs else { throw APIError(400, "input can have at most \(Self.maxInputs) items") }
        if let d = body["dimensions"], !(d is NSNull) {
            guard let n = d as? Int, n > 0 else { throw APIError(400, "dimensions must be a positive integer") }
            dimensions = n
        } else { dimensions = nil }
        switch body["encoding_format"] as? String {
        case nil, "float": base64 = false
        case "base64": base64 = true
        default: throw APIError(400, "encoding_format must be float or base64")
        }
    }

    /// 数の個数を切って、長さを 1 にそろえ直す
    public static func shorten(_ v: [Float], to n: Int?) -> [Float] {
        guard let n, n < v.count else { return v }
        let head = Array(v.prefix(n))
        let norm = head.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm > 0 ? head.map { $0 / norm } : head
    }
}

public enum OpenAIJSON {
    public static func embeddings(model: String, vectors: [[Float]], tokens: Int, base64: Bool) -> Data {
        let items: [[String: Any]] = vectors.enumerated().map { i, v in
            let value: Any = base64 ? v.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString() : v.map { Double($0) }
            return ["object": "embedding", "index": i, "embedding": value]
        }
        return data(["object": "list", "model": model, "data": items, "usage": ["prompt_tokens": tokens, "total_tokens": tokens]])
    }
    public static func data(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8) }
    public static func error(_ e: APIError) -> Data {
        var body: [String: Any] = ["message": e.message, "type": e.status < 500 ? "invalid_request_error" : "server_error", "code": e.code.map { $0 as Any } ?? NSNull(), "param": NSNull()]
        if let r = e.retryAfter { body["retry_after"] = r }
        return data(["error": body])
    }
    public static func models(_ list: [(id: String, loaded: Bool)]) -> Data {
        data(["object": "list", "data": list.map { ["id": $0.id, "object": "model", "created": 0, "owned_by": "local", "loaded": $0.loaded] as [String: Any] }])
    }
    public static func completion(id: String, model: String, created: Int, text: String, finish: String, usage: Usage, toolCalls: [FunctionCall] = []) -> Data {
        var message: [String: Any] = ["role": "assistant", "content": text]
        if !toolCalls.isEmpty { message["tool_calls"] = toolCalls.map(\.json) }
        return data(["id": id, "object": "chat.completion", "created": created, "model": model, "usage": usage.json,
                     "choices": [["index": 0, "message": message, "finish_reason": finish]]])
    }
    /// 少しずつ返すときの 1 回分（Server-Sent Events）
    public static func event(_ body: Data) -> Data { Data("data: ".utf8) + body + Data("\n\n".utf8) }
    public static let doneEvent = Data("data: [DONE]\n\n".utf8)
    public static func chunk(id: String, model: String, created: Int, delta: [String: Any], finish: String? = nil) -> Data {
        event(data(["id": id, "object": "chat.completion.chunk", "created": created, "model": model,
                    "choices": [["index": 0, "delta": delta, "finish_reason": finish.map { $0 as Any } ?? NSNull()]]]))
    }
    /// 少しずつ返すときの、道具の呼び出し
    public static func toolCallsDelta(_ calls: [FunctionCall]) -> [String: Any] {
        ["tool_calls": calls.enumerated().map { i, c in var j = c.json; j["index"] = i; return j }]
    }
    public static func usageChunk(id: String, model: String, created: Int, usage: Usage, tokensPerSecond: Double? = nil) -> Data {
        var u = usage.json
        if let s = tokensPerSecond, s.isFinite { u["tokens_per_second"] = NSDecimalNumber(string: String(format: "%.1f", s)) }
        return event(data(["id": id, "object": "chat.completion.chunk", "created": created, "model": model, "choices": [[String: Any]](), "usage": u]))
    }
}
