import Foundation

/// 頼みの優先度。同じ優先度なら先に来た順。
public enum Priority: String, Codable, Sendable, CaseIterable, Identifiable {
    case low, normal, high
    public var id: String { rawValue }
    public var rank: Int { switch self { case .low: 0; case .normal: 1; case .high: 2 } }
}

/// 生成の順番待ち。一度に 1 つだけ通す。優先度の高い頼みが先、同じなら先に来た順。
/// 取り消された待ち人は列から外れる。
public actor PriorityGate {
    private struct Waiter {
        let id: UUID, rank: Int, order: Int
        let continuation: CheckedContinuation<Void, any Error>
    }
    private var busy = false
    private var waiting: [Waiter] = []
    private var counter = 0

    public init() {}

    /// 待っている数（いま動いているものは数えない）
    public var waitingCount: Int { waiting.count }
    public var isBusy: Bool { busy }

    public func enter(_ priority: Priority = .normal) async throws {
        try Task.checkCancellation()
        if !busy { busy = true; return }
        let id = UUID()
        counter += 1
        let order = counter
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) }
                else { waiting.append(Waiter(id: id, rank: priority.rank, order: order, continuation: c)) }
            }
        } onCancel: {
            Task { await self.drop(id) }
        }
    }

    public func leave() {
        guard let next = waiting.indices.max(by: { a, b in
            waiting[a].rank != waiting[b].rank ? waiting[a].rank < waiting[b].rank : waiting[a].order > waiting[b].order
        }) else { busy = false; return }
        waiting.remove(at: next).continuation.resume()
    }

    private func drop(_ id: UUID) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).continuation.resume(throwing: CancellationError())
    }
}

/// 読み込んでいるモデル 1 つの様子（入れ替えの判断に使う）
public struct PoolEntry: Sendable, Equatable {
    public var name: String
    public var gb: Double
    /// 使っている頼みがあるか
    public var busy: Bool
    /// 最後に使った時刻（大きいほど新しい）
    public var lastUsed: Double
    public init(name: String, gb: Double, busy: Bool, lastUsed: Double) { self.name = name; self.gb = gb; self.busy = busy; self.lastUsed = lastUsed }
}

public enum PoolPlan: Sendable, Equatable {
    /// もう読み込んである
    case ready
    /// 読み込む（先にこれらを降ろす）
    case load(evict: [String])
    /// 使い中のモデルが空くのを待つ
    case wait
    /// 上限より大きく、読み込めない
    case tooLarge
}

/// メモリの上限の中で、どのモデルを降ろして読み込むかを決める
public enum PoolPlanner {
    /// モデルの重みに加えて、計算の作業に要るメモリの見込み
    public static let overhead = 1.15
    /// 読み込んだあとも、ほかのアプリのために空けておくメモリ（GB）
    public static let reserveGB = 2.0

    public static func cost(_ gb: Double) -> Double { gb * overhead }

    /// - Parameters:
    ///   - budgetGB: モデルに使ってよいメモリの合計
    public static func plan(want: String, wantGB: Double, loaded: [PoolEntry], budgetGB: Double) -> PoolPlan {
        if loaded.contains(where: { $0.name == want }) { return .ready }
        let need = cost(wantGB)
        guard need <= budgetGB else { return .tooLarge }
        var free = budgetGB - loaded.reduce(0) { $0 + cost($1.gb) }
        if free >= need { return .load(evict: []) }
        var evict: [String] = []
        // 長く使っていない順に降ろす
        for e in loaded.filter({ !$0.busy }).sorted(by: { $0.lastUsed < $1.lastUsed }) {
            evict.append(e.name)
            free += cost(e.gb)
            if free >= need { return .load(evict: evict) }
        }
        return .wait
    }
}
