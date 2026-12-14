import Foundation
import Testing
@testable import ServerCore

/// キュー：ほかのアプリの頼みは断らずに待つ。ほかのアプリのモデルは、使われずに降りる時間がたつまで降ろさない
@Suite struct LoadQueueTests {
    let five = 300.0   // 「使っていないモデルを降ろす」5 分
    func gpt(idle: Double, busy: Bool = false) -> PoolEntry { PoolEntry(name: "gpt-oss", gb: 11.2, busy: busy, lastUsed: 1, idleSeconds: idle) }

    @Test func anotherAppsRecentModelMakesItWaitNotFail() {
        // 鈴の gpt-oss を 30 秒前に使った：E4B は断らずに待つ（今までは model_in_use で断っていた）
        let plan = PoolPlanner.plan(want: "e4b", wantGB: 4.8, loaded: [gpt(idle: 30)], budgetGB: 16, keepRecentSeconds: five)
        #expect(plan == .tooSoon(270))
        #expect(LoadQueue.step(plan, fromApp: true, waited: 10) == .wait(.modelRecentlyUsed, seconds: 5))
        // 5 分使われなかったら、降ろして読み込む（そのころには「使っていないモデルを降ろす」で降りている）
        let later = PoolPlanner.plan(want: "e4b", wantGB: 4.8, loaded: [gpt(idle: 301)], budgetGB: 16, keepRecentSeconds: five)
        #expect(LoadQueue.step(later, fromApp: true, waited: 300) == .load(evict: ["gpt-oss"]))
    }
    @Test func busyModelMakesItWait() {
        let plan = PoolPlanner.plan(want: "e4b", wantGB: 4.8, loaded: [gpt(idle: 0, busy: true)], budgetGB: 16, keepRecentSeconds: five)
        #expect(LoadQueue.step(plan, fromApp: true, waited: 0) == .wait(.modelInUse, seconds: 0.5))
    }
    @Test func waitsUpTo30MinutesThenGivesUp() {
        #expect(LoadQueue.step(.wait, fromApp: true, waited: 1799) == .wait(.modelInUse, seconds: 0.5))
        guard case .fail(let e) = LoadQueue.step(.wait, fromApp: true, waited: 1801) else { Issue.record("待ちすぎで断らない"); return }
        #expect(e.code == APIError.queueTimeout && e.status == 503)
        // アプリの中の頼みは今までどおり 10 分
        guard case .fail = LoadQueue.step(.wait, fromApp: false, waited: 601) else { Issue.record("アプリの中は 10 分で断る"); return }
    }
    @Test func tooLargeNeverWaits() {
        guard case .fail(let e) = LoadQueue.step(.tooLarge, fromApp: true, waited: 0) else { Issue.record("大きすぎるのに待つ"); return }
        #expect(e.status == 400)
    }
    @Test func memoryAndProtectionWaitOnlyForOtherApps() {
        let low = APIError(503, "low", code: APIError.memoryLow)
        #expect(LoadQueue.blocked(.memory, error: low, fromApp: true, waited: 0) == .wait(.memory, seconds: 5))
        #expect(LoadQueue.blocked(.protection, error: low, fromApp: true, waited: 0) == .wait(.protection, seconds: 5))
        // アプリの画面の頼みは、今までどおりすぐ知らせる
        #expect(LoadQueue.blocked(.memory, error: low, fromApp: false, waited: 0) == .fail(low))
    }
    /// 2026-12-13：gpt-oss を空きぎりぎりで載せ、約 100 秒後に macOS の警告で降ろし、5 分後にまた載せることを 42 回くり返した
    @Test func needsMoreRoomAfterAPressureUnload() {
        var m = PressureMargin()
        #expect(m.extraGB(for: 11.2, now: 0) == 0)
        m.unloaded([11.2, 0.4], now: 100)
        #expect(m.extraGB(for: 11.2, now: 401) == 2 && m.extraGB(for: 15, now: 401) == 2)
        #expect(m.extraGB(for: 4.8, now: 401) == 0, "小さいモデルは今までどおり")
        #expect(m.extraGB(for: 11.2, now: 100 + PressureMargin.seconds) == 0, "30 分たてば戻る")
        // 続けて小さいものを降ろしても、大きいほうの決まりは変わらず、時間だけ延びる
        m.unloaded([4.8], now: 1000)
        #expect(m.extraGB(for: 4.8, now: 1001) == 2 && m.extraGB(for: 0.4, now: 1001) == 0)
        m.unloaded([], now: 2700)
        #expect(m.extraGB(for: 11.2, now: 2801) == 0, "何も降ろしていなければ延びない")
    }
    @Test func keepAliveIsAnSSEComment() {
        let line = String(decoding: LoadQueue.keepAlive(.modelRecentlyUsed, position: 2, waited: 42.7), as: UTF8.self)
        #expect(line == ": lisorizon queue reason=model_recently_used position=2 waited=42\n\n")
        #expect(line.hasPrefix(":") && line.hasSuffix("\n\n"))
    }
}
