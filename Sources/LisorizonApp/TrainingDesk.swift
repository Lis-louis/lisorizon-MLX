import AgentCore
import Foundation
import LisorizonEngine
import ProtectionCore
import ServerCore

/// 会話の話し方・答え方の学習（LoRA）。材料・設定・進み具合・できたもの
@MainActor @Observable final class TrainingDesk {
    enum Stage: Equatable { case idle, waiting, loading, training(Int, Int), finishing }
    struct Point: Identifiable, Equatable { var step: Int, loss: Double, check: Double?; var id: Int { step } }
    struct Compared: Codable, Identifiable, Equatable { var question: String, before: String, after: String; var id: String { question } }
    /// 途中で止まった学習を、続きから始めるための控え
    private struct Unfinished: Codable { var job: TrainingJob, info: AdapterInfo, needGB: Double }

    nonisolated static var folder: URL { Paths.home.appending(path: "adapters", directoryHint: .isDirectory) }

    // 頼み
    var base: String?
    var name = ""
    var plan = TrainingPlan()
    /// 前と後を見くらべる質問（1 行に 1 つ、3 つまで）
    var questions = ""
    private(set) var set = TrainingSet()
    /// 材料の出どころ（画面に出す）
    private(set) var sources: [String] = []

    private(set) var stage = Stage.idle
    private(set) var points: [Point] = []
    private(set) var compared: [Compared] = []
    private(set) var adapters: [(info: AdapterInfo, directory: URL)] = []
    /// 続きから始められる学習の名前
    private(set) var unfinished: String?
    var problem: String?
    var finished: String?

    @ObservationIgnored private let pool: ModelPool
    @ObservationIgnored private let governor: Governor
    @ObservationIgnored private var job: Task<Void, Never>?
    /// できたもの・消したものを、モデルの一覧に出す
    @ObservationIgnored var changed: () -> Void = {}

    init(pool: ModelPool, governor: Governor) { self.pool = pool; self.governor = governor; reload() }

    var working: Bool { stage != .idle }

    func reload() {
        adapters = AdapterInfo.all(in: Self.folder)
        unfinished = Self.pending().map(\.1.info.name)
    }
    private static func pending() -> (URL, Unfinished)? {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for d in all { if let data = try? Data(contentsOf: d.appending(path: "job.json")), let u = try? JSONDecoder().decode(Unfinished.self, from: data) { return (d, u) } }
        return nil
    }

    // MARK: 材料

    func add(file: URL) {
        do {
            let text = try FileAccess.readText(file, maxBytes: 50 * 1024 * 1024)
            let more = TrainingSet(jsonl: text)
            guard !more.examples.isEmpty else {
                problem = L("\(file.lastPathComponent) に、読める例がありません。1 行に 1 つ、{\"prompt\":\"…\",\"completion\":\"…\"} の形で書いてください。", "No examples were found in \(file.lastPathComponent). Put one {\"prompt\":\"…\",\"completion\":\"…\"} on each line.")
                return
            }
            set.add(more.examples)
            sources.append(file.lastPathComponent + L("（\(more.examples.count) 例）", " (\(more.examples.count) examples)"))
            problem = more.badLines.isEmpty ? nil : L("読めなかった行：", "Lines that could not be read: ") + more.badLines.prefix(10).map(String.init).joined(separator: ", ") + (more.badLines.count > 10 ? " …" : "")
        } catch { problem = (error as? ToolError)?.message ?? error.localizedDescription }
    }

    func add(conversations: [Conversation]) {
        var count = 0
        for c in conversations {
            let turns = c.messages.filter { !$0.compacted && ["user", "assistant"].contains($0.role) && !$0.text.isEmpty }.map { TrainingExample.Turn($0.role, $0.text) }
            let e = TrainingExample.from(turns)
            count += e.count; set.add(e)
        }
        if count > 0 { sources.append(L("会話 \(conversations.count) 件（\(count) 例）", "\(conversations.count) chats (\(count) examples)")) }
        else { problem = L("選んだ会話に、使える答えがありません。", "The selected chats have no usable answers.") }
    }
    func clear() { set = TrainingSet(); sources = [] }

    // MARK: 見込み

    /// 学習中に使うメモリの見込み（GB）
    func needGB(_ m: ModelInfo) -> Double {
        guard let d = try? Data(contentsOf: m.url.appending(path: "config.json")), let root = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return .infinity }
        let c = root["text_config"] as? [String: Any] ?? root
        func int(_ k: String) -> Int? { c[k] as? Int ?? root[k] as? Int }
        return TrainingMemory.estimate(modelGB: m.gb * 1.0737, hidden: int("hidden_size") ?? 4096, vocabulary: int("vocab_size") ?? 256_000,
                                       layers: min(plan.layers, int("num_hidden_layers") ?? plan.layers), tokens: plan.maxTokens)
    }
    var steps: Int { plan.steps(set.split().train.count) }

    func whyNot(_ models: [ModelInfo], budgetGB: Double) -> String? {
        guard let m = models.first(where: { $0.name == base }) else { return L("元にするモデルを選んでください。", "Choose a base model.") }
        if set.examples.count < TrainingSet.minimum { return L("例が \(TrainingSet.minimum) 個以上要ります（いま \(set.examples.count) 個）。よく覚えさせるには 50 個以上がおすすめです。", "At least \(TrainingSet.minimum) examples are needed (now \(set.examples.count)). 50 or more work best.") }
        if set.examples.count > TrainingSet.maximum { return L("例は \(TrainingSet.maximum) 個までです。", "Up to \(TrainingSet.maximum) examples can be used.") }
        if !AdapterInfo.validName(name) { return L("名前を付けてください（文字・数字・空白・-・_）。", "Enter a name (letters, numbers, spaces, - and _).") }
        if adapters.contains(where: { $0.info.model == m.name + "+" + name }) { return L("同じ名前のものがあります。", "That name is already used.") }
        if needGB(m) > budgetGB { return L("この Mac のメモリでは足りません。小さいモデルか、短い長さを選んでください。", "This Mac does not have enough memory. Choose a smaller model or a shorter length.") }
        return nil
    }

    // MARK: 学習

    func start(_ models: [ModelInfo], budgetGB: Double) {
        guard !working, whyNot(models, budgetGB: budgetGB) == nil, let m = models.first(where: { $0.name == base }) else { return }
        let dir = Self.folder.appending(path: UUID().uuidString, directoryHint: .isDirectory), parts = set.split()
        let need = needGB(m)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let train = dir.appending(path: "train.jsonl"), check = dir.appending(path: "check.jsonl")
            try Paths.writePrivate(TrainingSet.jsonl(parts.train), to: train); try Paths.writePrivate(TrainingSet.jsonl(parts.check), to: check)
            var ask = questions.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(3).map { String($0.prefix(500)) }
            if ask.isEmpty { ask = parts.check.prefix(2).compactMap { $0.context.last(where: { $0.role == "user" })?.content }.map { String($0.prefix(500)) } }
            let u = Unfinished(job: TrainingJob(model: m.url.path, train: train.path, check: check.path, output: dir.path, steps: plan.steps(parts.train.count),
                                                layers: plan.layers, rank: plan.rank, maxTokens: plan.maxTokens, rate: plan.strength.rate, questions: ask),
                               info: AdapterInfo(name: name, base: m.name, fingerprint: AdapterInfo.fingerprint(m.url), examples: set.examples.count, steps: 0), needGB: need)
            try Paths.writePrivate(try JSONEncoder().encode(u), to: dir.appending(path: "job.json"))
            run(dir, u)
        } catch { problem = error.localizedDescription; try? FileManager.default.removeItem(at: dir) }
    }

    func resume() { if !working, let (d, u) = Self.pending() { run(d, u) } }
    /// 途中のものを捨てる
    func discard() {
        guard !working, let (d, _) = Self.pending() else { return }
        try? FileManager.default.removeItem(at: d); reload()
    }

    private func run(_ dir: URL, _ u: Unfinished) {
        problem = nil; finished = nil; points = []; compared = []; stage = .waiting
        job = Task {
            var info = u.info
            do {
                guard AdapterInfo.fingerprint(URL(fileURLWithPath: u.job.model)) == info.fingerprint else { throw APIError(409, L("元のモデルが変わったので、続きから始められません。", "The base model changed, so training cannot continue.")) }
                let lease = try await pool.leaseTraining(info.base, needGB: u.needGB)
                do {
                    let (events, send) = AsyncStream<MediaEvent>.makeStream()
                    let show = Task { @MainActor in for await e in events { self.show(e) } }
                    defer { send.finish() }
                    try await lease.runner.run(u.job, limitGB: u.needGB * 1.3 + 1, pacer: GovernorPacer(governor)) { send.yield($0) }
                    send.finish(); await show.value
                } catch { await pool.release(lease); throw error }
                await pool.release(lease)
                // 最後の知らせは、残した回とその外れ具合
                if let last = points.last { info.steps = last.step; info.before = last.loss; info.after = last.check }
                info.created = Date()
                try JSONEncoder().encode(compared).write(to: dir.appending(path: "samples.json"))
                try JSONEncoder().encode(info).write(to: dir.appending(path: AdapterInfo.file))
                for f in ["job.json", "train.jsonl", "check.jsonl"] { try? FileManager.default.removeItem(at: dir.appending(path: f)) }
                points.removeLast(min(1, points.count))
                finished = info.model; name = ""
                changed()
            } catch is CancellationError {}
            catch { problem = (error as? APIError)?.message ?? error.localizedDescription }
            stage = .idle; job = nil; reload()
        }
    }

    private func show(_ e: MediaEvent) {
        switch e {
        case .progress("loading", _, _): stage = .loading
        case .progress(_, let done, let total): stage = done < total ? .training(done, total) : .finishing
        case .metric(let s, let l, let c): points.append(Point(step: s, loss: l, check: c))
        case .sample(let q, let b, let a): stage = .finishing; compared.append(Compared(question: q, before: b, after: a))
        default: break
        }
    }

    func cancel() { job?.cancel() }
    func stop() async { job?.cancel(); await job?.value }

    func samples(_ d: URL) -> [Compared] { (try? Data(contentsOf: d.appending(path: "samples.json"))).flatMap { try? JSONDecoder().decode([Compared].self, from: $0) } ?? [] }

    func delete(_ info: AdapterInfo, _ directory: URL) async {
        await pool.unload(info.model)
        do { try FileManager.default.trashItem(at: directory, resultingItemURL: nil) } catch { problem = error.localizedDescription }
        reload(); changed()
    }
}
