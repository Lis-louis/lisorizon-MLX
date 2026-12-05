import Testing
@testable import ProtectionCore

@Suite struct ProtectionTests {
    func engine(_ s: ProtectionSettings = .balanced) -> ProtectionEngine { ProtectionEngine(settings: s) }

    @Test func coolRunsAtFullSpeed() {
        var e = engine()
        #expect(e.update(Reading(chipC: 60), now: 0) == Decision(duty: 1))
    }
    @Test func slowsAtOnceAndRecoversGradually() {
        var e = engine()
        let hot = e.update(Reading(chipC: 89), now: 0).duty
        #expect(abs(hot - 0.2) < 1e-9)
        #expect(abs(e.update(Reading(chipC: 60), now: 1).duty - 0.23) < 1e-9)
    }
    @Test func hotterIsNeverFaster() {
        var last = 1.0
        for c in stride(from: 50.0, through: 110, by: 0.5) {
            let d = ProtectionEngine.target(Reading(chipC: c), .balanced)
            #expect(d <= last && d >= 0.2)
            last = d
        }
    }
    @Test func haltsUntilCoolThenWaits() {
        var e = engine()
        #expect(e.update(Reading(chipC: 90), now: 0).reasons == [.chipHot])
        #expect(e.update(Reading(chipC: 85), now: 1).isHalted)
        #expect(e.update(Reading(chipC: 74), now: 2).isHalted)
        #expect(e.update(Reading(chipC: 74), now: 121).isHalted)
        let back = e.update(Reading(chipC: 74), now: 122)
        #expect(!back.isHalted && back.duty < 0.3)
    }
    @Test func reheatingRestartsTheWait() {
        var e = engine()
        _ = e.update(Reading(chipC: 91), now: 0)
        _ = e.update(Reading(chipC: 70), now: 1)
        _ = e.update(Reading(chipC: 91), now: 100)
        _ = e.update(Reading(chipC: 70), now: 101)
        #expect(e.update(Reading(chipC: 70), now: 130).isHalted)
        #expect(!e.update(Reading(chipC: 70), now: 221).isHalted)
    }
    @Test func lostSensorUsesSystemLevel() {
        var e = engine()
        _ = e.update(Reading(chipC: 89), now: 0)
        #expect(e.update(Reading(chipC: nil), now: 1).duty > 0.2)     // 遅いまま残らない
        var f = engine()
        #expect(f.update(Reading(chipC: nil, thermal: .fair), now: 0).duty == 0.3)
        var h = engine()
        #expect(h.update(Reading(chipC: nil), now: 0).duty == 0.5)     // 正常に見えても全速にしない
        #expect(f.update(Reading(chipC: nil, thermal: .serious), now: 1).reasons == [.systemHot])
    }
    @Test func lostSensorDoesNotHaltForever() {
        var e = engine()
        _ = e.update(Reading(chipC: 95), now: 0)
        _ = e.update(Reading(chipC: nil), now: 1)
        #expect(!e.update(Reading(chipC: nil), now: 121).isHalted)
    }
    @Test func otherLimitsHalt() {
        var a = engine(), b = engine(), c = engine(), d = engine()
        #expect(a.update(Reading(chipC: 50, swapGB: 4), now: 0).reasons == [.swap])
        #expect(b.update(Reading(chipC: 50, memory: .critical), now: 0).reasons == [.memory])
        #expect(c.update(Reading(chipC: 50, onBattery: true, batteryPercent: 19), now: 0).reasons == [.battery])
        #expect(!d.update(Reading(chipC: 50, onBattery: false, batteryPercent: 5), now: 0).isHalted)
    }
    @Test func protectionCannotBeSwitchedOff() {
        let wild = ProtectionSettings(startC: 999, slowestC: 999, haltC: 999, resumeC: 999, minDuty: 1, maxRise: 9,
                                      swapHaltGB: 999, cooldownSeconds: 0, batteryFloorPercent: 0)
        var e = engine(wild)
        #expect(e.update(Reading(chipC: 95), now: 0).isHalted)
        var f = engine(); f.settings = wild
        #expect(f.update(Reading(chipC: 50, swapGB: 4), now: 0).isHalted)
        let s = wild.clamped
        #expect(s.startC < s.slowestC && s.slowestC < s.haltC && s.resumeC < s.haltC && s.minDuty <= 0.5)
    }
    @Test func brokenNumbersFallBack() {
        var s = ProtectionSettings.balanced
        s.haltC = .nan; s.swapHaltGB = .infinity; s.minDuty = -.infinity
        #expect(s.clamped.haltC == 90 && s.clamped.swapHaltGB == 4 && s.clamped.minDuty == 0.2)
        #expect([ProtectionSettings.gentle, .balanced, .loosest].allSatisfy { $0.clamped == $0 })
    }
    @Test func restMatchesDuty() {
        #expect(Pacing.rest(work: 1, duty: 1) == 0)
        #expect(Pacing.rest(work: 1, duty: 0.5) == 1)
        #expect(abs(Pacing.rest(work: 0.1, duty: 0.2) - 0.4) < 1e-9)
        #expect(abs(Pacing.rest(work: 100, duty: 0.1) - 900) < 1e-6)     // 長い計算のあとも十分休む
    }
}

@Suite struct MemoryGuardTests {
    let idle = MemoryGuard.Model(name: "a", busy: false, idleSeconds: 0)
    @Test func nothingLoadedDoesNothing() {
        var g = MemoryGuard(idleSeconds: 600)
        #expect(g.check(Reading(memory: .critical), models: [], now: 0) == nil)
    }
    @Test func unloadsAfterIdleTime() {
        var g = MemoryGuard(idleSeconds: 600)
        #expect(g.check(Reading(swapGB: 0), models: [.init(name: "a", busy: false, idleSeconds: 599)], now: 0) == nil)
        #expect(g.check(Reading(swapGB: 0), models: [.init(name: "a", busy: false, idleSeconds: 600)], now: 1) == .unload(["a"], .idle))
        #expect(g.check(Reading(swapGB: 0), models: [.init(name: "a", busy: true, idleSeconds: 900)], now: 2) == nil)
    }
    @Test func criticalPressureUnloadsEverything() {
        var g = MemoryGuard(idleSeconds: 600)
        #expect(g.check(Reading(memory: .critical), models: [.init(name: "a", busy: true, idleSeconds: 0)], now: 0) == .unloadAll(.pressure))
    }
    @Test func warningUnloadsUnusedModelsAtOnce() {
        var g = MemoryGuard(idleSeconds: 600)
        let models = [idle, .init(name: "b", busy: true, idleSeconds: 0)]
        #expect(g.check(Reading(memory: .warning), models: models, now: 0) == .unload(["a"], .pressure))
    }
    @Test func swappingOutIsNoticed() {
        var g = MemoryGuard(idleSeconds: 600)
        #expect(g.check(Reading(swapGB: 1, swappedOutGB: 5.0), models: [idle], now: 0) == nil)
        #expect(g.check(Reading(swapGB: 1, swappedOutGB: 5.02), models: [idle], now: 1) == nil)
        #expect(g.check(Reading(swapGB: 1, swappedOutGB: 5.2), models: [idle], now: 2) == .unload(["a"], .swapping))
    }
    @Test func oldSwapOutsDoNotCount() {
        var g = MemoryGuard(idleSeconds: 600)
        _ = g.check(Reading(swapGB: 1, swappedOutGB: 5.0), models: [idle], now: 0)
        #expect(g.check(Reading(swapGB: 1, swappedOutGB: 5.5), models: [idle], now: 30) == nil)
        #expect(g.check(Reading(swapGB: 1, swappedOutGB: 5.5), models: [idle], now: 31) == nil)
    }
    @Test func busyModelGetsAGracePeriod() {
        var g = MemoryGuard(idleSeconds: 600)
        let busy = [MemoryGuard.Model(name: "a", busy: true, idleSeconds: 0)]
        #expect(g.check(Reading(memory: .warning), models: busy, now: 0) == nil)
        #expect(g.check(Reading(memory: .warning), models: busy, now: 10) == nil)
        #expect(g.check(Reading(memory: .warning), models: busy, now: 15) == .unloadAll(.pressure))
        // 落ち着けば数え直す
        #expect(g.check(Reading(), models: busy, now: 16) == nil)
        #expect(g.check(Reading(memory: .warning), models: busy, now: 17) == nil)
    }
    @Test func swapGrowthSinceLoadingUnloads() {
        var g = MemoryGuard(idleSeconds: 600)
        let busy = [MemoryGuard.Model(name: "a", busy: true, idleSeconds: 0)]
        #expect(g.check(Reading(swapGB: 3.0), models: busy, now: 0) == nil)
        #expect(g.check(Reading(swapGB: 3.8), models: busy, now: 1) == nil)
        #expect(g.check(Reading(swapGB: 4.0), models: busy, now: 2) == .unloadAll(.swapGrew))
        // 前からあったスワップは数えない
        #expect(g.check(Reading(swapGB: 4.0), models: [], now: 3) == nil)
        #expect(g.check(Reading(swapGB: 4.0), models: busy, now: 4) == nil)
    }
}
