import Foundation
import Testing
@testable import ProtectionCore

@Suite struct MemoryReclaimTests {
    typealias P = MemoryReclaim.Process
    let me: Int32 = 500
    func voice() -> MemoryReclaim.Rule { .init(name: "鈴の声", pidFile: "/run/suzu_voice.pid") }
    func list() -> [P] {
        [P(pid: 1, parent: 0, name: "launchd", path: "/sbin/launchd", ownedByUser: false, footprintGB: 0.1),
         P(pid: 90, name: "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", ownedByUser: false, footprintGB: 1),
         P(pid: 100, name: "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", appID: "com.apple.finder", footprintGB: 0.3, isApp: true, idleSeconds: 9999),
         P(pid: me, name: "lisorizon-MLX", path: "/Applications/lisorizon-MLX.app/Contents/MacOS/lisorizon-MLX", appID: "jp.lis.lisorizon", footprintGB: 14, isApp: true),
         P(pid: 501, parent: me, name: "node", path: "/opt/homebrew/bin/node", footprintGB: 0.2),
         P(pid: 600, name: "python3.12", path: "/Volumes/dev/python/bin/python3.12", arguments: ["python3.12", "server.py", "--port", "8082"], footprintGB: 1.9),
         P(pid: 700, name: "Google Chrome", path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", appID: "com.google.Chrome",
           displayName: "Google Chrome", footprintGB: 0.5, isApp: true, idleSeconds: 3600),
         P(pid: 701, parent: 700, name: "Google Chrome Helper", path: "/Applications/Google Chrome.app/Contents/Frameworks/Helper", footprintGB: 1.5),
         P(pid: 800, name: "Slack", path: "/Applications/Slack.app/Contents/MacOS/Slack", appID: "com.tinyspeck.slackmacgap", footprintGB: 0.8, isApp: true, idleSeconds: 60),
         P(pid: 900, name: "Pages", path: "/Applications/Pages.app/Contents/MacOS/Pages", appID: "com.apple.iWork.Pages", footprintGB: 0.4, isApp: true, idleSeconds: 9999),
         P(pid: 950, name: "iTerm2", path: "/Applications/iTerm.app/Contents/MacOS/iTerm2", appID: "com.googlecode.iterm2", footprintGB: 0.3, isApp: true, idleSeconds: 9999),
         P(pid: 960, name: "Notion", path: "/Applications/Notion.app/Contents/MacOS/Notion", appID: "notion.id", footprintGB: 0.6, isApp: true, isFrontmost: true, idleSeconds: 0)]
    }
    func settings(idle: Bool = true) -> MemoryReclaim.Settings {
        var s = MemoryReclaim.Settings(); s.quitIdleApps = idle; s.registered = [voice()]; return s
    }

    @Test func neverTouchesSystemOthersFrontmostOrSelf() {
        let found = MemoryReclaim.candidates(list(), settings: settings(), selfPID: me, pidFiles: ["/run/suzu_voice.pid": 600]).map(\.pid)
        for pid: Int32 in [1, 90, 100, 900, me, 501, 950, 960] { #expect(!found.contains(pid), "pid \(pid)") }
        #expect(found == [600, 700, 800])
    }
    /// 2026-12-28：AI の返事を待つ間に lis Office が後ろに回っても、閉じない
    @Test func neverClosesLisOffice() {
        let office = P(pid: 970, name: "lis-office", path: "/Applications/lis Office.app/Contents/MacOS/lis-office", appID: "com.lisorizon.lisoffice", footprintGB: 0.9, isApp: true, idleSeconds: 99_999)
        #expect(!MemoryReclaim.candidates([office], settings: settings(), selfPID: me).contains { $0.pid == 970 })
    }
    @Test func registeredFirstThenIdleAppsWithHelpers() {
        let c = MemoryReclaim.candidates(list(), settings: settings(), selfPID: me, pidFiles: ["/run/suzu_voice.pid": 600])
        #expect(c[0].kind == .registered("鈴の声") && abs(c[0].gb - 1.9) < 1e-9)
        #expect(c[1].kind == .idleApp && abs(c[1].gb - 2.0) < 1e-9)   // 手伝いのプログラムの分も数える
        #expect(c[2].kind == .app)                                   // 1 分前に使った Slack は自動では閉じない
    }
    /// 2026-12-14 Louis：開きっぱなしの可能性が高いものから順に閉じる
    @Test func longestUnusedFirstAndWorkingAppsAreLeftAlone() {
        func app(_ pid: Int32, _ gb: Double, hours: Double, working: Bool = false) -> P {
            P(pid: pid, name: "a\(pid)", path: "/Applications/a\(pid)", appID: "x.a\(pid)", footprintGB: gb, isApp: true, idleSeconds: hours * 3600, isWorking: working)
        }
        let list = [app(10, 3, hours: 1), app(11, 0.5, hours: 8), app(12, 0.05, hours: 20), app(13, 2, hours: 9, working: true), app(14, 1, hours: 9),
                    P(pid: 15, parent: 14, name: "helper", path: "/Applications/h", footprintGB: 0.1, isWorking: true)]
        let c = MemoryReclaim.candidates(list, settings: settings(), selfPID: me)
        #expect(c.filter { $0.kind == .idleApp }.map(\.pid) == [11, 10, 12], "長く使っていない順。ほとんど空かない小さいものは最後")
        #expect(Set(c.filter { $0.kind == .app }.map(\.pid)) == [13, 14], "裏で働いているもの（手伝いのプログラムも見る）は自動では閉じない")
    }
    @Test func planStopsWhenEnoughIsFreed() {
        let c = MemoryReclaim.candidates(list(), settings: settings(), selfPID: me, pidFiles: ["/run/suzu_voice.pid": 600])
        #expect(MemoryReclaim.plan(c, needGB: 1, settings: settings()).map(\.pid) == [600])
        #expect(MemoryReclaim.plan(c, needGB: 3, settings: settings()).map(\.pid) == [600, 700])
        #expect(MemoryReclaim.plan(c, needGB: 50, settings: settings()).map(\.pid) == [600, 700], "使ったばかりのアプリは自動で閉じない")
        #expect(MemoryReclaim.plan(c, needGB: 3, settings: settings(idle: false)).map(\.pid) == [600], "設定で入れていなければアプリは閉じない")
        #expect(MemoryReclaim.plan(c, needGB: 3, settings: settings(), onlyRegistered: true).map(\.pid) == [600], "API は登録したものだけ")
        #expect(MemoryReclaim.plan(c, needGB: 3, settings: settings(), skip: [600]).map(\.pid) == [700], "閉じなかったものは飛ばす")
    }
    @Test func rulesMatchByIDNameArgumentsAndPidFile() {
        let py = list()[5]
        #expect(MemoryReclaim.Rule(name: "a", process: "python3.12", arguments: "server.py").matches(py))
        #expect(!MemoryReclaim.Rule(name: "a", process: "python3.12", arguments: "other.py").matches(py))
        #expect(MemoryReclaim.Rule(name: "a", process: "/Volumes/dev/python/bin/python3.12").matches(py))
        #expect(!MemoryReclaim.Rule(name: "a", pidFile: "/run/x.pid").matches(py, pidFiles: ["/run/x.pid": 1]))
        #expect(!MemoryReclaim.Rule(name: "a", arguments: "server.py").matches(py), "引数だけの決まりは何にも合わない")
        #expect(MemoryReclaim.Rule(name: "c", appID: "COM.GOOGLE.CHROME").matches(list()[6]))
    }
    @Test func registeredSystemThingsStayProtected() {
        var s = settings(); s.registered = [.init(name: "Finder", appID: "com.apple.finder"), .init(name: "root", process: "WindowServer")]
        #expect(MemoryReclaim.candidates(list(), settings: s, selfPID: me).filter(\.isRegistered).isEmpty)
    }
    @Test func settingsFillMissingKeysAndClamp() throws {
        let s = try JSONDecoder().decode(MemoryReclaim.Settings.self, from: Data(#"{"idleMinutes": 1}"#.utf8))
        #expect(s.autoReclaim && !s.quitIdleApps && s.protected.contains("com.googlecode.iterm2"))
        #expect(s.normalized.idleMinutes == 5)
    }
}
