import Foundation
import MLX
import MLXLLM
import MLXLMCommon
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
    case finished(reason: String, usage: Usage, tokensPerSecond: Double)
}

/// モデルを 1 つ持ち、生成を 1 つずつ行う
public final class Engine: Sendable {
    public let name: String
    private let container: ModelContainer
    private let turn = Turnstile()
    private let jobs = Jobs()
    /// 長すぎる会話はメモリを使い切るので断る（字句数）
    public static let maxPrompt = 16_384
    public static let maxOutput = 8_192

    public init(name: String, directory: URL) async throws {
        self.name = name
        container = try await LLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
        Memory.cacheLimit = 512 * 1024 * 1024
    }

    /// 実行中と順番待ちの生成をすべて取り消し、終わるまで待つ。以後の生成は断る
    public func close() async {
        jobs.close()
        await drain()
    }

    /// 動いている生成が終わるまで待つ。アプリを閉じる前に呼ぶ（GPU の途中で閉じると落ちる）
    public func drain() async {
        guard (try? await turn.enter()) != nil else { return }
        MLX.Stream.defaultStream.synchronize()
        await turn.leave()
    }

    public static func releaseMemory() { Memory.clearCache() }

    public func generate(_ request: ChatRequest, pacer: any Pacer) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.turn.enter()
                    do { try await self.run(request, pacer: pacer) { continuation.yield($0) } }
                    catch { await self.turn.leave(); throw error }
                    await self.turn.leave()
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            let id = UUID()
            if !self.jobs.add(id, task) { task.cancel() }
            continuation.onTermination = { _ in task.cancel(); self.jobs.remove(id) }
        }
    }

    private func run(_ request: ChatRequest, pacer: any Pacer, emit: @Sendable (GenerationEvent) -> Void) async throws {
        pacer.rest(afterWork: 0) { Task.isCancelled }   // 停止中なら始めない
        try Task.checkCancellation()
        guard !jobs.isClosed else { throw CancellationError() }
        let messages: [[String: any Sendable]] = request.messages.map { ["role": $0.role, "content": $0.content] }
        let input = try await container.prepare(input: UserInput(messages: messages))
        let promptCount = input.text.tokens.size
        guard promptCount <= Self.maxPrompt else { throw APIError(400, "the conversation is too long (\(promptCount) tokens; limit \(Self.maxPrompt))") }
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
        let (stream, job, promptTail) = try await container.perform { context in
            let input = boxed.value
            let count = input.text.tokens.size
            let tail = input.text.tokens.reshaped([-1])[max(0, count - 32)...].asArray(Int.self)
            _ = lastChunk.lap()
            let iterator = PacedIterator(base: try TokenIterator(input: input, model: context.model, parameters: parameters), pacer: pacer)
            let (stream, job) = MLXLMCommon.generateTask(promptTokenCount: count, modelConfiguration: context.configuration,
                                                        tokenizer: context.tokenizer, iterator: iterator)
            return (stream, job, context.tokenizer.decode(tokenIds: tail, skipSpecialTokens: false))
        }
        var router = OutputRouter(config: config.reasoningConfig, promptTail: promptTail, stops: request.stop)
        var info: GenerateCompletionInfo?
        do {
            for await event in stream {
                if Task.isCancelled { break }
                switch event {
                case .chunk(let t): for out in router.push(t) { emit(out) }
                case .info(let i): info = i
                default: break
                }
                if router.stopped { break }
            }
        }
        if router.stopped || Task.isCancelled { job.cancel() }
        await job.value   // GPU の仕事が終わるまで次を始めない
        try Task.checkCancellation()
        for out in router.finish() { emit(out) }
        var reason = "stop"
        if let info, case .length = info.stopReason { reason = "length" }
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
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var closed = false
    var isClosed: Bool { lock.withLock { closed } }
    /// 閉じたあとなら false
    func add(_ id: UUID, _ t: Task<Void, Never>) -> Bool { lock.withLock { if closed { return false }; tasks[id] = t; return true } }
    func remove(_ id: UUID) { lock.withLock { tasks[id] = nil } }
    func close() {
        let all = lock.withLock { closed = true; defer { tasks = [:] }; return Array(tasks.values) }
        for t in all { t.cancel() }
    }
}

private final class LapTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ProcessInfo.processInfo.systemUptime
    func lap() -> TimeInterval {
        lock.withLock { let now = ProcessInfo.processInfo.systemUptime; defer { last = now }; return now - last }
    }
}

/// 順番待ち。取り消された待ち人は列から外れる。
actor Turnstile {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }
    private var busy = false
    private var waiting: [Waiter] = []

    func enter() async throws {
        try Task.checkCancellation()
        if !busy { busy = true; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await wait(id)
        } onCancel: {
            Task { await self.drop(id) }
        }
    }
    private func wait(_ id: UUID) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            if Task.isCancelled { c.resume(throwing: CancellationError()) }
            else { waiting.append(Waiter(id: id, continuation: c)) }
        }
    }
    func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().continuation.resume() }
    }
    private func drop(_ id: UUID) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).continuation.resume(throwing: CancellationError())
    }
}
