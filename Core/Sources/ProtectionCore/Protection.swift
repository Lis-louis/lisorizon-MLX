import Foundation

public enum ThermalLevel: Int, Codable, Sendable { case nominal, fair, serious, critical }
public enum MemoryLevel: Int, Codable, Sendable { case normal, warning, critical }

/// 1 回の測定。読めなかった値は nil（前の値で代用しない）。
public struct Reading: Sendable, Equatable {
    public var chipC: Double?
    public var thermal: ThermalLevel
    public var memory: MemoryLevel
    public var swapGB: Double?
    public var onBattery: Bool
    public var batteryPercent: Int?
    /// いま空いているメモリ（GB）。アクティビティモニタの「使用済みメモリ」を除いた分
    public var availableGB: Double?
    /// 起動してからスワップへ書き出した合計（GB）。増え方で「いまスワップしている」を見る
    public var swappedOutGB: Double?

    public init(chipC: Double? = nil, thermal: ThermalLevel = .nominal, memory: MemoryLevel = .normal,
                swapGB: Double? = nil, onBattery: Bool = false, batteryPercent: Int? = nil,
                availableGB: Double? = nil, swappedOutGB: Double? = nil) {
        self.chipC = chipC; self.thermal = thermal; self.memory = memory
        self.swapGB = swapGB; self.onBattery = onBattery; self.batteryPercent = batteryPercent
        self.availableGB = availableGB; self.swappedOutGB = swappedOutGB
    }
}

/// 止めている理由（言葉は画面側で日本語・英語にする）
public enum HaltReason: Sendable, Equatable, Hashable {
    case chipHot, systemHot, swap, memory, battery, coolingDown, sensorLost
}

public struct Decision: Sendable, Equatable {
    /// 動いてよい割合（停止中は 0）
    public var duty: Double
    public var reasons: [HaltReason]
    public var isHalted: Bool { !reasons.isEmpty }
    public init(duty: Double, reasons: [HaltReason] = []) { self.duty = duty; self.reasons = reasons }
}

/// 測定から、AI をどの速さで動かすかを決める。時計も測定も外から渡すので、そのままテストできる。
public struct ProtectionEngine: Sendable {
    public var settings: ProtectionSettings { didSet { settings = settings.clamped } }
    private var duty = 1.0
    private var heatLatched = false
    private var wasHalted = false
    private var clearedAt: TimeInterval?

    public init(settings: ProtectionSettings) { self.settings = settings.clamped }

    /// 温度から目標の速さを出す。温度が読めなければ macOS の段階で決める。
    public static func target(_ r: Reading, _ s: ProtectionSettings) -> Double {
        var result = 1.0
        if let chip = r.chipC, chip.isFinite {
            if chip > s.startC {
                let ratio = min(1, (chip - s.startC) / (s.slowestC - s.startC))
                result = 1 - ratio * (1 - s.minDuty)
            }
        } else {
            // 温度が読めないときは、全速にしない
            result = r.thermal == .nominal ? 0.5 : 0.3
        }
        // メモリが少し足りないときは、温度にかかわらず半分まで
        if r.memory == .warning { result = min(result, 0.5) }
        return max(s.minDuty, result)
    }

    /// `now` は増え続ける秒（時計合わせの影響を受けないもの）
    public mutating func update(_ r: Reading, now: TimeInterval) -> Decision {
        let s = settings
        var reasons: [HaltReason] = []
        if let chip = r.chipC, chip >= s.haltC { reasons.append(.chipHot) }
        if r.thermal.rawValue >= ThermalLevel.serious.rawValue { reasons.append(.systemHot) }
        if let swap = r.swapGB, swap >= s.swapHaltGB { reasons.append(.swap) }
        if r.memory == .critical { reasons.append(.memory) }
        if r.onBattery, let p = r.batteryPercent, p < s.batteryFloorPercent { reasons.append(.battery) }

        if reasons.contains(.chipHot) || reasons.contains(.systemHot) { heatLatched = true }
        if heatLatched {
            // 温度が読めなくなったら、古い熱い値で止め続けず macOS の段階で見る
            let cool = r.chipC.map { $0 < s.resumeC } ?? (r.thermal == .nominal)
            if cool && r.thermal.rawValue < ThermalLevel.serious.rawValue { heatLatched = false }
            else if reasons.isEmpty { reasons.append(.coolingDown) }
        }

        if reasons.isEmpty && wasHalted {
            let cleared = clearedAt ?? now
            clearedAt = cleared
            if now - cleared < s.cooldownSeconds { reasons = [.coolingDown] }
        } else if !reasons.isEmpty {
            clearedAt = nil
        }

        guard reasons.isEmpty else {
            wasHalted = true
            duty = s.minDuty   // 再開は一番遅い速さから
            return Decision(duty: 0, reasons: reasons)
        }
        wasHalted = false
        clearedAt = nil
        let target = Self.target(r, s)
        duty = target <= duty ? target : min(target, duty + s.maxRise)
        return Decision(duty: duty)
    }
}

/// 計算にかかった時間から、次の計算までに休む時間を出す。
public enum Pacing {
    public static func rest(work: TimeInterval, duty: Double) -> TimeInterval {
        guard work > 0, duty < 1 else { return 0 }
        return work * (1 / max(duty, 0.01) - 1)
    }
}
