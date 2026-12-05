import Foundation

/// 読み込んだモデルが Mac のメモリを圧迫しないように、いつ降ろすかを決める。
/// 時計も測定も外から渡すので、そのままテストできる。
///
/// 降ろすとき：
/// - しばらく使っていない（設定の分数）
/// - Mac が「メモリが足りなくなりそう」と知らせた（macOS のメモリ圧迫の合図）
/// - いま実際にスワップへ書き出している（直近の書き出しの量）
/// - モデルを読み込んでから、スワップが増えた
public struct MemoryGuard: Sendable {
    /// 読み込んでいるモデル 1 つの様子
    public struct Model: Sendable, Equatable {
        public var name: String
        /// 返事を作っている、または読み込み中
        public var busy: Bool
        /// 最後に使ってからの秒数
        public var idleSeconds: Double
        public init(name: String, busy: Bool, idleSeconds: Double) { self.name = name; self.busy = busy; self.idleSeconds = idleSeconds }
    }

    public enum Reason: Sendable, Equatable {
        /// しばらく使っていない
        case idle
        /// macOS がメモリの圧迫を知らせた
        case pressure
        /// いまスワップへ書き出している
        case swapping
        /// 読み込んでからスワップが増えた
        case swapGrew
    }

    public enum Action: Sendable, Equatable {
        /// 使っていないモデルを降ろす（返事を作っている途中のものは残す）
        case unload([String], Reason)
        /// 返事を止めてでも、すべて降ろす
        case unloadAll(Reason)
    }

    /// 使わないまま、この秒数がたったら降ろす
    public var idleSeconds: Double
    /// 直近 `window` 秒にスワップへ書き出した量がこれを超えたら「スワップしている」とみなす（GB）
    public var swapOutGB = 0.1
    public var window: Double = 10
    /// 読み込んでからスワップがこれだけ増えたら降ろす（GB）
    public var swapGrowGB = 1.0
    /// 返事の途中のモデルしかなく、圧迫やスワップがこの秒数続いたら、返事を止めて降ろす
    public var graceSeconds: Double = 15

    private var baseSwap: Double?
    private var samples: [(at: Double, out: Double)] = []
    private var troubleSince: Double?

    public init(idleSeconds: Double) { self.idleSeconds = idleSeconds }

    /// 測定のたびに呼ぶ。`now` は増え続ける秒
    public mutating func check(_ r: Reading, models: [Model], now: Double) -> Action? {
        guard !models.isEmpty else { baseSwap = nil; samples = []; troubleSince = nil; return nil }
        // 読み込み始めたときのスワップを基準にする
        if baseSwap == nil { baseSwap = r.swapGB }
        if let out = r.swappedOutGB { samples.append((now, out)) }
        samples.removeAll { now - $0.at > window }

        if r.memory == .critical { troubleSince = nil; return .unloadAll(.pressure) }
        if let base = baseSwap, let swap = r.swapGB, swap - base >= swapGrowGB { troubleSince = nil; baseSwap = swap; return .unloadAll(.swapGrew) }

        let swapping = samples.count >= 2 && (samples.last!.out - samples.first!.out) >= swapOutGB
        if swapping || r.memory == .warning {
            let reason: Reason = swapping ? .swapping : .pressure
            let free = models.filter { !$0.busy }.map(\.name)
            if !free.isEmpty { return .unload(free, reason) }
            // 返事の途中のモデルだけ。少し待っても続くなら止めて降ろす
            let since = troubleSince ?? now; troubleSince = since
            if now - since >= graceSeconds { troubleSince = nil; return .unloadAll(reason) }
            return nil
        }
        troubleSince = nil

        let idle = models.filter { !$0.busy && $0.idleSeconds >= idleSeconds }.map(\.name)
        return idle.isEmpty ? nil : .unload(idle, .idle)
    }
}
