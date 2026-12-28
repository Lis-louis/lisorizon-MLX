import AgentCore
import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import MLXOptimizers
import ProtectionCore
import ServerCore
import Tokenizers

/// 会話のモデルに、話し方・答え方の追加分（LoRA）を覚えさせる。元のモデルは変えない。補助プログラム（lisorizon-train）の中で動く
public enum Trainer {
    public static func say(_ o: [String: JSON]) { print(JSON.object(o).text) }

    /// 学ぶ 1 つ分：字句の並びと、答えの始まり
    private struct Sample { var ids: [Int], from: Int }
    /// 途中の控え
    private struct State: Codable { var step: Int, best: Double?, bestStep: Int, first: Double?, bad: Int }

    public static func run(_ job: TrainingJob) async throws {
        Memory.cacheLimit = 256 * 1024 * 1024
        let read = { (p: String) in TrainingSet(jsonl: String(decoding: (try? Data(contentsOf: URL(fileURLWithPath: p))) ?? Data(), as: UTF8.self)).examples }
        let train = read(job.train), check = read(job.check)
        guard !train.isEmpty else { throw APIError(400, "there are no examples to learn from") }
        say(["event": .string("progress"), "stage": .string("loading"), "done": .int(0), "total": .int(job.steps)])
        let directory = URL(fileURLWithPath: job.model)
        let tokenizer = try await AutoTokenizer.from(modelFolder: directory)
        let container = try await LLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
        try await container.perform { context in
            try learn(job, context.model, tokenizer, train, check)
        }
    }

    // MARK: 字句にする

    private static let context: [String: any Sendable] = ["enable_thinking": false]
    private static func template(_ t: any Tokenizers.Tokenizer, _ turns: [TrainingExample.Turn], ask: Bool) throws -> [Int] {
        try t.applyChatTemplate(messages: turns.map { ["role": $0.role, "content": $0.content] }, chatTemplate: nil, addGenerationPrompt: ask, truncation: false, maxLength: nil, tools: nil, additionalContext: context)
    }

    /// 会話のときと同じ形にして、答えの始まりの位置を求める
    private static func sample(_ e: TrainingExample, _ t: any Tokenizers.Tokenizer) throws -> Sample {
        let ask = try template(t, e.context, ask: true)
        let whole = try template(t, e.context + [.init("assistant", e.answer)], ask: false)
        if whole.count > ask.count, Array(whole.prefix(ask.count)) == ask { return Sample(ids: whole, from: ask.count) }
        // ひな形が、答えの前後を別の形で書くモデル：頼みの形に答えを足し、発言の終わりの印は全体の最後から取る
        let answer = t.encode(text: e.answer, addSpecialTokens: false)
        var tail: [Int] = []
        if let last = answer.last, let at = whole.lastIndex(of: last) { tail = Array(whole[(at + 1)...].prefix(4)) }
        if tail.isEmpty, let end = t.eosTokenId { tail = [end] }
        return Sample(ids: ask + answer + tail, from: ask.count)
    }

    // MARK: 学習

    private static func learn(_ job: TrainingJob, _ model: any LanguageModel, _ t: any Tokenizers.Tokenizer, _ train: [TrainingExample], _ check: [TrainingExample]) throws {
        func prepare(_ e: [TrainingExample]) throws -> [Sample] { try e.map { try sample($0, t) }.filter { $0.ids.count <= job.maxTokens && $0.ids.count > $0.from } }
        let data = try prepare(train), held = try prepare(check)
        guard !data.isEmpty else { throw APIError(400, "every example is longer than the limit of \(job.maxTokens) tokens") }

        let folder = URL(fileURLWithPath: job.output), fm = FileManager.default
        let progress = folder.appending(path: "progress", directoryHint: .isDirectory)
        try fm.createDirectory(at: progress, withIntermediateDirectories: true)

        let stops = Set([t.eosTokenId].compactMap { $0 } + ["<|im_end|>", "<end_of_turn>", "<turn|>", "<|eot_id|>", "<|return|>", "<|end|>"].compactMap { t.convertTokenToId($0) }.filter { $0 != t.unknownTokenId })
        func answer(_ q: String) throws -> String {
            let cache = try model.newCache(parameters: nil)
            var next = MLXArray(try template(t, [.init("user", q)], ask: true).map(Int32.init)).reshaped(1, -1), got: [Int] = []
            while got.count < 120 {
                let id = argMax((model as! any LLMModel)(next, cache: cache)[0, -1], axis: -1).item(Int.self)
                if stops.contains(id) { break }
                got.append(id); next = MLXArray([Int32(id)]).reshaped(1, 1)
            }
            return t.decode(tokens: got, skipSpecialTokens: true).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        /// 1 つ働いたら知らせ、親が Mac を休ませて「go」を返すまで待つ。親がいなくなったら終わる
        func rest() {
            say(["event": .string("wait")])
            guard readLine() != nil else { _exit(3) }
        }

        // 前の答えは控えておく（続きから始めたときは、もう元のモデルの答えを取れるが、同じものを使う）
        var before: [String] = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: progress.appending(path: "before.json")))) ?? []
        if before.count != job.questions.count {
            before = []
            for q in job.questions { before.append(try answer(q)); rest() }
            try JSONEncoder().encode(before).write(to: progress.appending(path: "before.json"))
        }

        let config = LoRAConfiguration(numLayers: job.layers, loraParameters: .init(rank: job.rank, scale: 10))
        MLXRandom.seed(UInt64(job.seed))
        do { _ = try LoRAContainer.from(model: model, configuration: config) }
        catch { throw APIError(400, "this kind of model cannot be trained") }
        guard !model.trainableParameters().flattened().isEmpty else { throw APIError(400, "this kind of model cannot be trained") }

        func loss(_ m: Module, _ x: [MLXArray]) -> [MLXArray] {
            let logits = (m as! any LLMModel)(x[0], cache: nil).asType(.float32)
            return [(crossEntropy(logits: logits, targets: x[1]) * x[2]).sum() / x[2].sum()]
        }
        func arrays(_ s: Sample) -> [MLXArray] {
            [MLXArray(s.ids.dropLast().map(Int32.init)).reshaped(1, -1), MLXArray(s.ids.dropFirst().map(Int32.init)).reshaped(1, -1),
             MLXArray((1..<s.ids.count).map { $0 >= s.from ? Float(1) : 0 }).reshaped(1, -1)]
        }
        /// 学習に使っていない例での外れ具合
        func measure() -> Double? {
            guard !held.isEmpty else { return nil }
            model.train(false); defer { model.train() }
            var sum = 0.0
            for s in held { sum += Double(loss(model, arrays(s))[0].item(Float.self)); rest() }
            return sum / Double(held.count)
        }

        let current = progress.appending(path: "current.safetensors"), best = progress.appending(path: "best.safetensors"), note = progress.appending(path: "state.json")
        var state = State(step: 0, best: nil, bestStep: 0, first: nil, bad: 0)
        if let d = try? Data(contentsOf: note), let s = try? JSONDecoder().decode(State.self, from: d), fm.fileExists(atPath: current.path) {
            try LoRATrain.loadLoRAWeights(model: model, url: current)   // 続きから
            state = s
        }
        func keep(_ u: URL) throws {
            let tmp = u.deletingPathExtension().appendingPathExtension("tmp.safetensors")
            try LoRATrain.saveLoRAWeights(model: model, url: tmp)
            _ = try fm.replaceItemAt(u, withItemAt: tmp)
        }
        func save() throws { try keep(current); try JSONEncoder().encode(state).write(to: note, options: .atomic) }

        model.train()
        if state.first == nil, let m = measure() { state.first = m; state.best = m }
        // 初めに勢いを付けすぎない（少しずつ強くする）
        let optimizer = Adam(learningRate: Float(job.rate))
        let step = valueAndGrad(model: model, loss)
        let every = max(10, min(50, job.steps / 8))
        var recent: [Double] = []
        // いちばん長い例を最初に計算し、メモリが足りないなら始めてすぐに分かるようにする
        let longest = data.indices.max { data[$0].ids.count < data[$1].ids.count }!
        while state.step < job.steps, state.bad < 3 {
            let n = state.step
            var order = Array(data.indices), random = Steady(seed: UInt64(job.seed + n / data.count))
            order.shuffle(using: &random)
            let s = data[n == 0 ? longest : order[n % data.count]]
            optimizer.learningRate = Float(job.rate * min(1, Double(n + 1) / 10))
            let (l, g) = step(model, arrays(s))
            optimizer.update(model: model, gradients: g)
            eval(model, optimizer, l[0])
            let value = Double(l[0].item(Float.self))
            guard value.isFinite else { throw APIError(500, "training became unstable; choose a lighter strength") }
            recent.append(value); state.step += 1
            say(["event": .string("progress"), "stage": .string("training"), "done": .int(state.step), "total": .int(job.steps)])
            rest()
            guard state.step % every == 0 || state.step == job.steps else { continue }
            let c = measure()
            say(["event": .string("metric"), "step": .int(state.step), "loss": .double(recent.reduce(0, +) / Double(recent.count)), "check": c.map { .double($0) } ?? .null])
            recent = []
            // 学習に使っていない例で良くなったときだけ、できたものとして残す。悪くなり続けたら、覚えすぎなので止める
            if let c {
                if c < state.best ?? .infinity { state.best = c; state.bestStep = state.step; state.bad = 0; try keep(best) } else { state.bad += 1 }
            } else { state.bestStep = state.step; try keep(best) }
            try save()
        }
        guard fm.fileExists(atPath: best.path) else { throw APIError(500, "training did not improve the answers; add more examples or choose another strength") }

        try LoRATrain.loadLoRAWeights(model: model, url: best)
        model.train(false)
        for (q, b) in zip(job.questions, before) {
            say(["event": .string("sample"), "question": .string(q), "before": .string(b), "after": .string(try answer(q))])
            rest()
        }
        let out = folder.appending(path: "adapters.safetensors")
        try? fm.removeItem(at: out)
        try fm.moveItem(at: best, to: out)
        try JSONEncoder().encode(config).write(to: folder.appending(path: "adapter_config.json"))
        say(["event": .string("metric"), "step": .int(state.bestStep), "loss": .double(state.first ?? 0), "check": state.best.map { .double($0) } ?? .null])
        try? fm.removeItem(at: progress)
        say(["event": .string("saved"), "path": .string(out.path), "seed": .int(job.seed)])
    }

    /// 続きから始めても同じ順番になる乱数
    private struct Steady: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

/// 学習の補助プログラムを動かす。会話・画像と同じ順番待ちを通る
public final class TrainingRunner: Sendable {
    public static var bundledHelper: URL? {
        let u = Bundle.main.bundleURL.appending(path: "Contents/MacOS/lisorizon-train")
        return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }
    private let turn: PriorityGate, running = Running()
    init(gate: PriorityGate) { turn = gate }
    public var busy: Bool { running.task != nil }

    /// limitGB：見込みを大きく超えたら止める
    public func run(_ job: TrainingJob, limitGB: Double, pacer: any Pacer, progress: @escaping @Sendable (MediaEvent) -> Void) async throws {
        try await run(line: job.line, what: "train the model", limitGB: limitGB, pacer: pacer, progress: progress)
    }
    public func run(_ job: StyleJob, limitGB: Double, pacer: any Pacer, progress: @escaping @Sendable (MediaEvent) -> Void) async throws {
        try await run(line: job.line, what: "train the style", limitGB: limitGB, pacer: pacer, progress: progress)
    }
    private func run(line: String, what: String, limitGB: Double, pacer: any Pacer, progress: @escaping @Sendable (MediaEvent) -> Void) async throws {
        guard let helper = Self.bundledHelper else { throw APIError(500, "the training helper is missing from this app") }
        let t = Task { [turn] in
            try await turn.enter(.low, owner: "training")
            do {
                // できたファイルは job.output に置かれる。取り消しても、途中の控えは残る
                _ = try await MediaRunner.run(helper: helper, line: line, what: what, limitGB: limitGB,
                                              rest: { w, cancelled in pacer.rest(afterWork: w, cancelled: cancelled) }, progress: progress)
                await turn.leave()
            } catch { await turn.leave(); throw error }
        }
        running.task = t
        defer { running.task = nil }
        try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }
    func close() async {
        running.task?.cancel()
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
    }
    private final class Running: @unchecked Sendable {
        private let lock = NSLock(); private var t: Task<Void, any Error>?
        var task: Task<Void, any Error>? { get { lock.withLock { t } } set { lock.withLock { t = newValue } } }
    }
}

public struct TrainingLease: Sendable {
    public let runner: TrainingRunner
    let ticket: UUID, slot: String
}
