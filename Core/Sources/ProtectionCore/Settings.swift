import Foundation

/// 保護の設定。どんな値を入れても `clamped` が最低限の保護を残す。
public struct ProtectionSettings: Codable, Sendable, Equatable {
    /// この温度から遅くし始める（℃）
    public var startC: Double
    /// この温度で一番遅くする（℃）
    public var slowestC: Double
    /// この温度で一時停止する（℃）
    public var haltC: Double
    /// 停止後、この温度を下回るまで再開しない（℃）
    public var resumeC: Double
    /// 一番遅いときの速さ（0〜1）
    public var minDuty: Double
    /// 1 回の測定で上げてよい速さ（下げるのはすぐ）
    public var maxRise: Double
    /// スワップがこの量に達したら一時停止する（GB）
    public var swapHaltGB: Double
    /// 停止の原因が消えてから再開するまで待つ秒数
    public var cooldownSeconds: Double
    /// 電池で動くとき、残りがこれ未満なら一時停止する（%）
    public var batteryFloorPercent: Int

    public init(startC: Double, slowestC: Double, haltC: Double, resumeC: Double, minDuty: Double, maxRise: Double,
                swapHaltGB: Double, cooldownSeconds: Double, batteryFloorPercent: Int) {
        self.startC = startC; self.slowestC = slowestC; self.haltC = haltC; self.resumeC = resumeC
        self.minDuty = minDuty; self.maxRise = maxRise; self.swapHaltGB = swapHaltGB
        self.cooldownSeconds = cooldownSeconds; self.batteryFloorPercent = batteryFloorPercent
    }

    public static let gentle = ProtectionSettings(startC: 70, slowestC: 82, haltC: 85, resumeC: 70, minDuty: 0.2, maxRise: 0.03,
                                                  swapHaltGB: 2, cooldownSeconds: 120, batteryFloorPercent: 30)
    public static let balanced = ProtectionSettings(startC: 75, slowestC: 85, haltC: 90, resumeC: 75, minDuty: 0.2, maxRise: 0.03,
                                                    swapHaltGB: 4, cooldownSeconds: 120, batteryFloorPercent: 20)
    /// 利用者が変えられる一番ゆるい値
    public static let loosest = ProtectionSettings(startC: 88, slowestC: 94, haltC: 95, resumeC: 88, minDuty: 0.5, maxRise: 0.1,
                                                   swapHaltGB: 4, cooldownSeconds: 30, batteryFloorPercent: 10)

    /// 安全な範囲に直した値。数でない値（NaN など）は標準に戻す。
    public var clamped: ProtectionSettings {
        let base = Self.balanced, max = Self.loosest
        func fit(_ v: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? Swift.min(Swift.max(v, range.lowerBound), range.upperBound) : fallback
        }
        var s = self
        s.haltC = fit(haltC, 60...max.haltC, base.haltC)
        s.slowestC = Swift.min(fit(slowestC, 50...max.slowestC, base.slowestC), s.haltC - 1)
        s.startC = Swift.min(fit(startC, 40...max.startC, base.startC), s.slowestC - 1)
        s.resumeC = Swift.min(fit(resumeC, 40...max.resumeC, base.resumeC), s.haltC - 5)
        s.minDuty = fit(minDuty, 0.05...max.minDuty, base.minDuty)
        s.maxRise = fit(maxRise, 0.005...max.maxRise, base.maxRise)
        s.swapHaltGB = fit(swapHaltGB, 0.5...max.swapHaltGB, base.swapHaltGB)
        s.cooldownSeconds = fit(cooldownSeconds, max.cooldownSeconds...3600, base.cooldownSeconds)
        s.batteryFloorPercent = Swift.min(Swift.max(batteryFloorPercent, max.batteryFloorPercent), 90)
        return s
    }
}
