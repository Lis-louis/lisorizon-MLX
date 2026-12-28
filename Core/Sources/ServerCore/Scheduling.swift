import Foundation

/// 頼みの優先度。同じ優先度なら先に来た順。
public enum Priority: String, Codable, Sendable, CaseIterable, Identifiable {
    case low, normal, high
    public var id: String { rawValue }
    public var rank: Int { switch self { case .low: 0; case .normal: 1; case .high: 2 } }
}

/// 生成の順番待ち。一度に 1 つだけ通す。優先度の高い頼みが先。
/// 同じ優先度では、アプリ（owner）ごとにかわりばんこにする（一つのアプリが頼み続けても、ほかのアプリが待たされ続けない）。
/// 同じアプリの中では先に来た順。取り消された待ち人は列から外れる。
public actor PriorityGate {
    private struct Waiter {
        let id: UUID, rank: Int, order: Int, owner: String
        let continuation: CheckedContinuation<Void, any Error>
    }
    private var busy = false
    private var waiting: [Waiter] = []
    private var counter = 0
    /// アプリごとに、最後に通した番号
    private var served: [String: Int] = [:]

    public init() {}

    /// 待っている数（いま動いているものは数えない）
    public var waitingCount: Int { waiting.count }
    public var isBusy: Bool { busy }

    public func enter(_ priority: Priority = .normal, owner: String = "") async throws {
        try Task.checkCancellation()
        counter += 1
        if !busy { busy = true; served[owner] = counter; return }
        let id = UUID()
        let order = counter
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) }
                else { waiting.append(Waiter(id: id, rank: priority.rank, order: order, owner: owner, continuation: c)) }
            }
        } onCancel: {
            Task { await self.drop(id) }
        }
    }

    public func leave() {
        // 優先度が高い → 長く通していないアプリ → 先に来た、の順で選ぶ
        func key(_ w: Waiter) -> (Int, Int, Int) { (w.rank, -(served[w.owner] ?? 0), -w.order) }
        guard let next = waiting.indices.max(by: { key(waiting[$0]) < key(waiting[$1]) }) else { busy = false; return }
        let w = waiting.remove(at: next)
        counter += 1; served[w.owner] = counter
        if served.count > 256 { served = served.filter { name, _ in waiting.contains { $0.owner == name } } }
        w.continuation.resume()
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
    /// 最後に使ってからの秒数
    public var idleSeconds: Double
    /// 付き添いのモデル（埋め込みのような小さなモデル）。大きいモデルの隣に置いてよく、大きいモデルを読むときも降ろさない
    /// （メモリが足りないときは、ほかのモデルと同じく長く使っていない順に降ろす）
    public var companion: Bool
    public init(name: String, gb: Double, busy: Bool, lastUsed: Double, idleSeconds: Double = .infinity, companion: Bool = false) {
        self.name = name; self.gb = gb; self.busy = busy; self.lastUsed = lastUsed; self.idleSeconds = idleSeconds; self.companion = companion
    }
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
    /// 使ったばかりのモデルを降ろすことになるので、この秒数あとまで入れ替えない
    case tooSoon(Double)
}

/// メモリが足りなくて降ろした直後は、同じ大きさ以上のモデルを読み込むのに、いつもより広い空きを求める。
/// 空きぎりぎりで載せると、ほかのアプリが押されて警告が出て、また降ろす。これをくり返すと SSD と時間のむだになる（2026-12-14）
public struct PressureMargin: Sendable, Equatable {
    /// 足す空き（GB）
    public static let gb = 2.0
    /// 足しておく時間（秒）
    public static let seconds = 1800.0
    /// 降ろした中でいちばん大きいモデル（GB）。これより小さいモデルには足さない
    private var fromGB = Double.infinity
    private var until = 0.0

    public init() {}

    /// メモリのために降ろした（sizes：降ろしたモデルの大きさ GB）
    public mutating func unloaded(_ sizes: [Double], now: Double) {
        guard let largest = sizes.max() else { return }
        fromGB = now < until ? min(fromGB, largest) : largest
        until = now + Self.seconds
    }
    public func extraGB(for gb: Double, now: Double) -> Double { now < until && gb >= fromGB ? Self.gb : 0 }
}

/// メモリの上限の中で、どのモデルを降ろして読み込むかを決める
public enum PoolPlanner {
    /// モデルの重みに加えて、計算の作業に要るメモリの見込み
    public static let overhead = 1.15
    /// 読み込んだあとも、ほかのアプリのために空けておくメモリ（GB）
    public static let reserveGB = 2.0

    public static func cost(_ gb: Double) -> Double { gb * overhead }
    /// 作業分も含めて測ったメモリ（画像のモデル）を、cost で同じ値に戻る大きさにする（作業分を二重に数えない）
    public static func size(measuredGB: Double) -> Double { measuredGB / overhead }

    /// 本当の空きが shortGB 足りないとき、空けるために降ろすモデル（長く使っていない順に、要る分だけ）。
    /// 使用中のものと、keepRecentSeconds より最近使ったものは選ばない。全部降ろしても足りなければ、むだに降ろさないよう空を返す
    public static func makeRoom(shortGB: Double, loaded: [PoolEntry], keepRecentSeconds: Double = 0) -> [String] {
        var left = shortGB, out: [String] = []
        for e in loaded.filter({ !$0.busy && $0.idleSeconds >= keepRecentSeconds }).sorted(by: { $0.lastUsed < $1.lastUsed }) where left > 0 {
            out.append(e.name); left -= cost(e.gb)
        }
        return left > 0 ? [] : out
    }

    /// - Parameters:
    ///   - budgetGB: モデルに使ってよいメモリの合計
    ///   - largeGB: これ以上を使う「大きいモデル」は、ほかのモデルと並べて読み込まない（Mac のメモリの 40%）
    ///   - keepRecentSeconds: これより最近使ったモデルは降ろさない（アプリ同士が別々のモデルを頼み合って、入れ替えを繰り返さないため）
    ///   - companion: 読みたいモデルが付き添いのモデル（埋め込みなど）か。付き添いは大きいモデルの隣に置ける
    public static func plan(want: String, wantGB: Double, loaded: [PoolEntry], budgetGB: Double,
                            largeGB: Double = .infinity, keepRecentSeconds: Double = 0, companion: Bool = false) -> PoolPlan {
        if loaded.contains(where: { $0.name == want }) { return .ready }
        let need = cost(wantGB)
        guard need <= budgetGB else { return .tooLarge }
        // 大きいモデルを読むならほかをすべて、小さいモデルを読むなら大きいモデルを、先に降ろす（付き添いのモデルは、どちらでも降ろさない・降ろさせない）
        let others = loaded.filter { !$0.companion }
        var evict = companion ? [] : need >= largeGB ? others : others.filter { cost($0.gb) >= largeGB }
        var free = budgetGB - loaded.reduce(0) { $0 + cost($1.gb) } + evict.reduce(0) { $0 + cost($1.gb) }
        // 足りなければ、長く使っていない順に降ろす
        for e in loaded.filter({ e in !e.busy && !evict.contains { $0.name == e.name } }).sorted(by: { $0.lastUsed < $1.lastUsed }) where free < need {
            evict.append(e)
            free += cost(e.gb)
        }
        if free < need || evict.contains(where: \.busy) { return .wait }
        if let recent = evict.map(\.idleSeconds).min(), recent < keepRecentSeconds { return .tooSoon(keepRecentSeconds - recent) }
        return .load(evict: evict.map(\.name))
    }
}

/// 頼みの数の上限。アプリごとと全体で、同時に受けている頼み（待っているものを含む）を数える
public final class Admission: @unchecked Sendable {
    public let perCaller: Int, total: Int
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var sum = 0
    public init(perCaller: Int = 4, total: Int = 16) { self.perCaller = perCaller; self.total = total }

    /// 受けられなければ 429 を投げる。受けたら、終わったときに leave を呼ぶ
    public func enter(_ who: String) throws {
        try lock.withLock {
            if sum >= total { throw APIError(429, "too many requests are waiting; try again later", code: APIError.tooManyRequests, retryAfter: 5) }
            if counts[who, default: 0] >= perCaller {
                throw APIError(429, "this app already has \(perCaller) requests running or waiting; try again later", code: APIError.tooManyRequests, retryAfter: 5)
            }
            counts[who, default: 0] += 1; sum += 1
        }
    }
    public func leave(_ who: String) {
        lock.withLock {
            guard let n = counts[who], n > 0 else { return }
            counts[who] = n == 1 ? nil : n - 1; sum -= 1
        }
    }
    public var running: Int { lock.withLock { sum } }
}

/// モデルを読み込む順番待ち（キュー）。ほかのアプリの頼みは、断らずに順番が来るまで待つ（必ず実行する）。
/// ほかのアプリが読み込んだモデルは、使われずに「使っていないモデルを降ろす」時間がたって自然に降りるまで待ち、無理に降ろさない
public enum LoadQueue {
    /// 待っている理由
    public enum Reason: String, Sendable, Equatable {
        /// 前の頼みが読み込み中（列に並んでいる）
        case queued
        /// 使い中のモデルが空くのを待つ
        case modelInUse = "model_in_use"
        /// ほかのアプリが最近使ったモデルが、使われずに降りるのを待つ
        case modelRecentlyUsed = "model_recently_used"
        /// 空きメモリが足りない
        case memory
        /// Mac の保護（熱・メモリ）で止まっている・降ろした直後
        case protection
    }

    public enum Step: Sendable, Equatable {
        /// 読み込んでよい（evict を降ろしてから）
        case load(evict: [String])
        /// もう読み込んである
        case ready
        /// 待ってから見直す
        case wait(Reason, seconds: Double)
        /// 待っても読み込めない（大きすぎる・待ちすぎ・アプリの中の頼み）
        case fail(APIError)
    }

    /// ほかのアプリの頼みが待つ上限（秒）。モデルが降りるのを待っても、ふつうはこの中に収まる
    public static let maxWait: Double = 1800
    /// アプリの中の頼み（画面・CLI ではない）が待つ上限（秒。今までと同じ）
    public static let inAppMaxWait: Double = 600

    /// 入れ替えの計画を、キューで待つか進むかにする
    public static func step(_ plan: PoolPlan, fromApp: Bool, waited: Double) -> Step {
        switch plan {
        case .ready: return .ready
        case .load(let evict): return .load(evict: evict)
        case .tooLarge: return .fail(APIError(400, "the model is too large for the memory limit"))
        case .wait: return waitOrFail(.modelInUse, seconds: 0.5, fromApp: fromApp, waited: waited)
        case .tooSoon(let s): return waitOrFail(.modelRecentlyUsed, seconds: min(max(s, 0.5), 5), fromApp: fromApp, waited: waited)
        }
    }

    /// 読み込もうとしたが、保護・空きメモリで止められたとき。ほかのアプリの頼みは待つ。アプリの中の頼みは今までどおり断る
    public static func blocked(_ reason: Reason, error: APIError, fromApp: Bool, waited: Double) -> Step {
        guard fromApp else { return .fail(error) }
        return waitOrFail(reason, seconds: 5, fromApp: true, waited: waited)
    }

    static func waitOrFail(_ r: Reason, seconds: Double, fromApp: Bool, waited: Double) -> Step {
        if waited > (fromApp ? maxWait : inAppMaxWait) {
            return .fail(APIError(503, "waited too long for the model (\(r.rawValue)); try again later", code: APIError.queueTimeout, retryAfter: 60))
        }
        return .wait(r, seconds: seconds)
    }

    /// 待っている頼みの、ストリームに流す知らせ（SSE のコメント行。OpenAI の読み手は読み飛ばす）
    public static func keepAlive(_ r: Reason, position: Int, waited: Double) -> Data {
        Data(": lisorizon queue reason=\(r.rawValue) position=\(position) waited=\(Int(waited))\n\n".utf8)
    }
}
