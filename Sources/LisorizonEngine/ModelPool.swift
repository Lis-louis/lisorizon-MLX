import Foundation
import ServerCore

/// この Mac にあるモデル 1 つ
public struct ModelInfo: Sendable, Hashable, Identifiable {
    public var name: String
    public var url: URL
    public var gb: Double
    /// 会話のモデルか、埋め込みのモデルか
    public var kind: ModelKind
    public var id: String { url.path }
    public init(name: String, url: URL, gb: Double, kind: ModelKind = .chat) { self.name = name; self.url = url; self.gb = gb; self.kind = kind }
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
        public init(budgetGB: Double, vision: @escaping @Sendable (String) -> Bool? = { _ in nil }, blocker: @escaping @Sendable () -> String? = { nil },
                    available: @escaping @Sendable () -> Double? = { nil },
                    lowMemory: @escaping @Sendable (Double, Double) -> String = { String(format: "not enough free memory: the model needs about %.0f GB, but %.0f GB is free", $0, $1) },
                    reclaim: @escaping @Sendable (Double) async -> Double = { _ in 0 },
                    largeGB: Double = .infinity,
                    contextMode: ContextMode = .auto, contextTokens: Int = 16_384, growForWork: Bool = true) {
            self.largeGB = largeGB; self.reclaim = reclaim
            self.budgetGB = budgetGB; self.vision = vision; self.blocker = blocker; self.available = available; self.lowMemory = lowMemory
            self.contextMode = contextMode; self.contextTokens = contextTokens; self.growForWork = growForWork
        }
    }

    private struct Slot {
        var info: ModelInfo
        var engine: Engine?
        var embedder: Embedder?
        var leases: Set<UUID> = []
        var lastUsed: Double
        /// 最後に使った時刻（起動してからの秒）
        var usedAt = ProcessInfo.processInfo.systemUptime
        /// 読み込み終わったか
        var ready: Bool { engine != nil || embedder != nil }
        var busy: Bool { !leases.isEmpty || engine?.busy == true || embedder?.busy == true || !ready }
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
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    public init(policy: Policy) { self.policy = policy }

    public func setCatalog(_ models: [ModelInfo]) { catalog = models }
    public func setPolicy(_ p: Policy) { policy = p }
    public var models: [ModelInfo] { catalog }

    public var loaded: [LoadedModel] {
        slots.values.sorted { $0.info.name < $1.info.name }.map {
            LoadedModel(name: $0.info.name, gb: $0.info.gb, vision: $0.engine?.vision ?? false,
                        busy: !$0.leases.isEmpty || $0.engine?.busy == true || $0.embedder?.busy == true,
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
    public func lease(_ name: String?, autoLoad: Bool, fromApp: Bool = false) async throws -> Lease {
        let started = ProcessInfo.processInfo.systemUptime
        while true {
            try Task.checkCancellation()
            let want: String
            if let name { want = name }
            else if let recent { want = recent }
            else { throw APIError(503, "no model is loaded") }
            if catalog.first(where: { $0.name == want })?.kind == .embedding {
                throw APIError(400, "the model '\(want)' is an embedding model; use /v1/embeddings")
            }
            if var slot = slots[want], let engine = slot.engine {
                let ticket = UUID()
                slot.leases.insert(ticket); clock += 1; slot.lastUsed = clock; slot.usedAt = ProcessInfo.processInfo.systemUptime
                slots[want] = slot
                return Lease(engine: engine, ticket: ticket)
            }
            if slots[want] == nil {
                guard autoLoad else { throw APIError(404, "model '\(want)' is not loaded") }
                try await load(want, fromApp: fromApp)
            } else {
                // ほかの頼みが読み込んでいる
                try await Task.sleep(for: .milliseconds(200))
            }
            if ProcessInfo.processInfo.systemUptime - started > Self.maxWait { throw APIError(503, "timed out waiting for the model") }
        }
    }

    /// 埋め込みに使うモデルを借りる。name が nil なら、読み込み済みの埋め込みのモデル、無ければこの Mac にある埋め込みのモデルが 1 つだけならそれ
    public func leaseEmbedder(_ name: String?, autoLoad: Bool, fromApp: Bool = false) async throws -> EmbedLease {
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
                slot.leases.insert(ticket); clock += 1; slot.lastUsed = clock; slot.usedAt = ProcessInfo.processInfo.systemUptime
                slots[want] = slot
                return EmbedLease(embedder: embedder, ticket: ticket)
            }
            if slots[want] == nil {
                guard autoLoad else { throw APIError(404, "model '\(want)' is not loaded") }
                try await load(want, fromApp: fromApp)
            } else {
                try await Task.sleep(for: .milliseconds(200))
            }
            if ProcessInfo.processInfo.systemUptime - started > Self.maxWait { throw APIError(503, "timed out waiting for the model") }
        }
    }

    public func release(_ lease: EmbedLease) { release(ticket: lease.ticket) }

    public func release(_ lease: Lease) { release(ticket: lease.ticket) }

    private func release(ticket: UUID) {
        for (name, var slot) in slots where slot.leases.contains(ticket) {
            slot.leases.remove(ticket); clock += 1; slot.lastUsed = clock; slot.usedAt = ProcessInfo.processInfo.systemUptime
            slots[name] = slot
        }
    }

    /// 読み込む（もう読み込んであれば何もしない）。メモリが足りなければ、使っていないモデルを降ろし、使い中なら空くのを待つ
    public func load(_ name: String, fromApp: Bool = false) async throws {
        guard let info = catalog.first(where: { $0.name == name }) else { throw APIError(404, "model '\(name)' was not found") }
        if fromApp, slots[name] == nil, now < cooldownUntil {
            throw APIError(503, "models were just unloaded to protect this Mac; try again later", code: APIError.modelCooldown, retryAfter: Int((cooldownUntil - now).rounded(.up)))
        }
        // 読み込みは 1 つずつ（同時に読むとメモリが一度に増える）
        try await loads.enter()
        defer { Task { await self.loads.leave() } }
        let started = ProcessInfo.processInfo.systemUptime
        while true {
            try Task.checkCancellation()
            if slots[name] != nil { return }
            let entries = slots.values.map { PoolEntry(name: $0.info.name, gb: $0.info.gb, busy: $0.busy, lastUsed: $0.lastUsed, idleSeconds: now - $0.usedAt,
                                                       companion: $0.info.kind == .embedding) }
            switch PoolPlanner.plan(want: name, wantGB: info.gb, loaded: entries, budgetGB: policy.budgetGB,
                                    largeGB: policy.largeGB, keepRecentSeconds: fromApp ? Self.keepRecentSeconds : 0, companion: info.kind == .embedding) {
            case .ready: return
            case .tooLarge: throw APIError(400, "the model '\(name)' is too large for the memory limit")
            case .tooSoon(let wait):
                throw APIError(503, "another model is in use; try again later", code: APIError.modelInUse, retryAfter: Int(wait.rounded(.up)))
            case .wait:
                if ProcessInfo.processInfo.systemUptime - started > Self.maxWait { throw APIError(503, "timed out waiting for memory") }
                try await Task.sleep(for: .milliseconds(500))
            case .load(let evict):
                // 降ろした分は、すぐには空きの数に出ないことがあるので足しておく
                let freed = evict.compactMap { slots[$0]?.info.gb }.reduce(0) { $0 + PoolPlanner.cost($1) }
                for e in evict { await unload(e) }
                if let why = policy.blocker() { throw APIError(503, why, code: APIError.memoryLow, retryAfter: 60) }
                // 割合の上限に収まっても、ほかのアプリが使っていて本当の空きが足りなければ読み込まない（スワップを防ぐ）
                let need = PoolPlanner.cost(info.gb) + PoolPlanner.reserveGB
                if var free = policy.available(), need > free + freed {
                    // 使っていないプログラムを閉じて空けられれば、空いた分で読み込む
                    if await policy.reclaim(need - free - freed) > 0, let after = policy.available() { free = after }
                    if need > free + freed {
                        throw APIError(503, policy.lowMemory(need, free + freed), code: APIError.memoryLow, retryAfter: 60)
                    }
                }
                clock += 1
                slots[name] = Slot(info: info, engine: nil, lastUsed: clock)
                do {
                    if info.kind == .embedding {
                        let embedder = try await Embedder(name: name, directory: info.url, gate: gate)
                        if let why = policy.blocker() { await embedder.close(); slots[name] = nil; Engine.releaseMemory(); throw APIError(503, why, code: APIError.memoryLow, retryAfter: 60) }
                        slots[name]?.embedder = embedder
                    } else {
                        let engine = try await Engine(name: name, directory: info.url, vision: policy.vision(name), gate: gate)
                        // 読み込んでいる間に危なくなったら使わない
                        if let why = policy.blocker() { await engine.close(); slots[name] = nil; Engine.releaseMemory(); throw APIError(503, why, code: APIError.memoryLow, retryAfter: 60) }
                        slots[name]?.engine = engine
                    }
                } catch let e as APIError { slots[name] = nil; throw e }
                catch { slots[name] = nil; throw APIError(500, "could not load the model: \(error.localizedDescription)") }
                return
            }
        }
    }

    /// 降ろす。生成中なら取り消して、終わるのを待つ
    public func unload(_ name: String) async {
        guard let slot = slots[name], slot.ready else { return }
        slots[name] = nil
        await slot.engine?.close()
        await slot.embedder?.close()
        Engine.releaseMemory()
    }

    public func unloadAll() async {
        for name in slots.keys { await unload(name) }
    }

    /// Mac を守るために降ろす（nil ならすべて）。しばらくは、ほかのアプリの頼みで読み込み直さない
    public func unloadForProtection(_ names: [String]? = nil) async {
        cooldownUntil = now + Self.cooldownSeconds
        for name in names ?? Array(slots.keys) { await unload(name) }
    }
}
