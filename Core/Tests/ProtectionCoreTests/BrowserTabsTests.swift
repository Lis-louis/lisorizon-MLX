import Foundation
import Testing
@testable import ProtectionCore

@Suite struct BrowserTabsTests {
    typealias T = BrowserTabs.Tab
    let chrome = "com.google.Chrome"
    func tab(_ id: String, _ url: String = "https://example.com/a", active: Bool = false, loading: Bool = false, incognito: Bool = false) -> T {
        T(browser: chrome, window: "1", tab: id, url: url, title: "t\(id)", active: active, loading: loading, incognito: incognito)
    }
    func settings() -> MemoryReclaim.Settings { var s = MemoryReclaim.Settings(); s.tabIdleMinutes = 60; return s }

    @Test func oldestFirstAndOnlyAfterTheLimit() {
        var k = BrowserTabs.Tracker()
        k.observe([tab("1", active: true), tab("2"), tab("3")], now: 0)
        k.observe([tab("1"), tab("2", active: true), tab("3")], now: 1000)   // 2 を見た
        k.observe([tab("1", active: false), tab("2"), tab("3"), tab("4", active: true)], now: 2000)
        let tabs = [tab("2"), tab("1"), tab("3"), tab("4", active: true)]
        #expect(BrowserTabs.stale(tabs, tracker: k, settings: settings(), now: 3599).isEmpty)
        #expect(BrowserTabs.stale(tabs, tracker: k, settings: settings(), now: 3700).map(\.tab).sorted() == ["1", "3"])
        #expect(BrowserTabs.stale(tabs, tracker: k, settings: settings(), now: 9000).last?.tab == "2", "新しく見たものほど後")
        #expect(BrowserTabs.stale(tabs, tracker: k, settings: settings(), now: 9000, skip: [tab("3").id]).map(\.tab) == ["1", "2"])
    }
    @Test func neverClosesWhatMayBeInUse() {
        let tabs = [tab("1", active: true), tab("2", incognito: true), tab("3", loading: true), tab("4", "chrome://settings/"), tab("5", "file:///Users/a/x.html"),
                    tab("6", "https://meet.google.com/abc"), tab("7", "https://www.youtube.com/watch?v=1"), tab("8", "http://localhost:3000/"), tab("9", "https://notyoutube.com/")]
        var k = BrowserTabs.Tracker(); k.observe(tabs, now: 0)
        #expect(BrowserTabs.stale(tabs, tracker: k, settings: settings(), now: 99_999).map(\.tab) == ["9"])
        // 見たことのないタブは、どれだけ前からあるか分からないので閉じない
        #expect(BrowserTabs.stale([tab("50")], tracker: k, settings: settings(), now: 99_999).isEmpty)
    }
    @Test func forgetsClosedTabs() {
        var k = BrowserTabs.Tracker()
        k.observe([tab("1")], now: 0); k.observe([], now: 10); k.observe([tab("1")], now: 20)
        #expect(k.idleSeconds(tab("1"), now: 25) == 5)
    }
    @Test func batches() {
        #expect(BrowserTabs.batch(needGB: 1, browserGB: 10, tabs: 100) == 10)
        #expect(BrowserTabs.batch(needGB: 9, browserGB: 10, tabs: 100) == 20, "1 度に閉じすぎない")
        #expect(BrowserTabs.batch(needGB: 0.01, browserGB: 10, tabs: 10) == 3)
        #expect(BrowserTabs.batch(needGB: 0, browserGB: 10, tabs: 10) == 0)
    }
    @Test func parsesRows() {
        let u = "\u{1F}", r = "\u{1E}"
        let text = ["9", "normal", "11", "11", "false", "https://a.jp/", "題名"].joined(separator: u) + r
            + ["9", "normal", "11", "12", "true", "https://b.jp/", ""].joined(separator: u) + r
            + ["8", "incognito", "21", "21", "false", "https://c.jp/", "x"].joined(separator: u) + r
            + ["8", "normal", "21", "2\" then quit", "false", "https://c.jp/", "x"].joined(separator: u) + r + "\n"
        let t = BrowserTabs.parse(text, browser: chrome)
        #expect(t.map(\.tab) == ["11", "12", "21"], "数字でない番号は受け付けない")
        #expect(t[0].active && t[0].title == "題名" && !t[1].active && t[1].loading && t[2].incognito)
    }
    @Test func oldSettingsKeepTabsOff() throws {
        let s = try JSONDecoder().decode(MemoryReclaim.Settings.self, from: Data(#"{"quitIdleApps":true}"#.utf8))
        #expect(!s.closeOldTabs && s.tabIdleMinutes == 120 && s.keepSites.contains("youtube.com"))
    }
}
