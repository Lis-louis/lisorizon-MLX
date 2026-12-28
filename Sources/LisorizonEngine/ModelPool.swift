import Foundation
import ServerCore

/// この Mac にあるモデル 1 つ
public struct ModelInfo: Sendable, Hashable, Identifiable {
    public var name: String
    public var url: URL
    public var gb: Double
    /// 会話・埋め込み・画像のどのモデルか
    public var kind: ModelKind
    public var id: String { adapter?.path ?? url.path }
    /// 学習した追加分（LoRA）のフォルダ。元のモデル（url）に重ねて使う
    public var adapter: URL?
    public init(name: String, url: URL, gb: Double, kind: ModelKind = .chat, adapter: URL? = nil) { self.adapter = adapter; self.name = name; self.url = url; self.gb = gb; self.kind = kind }
}

/// 読み込んでいるモデルの様子（画面と API に見せる）
public struct LoadedModel: Sendable, Equatable {
    public var name: String
    public var gb: Double
    public var vision: Bool
    public var busy: Bool
    public var loading: Bool
    /// 最後に使ってからの秒数
    public var idleSeconds: Double
}

/// 使っている間は降ろされない、モデルの借り物
public struct Lease: Sendable {
    public let engine: Engine
    fileprivate let ticket: UUID
}

/// 使っている間は降ろされない、埋め込みのモデルの借り物
public struct EmbedLease: Sendable {
    public let embedder: Embedder
    fileprivate let ticket: UUID
}

/// 複数のモデルを持ち、名前で選んで読み込む・入れ替える。生成はすべてのモデルで 1 つずつ（gate）。
public actor ModelPool {
    public struct Policy: Sendable {
        /// モデルに使ってよいメモリの合計（GB）
        public var budgetGB: Double
        /// 画像を読める形で読み込むか（nil ならモデルの設定から決める）
        public var vision: @Sendable (String) -> Bool?
        /// いま読み込んではいけない理由（Mac の保護）。無ければ nil
        public var blocker: @Sendable () -> String?
        /// いま空いているメモリ（GB）。読めなければ nil
        public var available: @Sendable () -> Double?
        /// 空きが足りないときの知らせ（要る GB・空いている GB）
        public var lowMemory: @Sendable (Double, Double) -> String
        /// 空きが足りないとき、使っていないプログラムを閉じて空ける（足りない GB → 空けたつもりの GB。何もしなければ 0）
        public var reclaim: @Sendable (Double) async -> Double
        /// これ以上（GB、作業分を含む）を使う大きいモデルは、ほかのモデルと並べない。最低限の保護なので設定では変えない
        public var largeGB: Double
        /// 会話の長さの上限の決め方
        public var contextMode: ContextMode
        public var contextTokens: Int
        public var growForWork: Bool
        /// ほかのアプリの頼みでは、これより最近使ったモデルを降ろさない（秒）。「使っていないモデルを降ろす」時間にそろえる
        public var appKeepSeconds: Double
        public init(budgetGB: Double, vision: @escaping @Sendable (String) -> Bool? = { _ in nil }, blocker: @escaping @Sendable () -> String? = { nil },
                    available: @escaping @Sendable () -> Double? = { nil },
                    lowMemory: @escaping @Sendable (Double, Double) -> String = { String(format: "not enough free memory: the model needs about %.0f GB, but %.0f GB is free", $0, $1) },
                    reclaim: @escaping @Sendable (Double) async -> Double = { _ in 0 },
                    largeGB: Double = .infinity,
                    contextMode: ContextMode = .auto, contextTokens: Int = 16_384, growForWork: Bool = true, appKeepSeconds: Double = ModelPool.keepRecentSeconds) {
            self.appKeepSeconds = appKeepSeconds
            self.largeGB = largeGB; self.reclaim = reclaim
            self.budgetGB = budgetGB; self.vision = vision; self.blocker = blocker; self.available = available; self.lowMemory = lowMemory
            self.contextMode = contextMode; self.contextTokens = contextTokens; self.growForWork = growForWork
        }
    }

    private struct Slot {
        var info: ModelInfo
        var engine: Engine?
        var embedder: Embedder?
        var maker: ImageMaker?
        var trainer: TrainingRunner?
        var leases: Set<UUID> = []
        var lastUsed: Double
        /// 最後に使った時刻（起動してからの秒）
        var usedAt = ProcessInfo.processInfo.systemUptime
        /// 最後に使ったアプリ（API の頼みの owner。アプリの画面なら nil）
        var owner: String?
        /// 読み込み終わったか
        var ready: Bool { engine != nil || embedder != nil || maker != nil || trainer != nil }
        var busy: Bool { !leases.isEmpty || engine?.busy == true || embedder?.busy == true || maker?.busy == true || trainer?.busy == true || !ready }
    }

    public let gate = PriorityGate()
    private var slots: [String: Slot] = [:]
    private var catalog: [ModelInfo] = []
    private var policy: Policy
    private let loads = PriorityGate()
    private var clock = 0.0
    /// 使えるモデルを待つ上限（秒）
    public static let maxWait: Double = 600
    /// ほかのアプリの頼みでは、これより最近使ったモデルを降ろして入れ替えない（秒）
    public static let keepRecentSeconds: Double = 120
    /// 保護のために降ろしたあと、ほかのアプリの頼みで読み込み直さない秒数
    public static let cooldownSeconds: Double = 300
    /// この時刻（起動してからの秒）までは、ほかのアプリの頼みで読み込まない
    private var cooldownUntil = 0.0
    /// メモリのために降ろした直後の、空きの上乗せ
    private var margin = PressureMargin()
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    /// 読み込み・待ち・降ろしの記録（あとで理由をたどれるように）
    public let log: @Sendable (String) -> Void
    /// 最後に降ろしたときのこと（status で見せる）
    public private(set) var lastUnload: LastUnload?
    /// Mac を守るために降ろしたあと、ほかのアプリの頼みで読み込めるようになるまでの秒数（過ぎていれば 0）
    public var cooldownLeft: Double { max(0, cooldownUntil - now) }

    public init(policy: Policy, log: @escaping @Sendable (String) -> Void = { _ in }) { self.policy = policy; self.log = log }

    public func setCatalog(_ models: [ModelInfo]) { catalog = models }
    public func setPolicy(_ p: Policy) { policy = p }
    public var models: [ModelInfo] { catalog }

    public var loaded: [LoadedModel] {
        slots.values.sorted { $0.info.name < $1.info.name }.map {
            LoadedModel(name: $0.info.name, gb: $0.info.gb, vision: $0.engine?.vision ?? false,
                        busy: !$0.leases.isEmpty || $0.engine?.busy == true || $0.embedder?.busy == true || $0.maker?.busy == true,
                        loading: !$0.ready, idleSeconds: ProcessInfo.processInfo.systemUptime - $0.usedAt)
        }
    }

    public func fits(_ m: ModelInfo) -> Bool { PoolPlanner.cost(m.gb) <= policy.budgetGB }

    /// このモデルの会話の長さの上限。読み込んでいるモデル（まだならこのモデルも足して）の残りのメモリから決める
    public func contextLimit(_ name: String, task: TaskKind) -> Int {
        guard let info = catalog.first(where: { $0.name == name }) ?? slots[name]?.info else { return Engine.maxPrompt }
        var used = slots.values.reduce(0) { $0 + PoolPlanner.cost($1.info.gb) }
        if slots[name] == nil { used += PoolPlanner.cost(info.gb) }
        let shape = slots[name]?.engine?.shape ?? ModelShape(directory: info.url)
        // 上限の割合と、いまの本当の空き（読み込み済みのモデルの分は空きに入っていない）の小さい方
        var budget = policy.budgetGB
        if slots[name]?.engine != nil, let free = policy.available() { budget = min(budget, used + max(0, free - PoolPlanner.reserveGB)) }
        let memory = ContextPlanner.memoryLimit(shape: shape, usedGB: used, budgetGB: budget)
        return ContextPlanner.limit(mode: policy.contextMode, manual: policy.contextTokens, growForWork: policy.growForWork, memoryLimit: memory, task: task)
    }

    /// 最後に使った、読み込み済みのモデル
    public var recent: String? { slots.values.filter { $0.engine != nil }.max(by: { $0.lastUsed < $1.lastUsed })?.info.name }

    /// 生成に使うモデルを借りる。
    /// - name が nil なら、最後に使った読み込み済みのモデル。
    /// - autoLoad なら、読み込まれていないモデルを読み込む（要れば使っていないモデルを降ろす）。
    /// - fromApp（ほかのアプリの頼み）なら、保護で降ろした直後は読み込まず、最近使ったモデルを入れ替えない
    public func lease(_ name: String?, autoLoad: Bool, fromApp: Bool = false, owner: String? = nil) async throws -> Lease {
        let started = ProcessInfo.processInfo.systemUptime
        while true {
            try Task.checkCancellation()
            let want: String
            if let name { want = name }
            else if let recent { want = recent }
            else { throw APIError(503, "no model is loaded") }
            switch catalog.first(where: { $0.name == want })?.kind {
            case .embedding: throw APIError(400, "the model '\(want)' is an embedding model; use /v1/embeddings")
            case .image: throw APIError(400, "the model '\(want)' makes images; use /v1/images/generations")
            case .video: throw APIError(400, "the model '\(want)' makes videos; use /v1/videos")
            case .training, .chat, nil: break
            }
            if var slot = slots[want], let engine = slot.engine {
                let ticket = UUID()
                slot.leases.insert(ticket); clock += 1; slot.lastUsed = clock; slot.usedAt = ProcessInfo.processInfo.systemUptime; slot.owner = owner
                slots[want] = slot
                return Lease(engine: engine, ticket: ticket)
            }
            if slots[want] == nil {
                guard autoLoad else { throw APIError(404, "model '\(want)' is not loaded") }
                try await load(want, fromApp: fromApp, owner: owner)
            } else {
                // ほかの頼みが読み込んでいる
                try await Task.sleep(for: .milliseconds(200))
            }
            if ProcessInfo.processInfo.systemUptime - started > (fromApp ? LoadQueue.maxWait : Self.maxWait) {
                throw APIError(503, "timed out waiting for the model", code: APIError.queueTimeout, retryAfter: 60)
            }
        }
    }

    /// 埋め込みに使うモデルを借りる。name が nil なら、読み込み済みの埋め込みのモデル、無ければこの Mac にある埋め込みのモデルが 1 つだけならそれ
    public func leaseEmbedder(_ name: String?, autoLoad: Bool, fromApp: Bool = false, owner: String? = nil) async throws -> EmbedLease {
        let started = ProcessInfo.processInfo.systemUptime
        let embedders = catalog.filter { $0.kind == .embedding }
        let want: String
        if let name { want = name }
        else if let loaded = slots.values.filter({ $0.info.kind == .embedding }).max(by: { $0.lastUsed < $1.lastUsed })?.info.name { want = loaded }
        else if embedders.count == 1 { want = embedders[0].name }
        else { throw APIError(400, embedders.isEmpty ? "no embedding model is on this Mac" : "model is required (more than one embedding model is on this Mac)") }
        if let info = catalog.first(where: { $0.name == want }), info.kind != .embedding {
            throw APIError(400, "the model '\(want)' is not an embedding model")
        }
        while true {
            try Task.checkCancellation()
            if var slot = slots[want], let embedder = slot.embedder {
                let ticket = UUID()
                slot.leases.insert(ticket); clock += 1; slot.lastUsed = clock; slot.usedAt = ProcessInfo.processInfo.systemUptime; slot.owner = owner
                slots[want] = slot
                return EmbedLease(embedder: embedder, ticket: ticket)
            }
            if slots[want] == nil {
                guard autoLoad else { throw APIError(404, "model '\(want)' is not loaded") }
                try await load(want, fromApp: fromApp, owner: owner)
            } else {
                try await Task.sleep(for: .milliseconds(200))
            }
            if ProcessInfo.processInfo.systemUptime - started > (fromApp ? LoadQueue.maxWait : Self.maxWait) {
                throw APIError(503, "timed out waiting for the model", code: APIError.queueTimeout, retryAfter: 60)
            }
        }
    }

    /// 画像か動画（kind）を作るモデルを借りる。name が nil なら、この Mac にあるその種類のモデルの最初の 1 つ。
    /// メモリは作っている間だけ使うので、いつも使うときに場所を空け、返したらすぐ手放す
    public func leaseImageMaker(_ name: String?, kind: ModelKind = .image, autoLoad: Bool, fromApp: Bool = false, owner: String? = nil) async throws -> ImageLease {
        guard let want = name ?? catalog.first(where: { $0.kind == kind })?.name else { throw APIError(404, "no \(kind.rawValue) model is on this Mac") }
        if let info = catalog.first(where: { $0.name == want }), info.kind != kind { throw APIError(400, "the model '\(want)' does not make \(kind.rawValue)s") }
        guard autoLoad else { throw APIError(403, "loading models on request is turned off, so \(kind.rawValue)s cannot be made") }
        while true {
            try Task.checkCancellation()
            if var slot = slots[want], let maker = slot.maker {
                let ticket = UUID()
                slot.leases.insert(ticket); clock += 1; slot.lastUsed = clock; slot.usedAt = now; slot.owner = owner
                slots[want] = slot
                return ImageLease(maker: maker, ticket: ticket)
            }
            try await load(want, fromApp: fromApp, owner: owner, forImage: true)
        }
    }

    public func release(_ lease: ImageLease) {
        release(ticket: lease.ticket)
        if let slot = slots[lease.maker.name], slot.maker === lease.maker, slot.leases.isEmpty { slots[lease.maker.name] = nil }
    }

    /// 学習のための場所を取る。needGB：学習中に使う最大のメモリの見込み。大きければ、ほかのモデルは先に降ろす
    public func leaseTraining(_ base: String, needGB: Double) async throws -> TrainingLease {
        guard let info = catalog.first(where: { $0.name == base }), info.kind == .chat, info.adapter == nil else { throw APIError(404, "model '\(base)' was not found") }
        return try await leaseTraining(name: "training:" + base, url: info.url, needGB: needGB)
    }
    /// 画像の絵柄の学習のための場所を取る。parts：学習に使う部品のフォルダ
    public func leaseStyleTraining(_ parts: URL, needGB: Double) async throws -> TrainingLease { try await leaseTraining(name: "training:style", url: parts, needGB: needGB) }

    private func leaseTraining(name: String, url: URL, needGB: Double) async throws -> TrainingLease {
        guard slots[name] == nil else { throw APIError(409, "another training is running") }
        temporary = ModelInfo(name: name, url: url, gb: PoolPlanner.size(measuredGB: needGB), kind: .training)
        defer { temporary = nil }
        try await loadInTurn(name, fromApp: false, owner: nil)
        guard var slot = slots[name], let runner = slot.trainer else { throw APIError(503, "the training could not start", code: APIError.memoryLow) }
        let ticket = UUID()
        slot.leases.insert(ticket); slots[name] = slot
        return TrainingLease(runner: runner, ticket: ticket, slot: name)
    }
    private var temporary: ModelInfo?
    public func release(_ lease: TrainingLease) { if slots[lease.slot]?.trainer === lease.runner { slots[lease.slot] = nil } }

    public func release(_ lease: EmbedLease) { release(ticket: lease.ticket) }

    public func release(_ lease: Lease) { release(ticket: lease.ticket) }

    private func release(ticket: UUID) {
        for (name, var slot) in slots where slot.leases.contains(ticket) {
            slot.leases.remove(ticket); clock += 1; slot.lastUsed = clock; slot.usedAt = ProcessInfo.processInfo.systemUptime
            slots[name] = slot
        }
    }

    /// 読み込む（もう読み込んであれば何もしない）。メモリが足りなければ、使っていないモデルを降ろし、使い中なら空くのを待つ。
    /// ほかのアプリの頼み（fromApp）はキューに並び、断らずに順番が来るまで待つ：ほかのアプリが読み込んだモデルは、
    /// 使われずに「使っていないモデルを降ろす」時間（policy.appKeepSeconds）がたつまで降ろさない。保護・空きメモリで止まっているときも待つ
    public func load(_ name: String, fromApp: Bool = false, owner: String? = nil) async throws {
        try await load(name, fromApp: fromApp, owner: owner, forImage: false)
    }

    private func load(_ name: String, fromApp: Bool, owner: String?, forImage: Bool) async throws {
        if !forImage, catalog.first(where: { $0.name == name })?.kind.isMedia == true {
            throw APIError(400, "the model '\(name)' is loaded only while it is making something")
        }
        let began = now
        do { try await loadInTurn(name, fromApp: fromApp, owner: owner) }
        catch {
            let why = error is CancellationError ? "cancelled" : (error as? APIError).map { "\($0.status) \($0.message)" } ?? "\(error)"
            log(ModelLog.failed(name, waited: now - began, why: why))
            throw error
        }
    }

    private func loadInTurn(_ name: String, fromApp: Bool, owner: String?) async throws {
        guard let info = catalog.first(where: { $0.name == name }) ?? temporary.flatMap({ $0.name == name ? $0 : nil }) else { throw APIError(404, "model '\(name)' was not found") }
        let started = now
        let ticket = UUID()
        queue.append(QueuedLoad(id: ticket, model: name, reason: .queued, since: started))
        defer { queue.removeAll { $0.id == ticket } }
        var noted: LoadQueue.Reason?
        /// 待つ理由を status に出し、変わったときだけ記録する
        func note(_ r: LoadQueue.Reason, need: Double? = nil, free: Double? = nil) {
            if let i = queue.firstIndex(where: { $0.id == ticket }) { queue[i].reason = r; queue[i].needGB = need; queue[i].freeGB = free }
            if r != .queued, r != noted { log(ModelLog.waiting(name, r, needGB: need, freeGB: free)) }
            noted = r
        }
        // 読み込みは 1 つずつ（同時に読むとメモリが一度に増える）。待つ間は順番を手放し、アプリの画面からの読み込みを止めない
        var holding = false
        func take() async throws {
            guard !holding else { return }
            try await loads.enter(fromApp ? .normal : .high)
            holding = true
        }
        func drop() { if holding { holding = false; Task { await self.loads.leave() } } }
        defer { drop() }
        /// 待つ（待ちすぎなら断る）
        func pause(_ step: LoadQueue.Step, need: Double? = nil, free: Double? = nil) async throws {
            switch step {
            case .wait(let r, let seconds): note(r, need: need, free: free); drop(); try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            case .fail(let e): throw e
            default: break
            }
        }
        // 保護のために降ろした直後は、ほかのアプリの頼みで読み込み直さない（待つ）
        while fromApp, slots[name] == nil, now < cooldownUntil {
            try await pause(LoadQueue.blocked(.protection, error: APIError(503, "models were just unloaded to protect this Mac"), fromApp: true, waited: now - started))
        }
        var reclaimed = false
        while true {
            try Task.checkCancellation()
            if slots[name] != nil { return }
            try await take()
            if slots[name] != nil { return }
            if fromApp, now < cooldownUntil {
                try await pause(LoadQueue.blocked(.protection, error: APIError(503, "models were just unloaded to protect this Mac"), fromApp: true, waited: now - started))
                continue
            }
            // 同じアプリが最後に使ったモデルは、待たずに入れ替えてよい（自分のモデルを替えるだけなので）
            let entries = slots.values.map { PoolEntry(name: $0.info.name, gb: $0.info.gb, busy: $0.busy, lastUsed: $0.lastUsed,
                                                       idleSeconds: owner != nil && $0.owner == owner ? .infinity : now - $0.usedAt,
                                                       companion: $0.info.kind == .embedding) }
            let plan = PoolPlanner.plan(want: name, wantGB: info.gb, loaded: entries, budgetGB: policy.budgetGB,
                                        largeGB: policy.largeGB, keepRecentSeconds: fromApp ? policy.appKeepSeconds : 0, companion: info.kind == .embedding)
            let step = LoadQueue.step(plan, fromApp: fromApp, waited: now - started)
            switch step {
            case .ready: return
            case .fail(let e):
                if case .tooLarge = plan { throw APIError(400, "the model '\(name)' is too large for the memory limit") }
                throw e
            case .wait: try await pause(step)
            case .load(let evict):
                // 降ろした分は、すぐには空きの数に出ないことがあるので足しておく
                let freed = evict.compactMap { slots[$0]?.info.gb }.reduce(0) { $0 + PoolPlanner.cost($1) }
                for e in evict { await unload(e, reason: .replaced, detail: "for=\(name)") }
                if let why = policy.blocker() {
                    try await pause(LoadQueue.blocked(.protection, error: APIError(503, why, code: APIError.memoryLow, retryAfter: 60), fromApp: fromApp, waited: now - started))
                    continue
                }
                // 割合の上限に収まっても、ほかのアプリが使っていて本当の空きが足りなければ読み込まない（スワップを防ぐ）
                // ほかのアプリの頼みでは、メモリのために降ろした直後は、いつもより広い空きを待つ（載せてはすぐ降ろすのをくり返さない）
                let need = PoolPlanner.cost(info.gb) + PoolPlanner.reserveGB + (fromApp ? margin.extraGB(for: info.gb, now: now) : 0)
                if var free = policy.available(), need > free + freed {
                    // 画像は作る間だけの場所なので、使っていないモデルを降ろして空ける（会話のモデルは、次に使うとき読み込み直す）
                    if info.kind.isMedia || info.kind == .training {
                        let room = PoolPlanner.makeRoom(shortGB: need - free - freed, loaded: entries.filter { !evict.contains($0.name) }, keepRecentSeconds: fromApp ? policy.appKeepSeconds : 0)
                        if !room.isEmpty {
                            for e in room { await unload(e, reason: .replaced, detail: "for=\(name)") }
                            // 空きの数に出るまで少し待ってから、本当の空きで見直す
                            try await Task.sleep(for: .milliseconds(700))
                            continue
                        }
                    }
                    // 使っていないプログラムを閉じて空けられれば、空いた分で読み込む（1 つの頼みにつき 1 回だけ）
                    if !reclaimed {
                        reclaimed = true
                        if await policy.reclaim(need - free - freed) > 0, let after = policy.available() { free = after }
                    }
                    if need > free + freed {
                        try await pause(LoadQueue.blocked(.memory, error: APIError(503, policy.lowMemory(need, free + freed), code: APIError.memoryLow, retryAfter: 60),
                                                          fromApp: fromApp, waited: now - started), need: need, free: free + freed)
                        continue
                    }
                }
                note(.queued)
                clock += 1
                let waited = now - started, began = now
                slots[name] = Slot(info: info, engine: nil, lastUsed: clock, owner: owner)
                do {
                    if info.kind == .embedding {
                        let embedder = try await Embedder(name: name, directory: info.url, gate: gate)
                        if let why = policy.blocker() { await embedder.close(); slots[name] = nil; Engine.releaseMemory(); throw APIError(503, why, code: APIError.memoryLow, retryAfter: 60) }
                        slots[name]?.embedder = embedder
                    } else if info.kind == .training {
                        slots[name]?.trainer = TrainingRunner(gate: gate)
                    } else if info.kind.isMedia {
                        slots[name]?.maker = try ImageMaker(name: name, directory: info.url, gate: gate)
                    } else {
                        let engine = try await Engine(name: name, directory: info.url, vision: policy.vision(name), adapter: info.adapter, gate: gate)
                        // 読み込んでいる間に危なくなったら使わない
                        if let why = policy.blocker() { await engine.close(); slots[name] = nil; Engine.releaseMemory(); throw APIError(503, why, code: APIError.memoryLow, retryAfter: 60) }
                        slots[name]?.engine = engine
                    }
                } catch let e as APIError { slots[name] = nil; throw e }
                catch { slots[name] = nil; throw APIError(500, "could not load the model: \(error.localizedDescription)") }
                log(ModelLog.loaded(name, waited: waited, took: now - began, freeGB: policy.available()))
                return
            }
        }
    }

    /// 読み込みの順番を待っている頼み（status で見せる）
    public struct QueuedLoad: Sendable {
        public let id: UUID
        public let model: String
        public var reason: LoadQueue.Reason
        public let since: Double
        /// 空きメモリを待っているときの、要る量と空いている量（GB）
        public var needGB: Double?
        public var freeGB: Double?
    }
    private var queue: [QueuedLoad] = []
    /// 待っている頼み：(モデル, 理由, 待った秒数, 要る GB, 空いている GB)。先に来た順
    public var queued: [(model: String, reason: LoadQueue.Reason, waited: Double, needGB: Double?, freeGB: Double?)] {
        queue.map { ($0.model, $0.reason, now - $0.since, $0.needGB, $0.freeGB) }
    }
    /// このモデルを待っている頼みの、列の中の位置（1 から）と理由。並んでいなければ nil
    public func queuePosition(_ model: String?) -> (position: Int, reason: LoadQueue.Reason)? {
        guard let i = queue.firstIndex(where: { model == nil || $0.model == model }) else { return nil }
        return (i + 1, queue[i].reason)
    }

    /// 降ろす。生成中なら取り消して、終わるのを待つ
    public func unload(_ name: String, reason: UnloadReason = .requested, detail: String = "") async {
        if await close(name) { record([name], reason, detail) }
    }

    public func unloadAll() async {
        var done: [String] = []
        for name in slots.keys.sorted() where await close(name) { done.append(name) }
        if !done.isEmpty { record(done, .requested, "") }
    }

    /// Mac を守るために降ろす（nil ならすべて）。しばらくは、ほかのアプリの頼みで読み込み直さない
    public func unloadForProtection(_ names: [String]? = nil, reason: UnloadReason = .protection, detail: String = "") async {
        cooldownUntil = now + Self.cooldownSeconds
        margin.unloaded((names ?? Array(slots.keys)).compactMap { slots[$0] }.filter(\.ready).map(\.info.gb), now: now)
        var done: [String] = []
        for name in names ?? slots.keys.sorted() where await close(name) { done.append(name) }
        if !done.isEmpty { record(done, reason, detail) }
    }

    /// 降ろしたら true（読み込んでいない・読み込み中なら false）
    private func close(_ name: String) async -> Bool {
        guard let slot = slots[name], slot.ready else { return false }
        slots[name] = nil
        await slot.engine?.close()
        await slot.embedder?.close()
        await slot.maker?.close()
        await slot.trainer?.close()
        Engine.releaseMemory()
        return true
    }

    private func record(_ names: [String], _ reason: UnloadReason, _ detail: String) {
        let u = LastUnload(models: names, reason: reason, detail: detail, at: Date())
        lastUnload = u
        log(ModelLog.unloaded(u))
    }
}
