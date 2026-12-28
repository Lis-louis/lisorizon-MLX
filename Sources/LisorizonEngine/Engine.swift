import CoreImage
import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM
import ProtectionCore
import ServerCore
import Tokenizers

struct TokenizerBridge: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?) throws -> [Int] {
        do { return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext) }
        catch Tokenizers.TokenizerError.missingChatTemplate { throw MLXLMCommon.TokenizerError.missingChatTemplate }
    }
}

struct LocalTokenizerLoader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(upstream: try await AutoTokenizer.from(modelFolder: directory))
    }
}

/// mlx-swift-lm がまだ知らない、モデルの考えた過程の区切り
struct LisorizonConventions: ChatConventionsResolving {
    func reasoningConfig(modelId: String, modelType: String) -> ReasoningConfig? {
        // Gemma 4：<|channel>thought …… <channel|>（enable_thinking が無ければ、ふだんは考えない）
        if modelType.hasPrefix("gemma4") {
            return ReasoningConfig(startDelimiter: "<|channel>thought", endDelimiter: "<channel|>", promptStrategy: .templateFlag(key: "enable_thinking", defaultOn: false))
        }
        return nil
    }
}
private let conventionsRegistered: Bool = { ChatConventionsRegistry.shared.register(LisorizonConventions()); return true }()

/// 1 字句ごとに休みを入れる
struct PacedIterator: TokenIteratorProtocol {
    var base: TokenIterator
    let pacer: any Pacer
    var maxTokens: Int? { base.maxTokens }
    var tokenCount: Int { base.tokenCount }
    var promptPrefillTime: TimeInterval { base.promptPrefillTime }
    var state: LMOutput.State? { base.state }

    mutating func next() -> Int? {
        let began = ProcessInfo.processInfo.systemUptime
        guard let token = base.next() else { return nil }
        // next() は次の字句の計算を先に GPU へ出す。終わるのを待たないと、休んでいる間も GPU が働く
        if pacer.slowing { MLX.Stream.defaultStream.synchronize() }
        pacer.rest(afterWork: ProcessInfo.processInfo.systemUptime - began) { Task.isCancelled }
        return token
    }
}

public enum GenerationEvent: Sendable {
    case reasoning(String)
    case text(String)
    case toolCalls([FunctionCall])
    case finished(reason: String, usage: Usage, tokensPerSecond: Double)
}

/// モデルを 1 つ持つ。生成は、同じ gate を持つすべてのモデルの中で 1 つずつ行う（GPU を取り合わない）
public final class Engine: Sendable {
    public let name: String
    /// 画像を読める形で読み込んだか
    public let vision: Bool
    private let container: ModelContainer
    private let turn: PriorityGate
    private let jobs = Jobs()
    /// 会話の記憶の大きさを決めるモデルの形（読めなければ nil）
    public let shape: ModelShape?
    /// 上限を決めていない頼みの、入力の長さの上限（字句数）
    public static let maxPrompt = 16_384
    public static let maxOutput = 8_192

    /// - Parameters:
    ///   - vision: 画像を読める形で読み込む（nil ならモデルの設定から決める）
    ///   - adapter: 学習した追加分（LoRA）のフォルダ。元のモデルに重ねて使う（文だけの形で読み込む）
    ///   - gate: 生成の順番待ち。複数のモデルで同じものを渡す
    public init(name: String, directory: URL, vision: Bool? = nil, adapter: URL? = nil, gate: PriorityGate = PriorityGate()) async throws {
        _ = conventionsRegistered
        self.name = name
        self.turn = gate
        self.shape = ModelShape(directory: directory)
        let wantVision = adapter == nil && (vision ?? Self.looksVisual(directory))
        var loaded: (ModelContainer, Bool)?
        if wantVision {
            do { loaded = (try await VLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader()), true) }
            catch where vision == nil { loaded = nil }   // 画像の形に対応していない種類なら、文だけで読む
        }
        if loaded == nil { loaded = (try await LLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader()), false) }
        (container, self.vision) = loaded!
        Memory.cacheLimit = 512 * 1024 * 1024
        if let adapter {
            let lora = try LoRAContainer.from(directory: adapter)
            try await container.perform { try lora.load(into: $0.model); eval($0.model) }
        }
    }

    /// モデルの設定に画像の部品があるか
    public static func looksVisual(_ directory: URL) -> Bool {
        guard let d = try? Data(contentsOf: directory.appending(path: "config.json")),
              let c = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return false }
        return c["vision_config"] != nil
    }

    /// 使っている頼みがあるか
    public var busy: Bool { jobs.count > 0 }

    /// 実行中と順番待ちの生成をすべて取り消し、終わるまで待つ。以後の生成は断る
    public func close() async {
        jobs.close()
        await jobs.waitUntilEmpty()
        MLX.Stream.defaultStream.synchronize()
    }

    /// 動いている生成が終わるまで待つ（取り消さない）
    public func drain() async {
        await jobs.waitUntilEmpty()
    }

    public static func releaseMemory() { Memory.clearCache() }

    /// - owner: 頼んだアプリ。同じ優先度ではアプリごとにかわりばんこにする
    public func generate(_ request: ChatRequest, pacer: any Pacer, priority: Priority = .normal, owner: String = "") -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let id = UUID()
            guard self.jobs.reserve(id) else { continuation.finish(throwing: CancellationError()); return }
            let task = Task {
                defer { self.jobs.remove(id) }
                do {
                    try await self.turn.enter(priority, owner: owner)
                    do { try await self.run(request, pacer: pacer) { continuation.yield($0) } }
                    catch { await self.turn.leave(); throw error }
                    await self.turn.leave()
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            if !self.jobs.attach(id, task) { task.cancel() }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 頼みをモデルに渡す形にする
    private func input(_ request: ChatRequest) throws -> UserInput {
        let tools = request.tools.isEmpty ? nil : request.tools.map { $0.sendable as? [String: any Sendable] ?? [:] }
        let context = request.templateContext.isEmpty ? nil : request.templateContext.mapValues { $0.sendable }
        guard request.hasImages else {
            // 文だけ：OpenAI の形のまま渡す（道具の呼び出しの arguments は、テンプレートが読めるよう物に戻す）
            let messages: [[String: any Sendable]] = request.messages.map { t in
                var m: [String: any Sendable] = ["role": t.role, "content": t.content]
                if !t.toolCalls.isEmpty {
                    m["tool_calls"] = t.toolCalls.map { c -> [String: any Sendable] in
                        ["id": c.id, "type": "function",
                         "function": ["name": c.name, "arguments": (JSON(text: c.arguments) ?? .object([:])).sendable] as [String: any Sendable]]
                    }
                }
                if let id = t.toolCallID { m["tool_call_id"] = id }
                if let n = t.name { m["name"] = n }
                return m
            }
            return UserInput(messages: messages, tools: tools, additionalContext: context)
        }
        guard vision else { throw APIError(400, "the model '\(name)' cannot read images") }
        let chat: [Chat.Message] = try request.messages.map { t in
            switch t.role {
            case "system": return .system(t.content)
            case "assistant":
                let calls = t.toolCalls.map { c in
                    ToolCall(function: .init(name: c.name, arguments: (try? JSONDecoder().decode([String: JSONValue].self, from: Data(c.arguments.utf8))) ?? [:]), id: c.id.isEmpty ? nil : c.id)
                }
                return .assistant(t.content, toolCalls: calls.isEmpty ? nil : calls)
            case "tool": return .tool(t.content, id: t.toolCallID, name: t.name)
            default:
                let images = try t.images.map { d -> UserInput.Image in
                    guard let image = CIImage(data: d) else { throw APIError(400, "an image could not be read") }
                    return .ciImage(image)
                }
                return .user(t.content, images: images)
            }
        }
        return UserInput(chat: chat, tools: tools, additionalContext: context)
    }

    private func run(_ request: ChatRequest, pacer: any Pacer, emit: @Sendable (GenerationEvent) -> Void) async throws {
        pacer.rest(afterWork: 0) { Task.isCancelled }   // 停止中なら始めない
        try Task.checkCancellation()
        guard !jobs.isClosed else { throw CancellationError() }
        let input = try await container.prepare(input: try self.input(request))
        let promptCount = input.text.tokens.size
        let limit = request.contextLimit ?? Self.maxPrompt
        guard promptCount <= limit else {
            throw APIError(400, "the conversation is too long (\(promptCount) tokens; limit \(limit))", code: APIError.contextLengthExceeded)
        }
        let config = await container.configuration
        let lastChunk = LapTimer()
        // 長い入力も小さく区切り、区切りごとに GPU を待って休む
        let prefill = PrefillParameters(stepSize: 256, progress: { _, _ in
            MLX.Stream.defaultStream.synchronize()
            pacer.rest(afterWork: lastChunk.lap()) { Task.isCancelled }
            _ = lastChunk.lap()
        })
        let parameters = GenerateParameters(maxTokens: min(request.maxTokens ?? 4096, Self.maxOutput), temperature: request.temperature, topP: request.topP, prefill: prefill)
        let boxed = Box(input)
        let tools = Box(request.tools.isEmpty ? nil : request.tools.map { $0.sendable as? [String: any Sendable] ?? [:] })
        let (stream, job, promptTail) = try await container.perform { context in
            let input = boxed.value
            let count = input.text.tokens.size
            let tail = input.text.tokens.reshaped([-1])[max(0, count - 32)...].asArray(Int.self)
            _ = lastChunk.lap()
            let iterator = PacedIterator(base: try TokenIterator(input: input, model: context.model, parameters: parameters), pacer: pacer)
            let (stream, job) = MLXLMCommon.generateTask(promptTokenCount: count, modelConfiguration: context.configuration,
                                                        tokenizer: context.tokenizer, iterator: iterator, tools: tools.value)
            return (stream, job, context.tokenizer.decode(tokenIds: tail, skipSpecialTokens: false))
        }
        var router = OutputRouter(config: config.reasoningConfig, promptTail: promptTail, stops: request.stop)
        var info: GenerateCompletionInfo?
        var calls: [FunctionCall] = []
        do {
            for await event in stream {
                if Task.isCancelled { break }
                switch event {
                case .chunk(let t): for out in router.push(t) { emit(out) }
                case .info(let i): info = i
                case .toolCall(let c):
                    let args = (try? JSONEncoder().encode(c.function.arguments)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                    calls.append(FunctionCall(id: c.id ?? "call_\(UUID().uuidString.prefix(12).lowercased())", name: c.function.name, arguments: args))
                default: break
                }
                if router.stopped { break }
            }
        }
        if router.stopped || Task.isCancelled { job.cancel() }
        await job.value   // GPU の仕事が終わるまで次を始めない
        try Task.checkCancellation()
        for out in router.finish() { emit(out) }
        if !calls.isEmpty { emit(.toolCalls(calls)) }
        var reason = calls.isEmpty ? "stop" : "tool_calls"
        if calls.isEmpty, let info, case .length = info.stopReason { reason = "length" }
        let usage = Usage(prompt: promptCount, completion: info?.generationTokenCount ?? router.chunks)
        emit(.finished(reason: reason, usage: usage, tokensPerSecond: info?.tokensPerSecond ?? 0))
    }
}

/// 考える過程と答えを分け、止める言葉を見つける
private struct OutputRouter {
    private var reasoning: ReasoningEventEmitter?
    private var filter: StopFilter
    private(set) var chunks = 0
    var stopped: Bool { filter.stopped }

    init(config: ReasoningConfig?, promptTail: String, stops: [String]) {
        filter = StopFilter(stops)
        if let config {
            let inside = ReasoningEventEmitter.promptEndsInsideReasoning(renderedPromptTail: promptTail, config: config)
            reasoning = ReasoningEventEmitter(config: config, primedInside: inside)
        }
    }
    mutating func push(_ text: String) -> [GenerationEvent] {
        chunks += 1
        guard let segments = reasoning?.process(text) else { return answer(text) }
        return route(segments)
    }
    mutating func finish() -> [GenerationEvent] {
        var out: [GenerationEvent] = []
        if let segments = reasoning?.finalize() { out += route(segments) }
        let rest = filter.finish()
        if !rest.isEmpty { out.append(.text(rest)) }
        return out
    }
    private mutating func route(_ segments: [ReasoningEventEmitter.Segment]) -> [GenerationEvent] {
        var out: [GenerationEvent] = []
        for segment in segments {
            switch segment {
            case .reasoning(let t): out.append(.reasoning(t))
            case .response(let t): out += answer(t)
            }
        }
        return out
    }
    private mutating func answer(_ text: String) -> [GenerationEvent] {
        let out = filter.push(text)
        return out.isEmpty ? [] : [.text(out)]
    }
}

private final class Box<T>: @unchecked Sendable { let value: T; init(_ value: T) { self.value = value } }

private final class Jobs: @unchecked Sendable {
    private let lock = NSLock()
    /// 受け付けた生成（Task はあとから付く）
    private var tasks: [UUID: Task<Void, Never>?] = [:]
    private var closed = false
    var isClosed: Bool { lock.withLock { closed } }
    var count: Int { lock.withLock { tasks.count } }
    /// 受け付ける。閉じたあとなら false
    func reserve(_ id: UUID) -> Bool { lock.withLock { if closed { return false }; tasks[id] = .some(nil); return true } }
    /// Task を付ける。閉じたあとなら false（もう終わっていれば何もしない）
    func attach(_ id: UUID, _ t: Task<Void, Never>) -> Bool {
        lock.withLock { if closed { return false }; if tasks[id] != nil { tasks[id] = t }; return true }
    }
    func remove(_ id: UUID) { _ = lock.withLock { tasks.removeValue(forKey: id) } }
    func close() {
        let all = lock.withLock { closed = true; return tasks.values.compactMap { $0 } }
        for t in all { t.cancel() }
    }
    func waitUntilEmpty() async {
        while count > 0 { try? await Task.sleep(for: .milliseconds(20)) }
    }
}

private final class LapTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ProcessInfo.processInfo.systemUptime
    func lap() -> TimeInterval {
        lock.withLock { let now = ProcessInfo.processInfo.systemUptime; defer { last = now }; return now - last }
    }
}

extension JSON {
    /// テンプレートに渡せる値
    var sendable: any Sendable {
        switch self {
        case .null: return ""
        case .bool(let v): return v
        case .int(let v): return v
        case .double(let v): return v
        case .string(let v): return v
        case .array(let v): return v.map(\.sendable) as [any Sendable]
        case .object(let v): return v.mapValues(\.sendable) as [String: any Sendable]
        }
    }
}
