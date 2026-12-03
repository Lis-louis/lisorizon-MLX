import Foundation

/// 測定を続け、AI に「いまの速さ」を渡す。測定が止まったら一番遅くする。
public final class Governor: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: ProtectionEngine
    private var latest = Decision(duty: 0, reasons: [.coolingDown])
    private var latestReading = Reading()
    private var latestAt: TimeInterval?
    private var timer: DispatchSourceTimer?
    private let read: @Sendable () -> Reading
    private let clock: @Sendable () -> TimeInterval
    /// この秒数、測定が更新されなければ「測れていない」とみなす
    public static let staleSeconds: TimeInterval = 5
    /// この秒数を超えたら停止する
    public static let lostSeconds: TimeInterval = 15

    public init(settings: ProtectionSettings, read: @escaping @Sendable () -> Reading,
                clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        engine = ProtectionEngine(settings: settings); self.read = read; self.clock = clock
    }

    public var settings: ProtectionSettings {
        get { lock.withLock { engine.settings } }
        set { lock.withLock { engine.settings = newValue } }
    }

    public func start() {
        sample()
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.sample() }
        t.resume()
        lock.withLock { timer?.cancel(); timer = t }
    }
    public func stop() { lock.withLock { timer?.cancel(); timer = nil } }

    public func sample() {
        let reading = read(), now = clock()
        lock.withLock { latestReading = reading; latest = engine.update(reading, now: now); latestAt = now }
    }

    public var status: (decision: Decision, reading: Reading) { (decision, lock.withLock { latestReading }) }

    public var decision: Decision {
        let now = clock()
        return lock.withLock {
            guard let at = latestAt else { return latest }
            if now - at > Self.lostSeconds { return Decision(duty: 0, reasons: latest.reasons + [.sensorLost]) }
            guard now - at <= Self.staleSeconds, !latest.isHalted else {
                return latest.isHalted ? latest : Decision(duty: engine.settings.minDuty)
            }
            return latest
        }
    }
}

/// 計算の合間に休む。プロセスは止めないので、画面と API は固まらない。
public protocol Pacer: Sendable {
    /// いま休みが要るか（要るときだけ GPU を待つ。全速のときは先読みを止めない）
    var slowing: Bool { get }
    /// `work` 秒働いたあとに呼ぶ。休み終えたら戻る。`cancelled` が true になったらすぐ戻る。
    func rest(afterWork work: TimeInterval, cancelled: () -> Bool)
}

public struct GovernorPacer: Pacer {
    let governor: Governor
    public init(_ governor: Governor) { self.governor = governor }
    public var slowing: Bool { let d = governor.decision; return d.isHalted || d.duty < 0.999 }
    public func rest(afterWork work: TimeInterval, cancelled: () -> Bool) {
        let began = ProcessInfo.processInfo.systemUptime
        while !cancelled() {
            let d = governor.decision
            let rested = ProcessInfo.processInfo.systemUptime - began
            let left = d.isHalted ? 0.1 : Pacing.rest(work: work, duty: d.duty) - rested
            if left <= 0 { return }
            Thread.sleep(forTimeInterval: min(left, 0.1))
        }
    }
}

/// 休まない。効果を比べる測定だけに使う。
public struct NoPacer: Pacer {
    public init() {}
    public var slowing: Bool { false }
    public func rest(afterWork work: TimeInterval, cancelled: () -> Bool) {}
}
