import Foundation
import Observation
import Testing
@testable import AgentCore

@Suite struct LanguageTests {
    @Test func choosesTheLanguage() {
        let l = AppLanguage()
        l.choice = .ja; #expect(l.isJapanese)
        l.choice = .en; #expect(!l.isJapanese)
        #expect(AppLanguage.macIsJapanese(["ja-JP", "en"]) && !AppLanguage.macIsJapanese(["en-JP", "ja"]) && !AppLanguage.macIsJapanese([]))
    }

    @Test func changingItRedrawsWhatReadIt() async {
        let l = AppLanguage()
        await confirmation { changed in
            withObservationTracking { _ = l.isJapanese } onChange: { changed() }
            l.choice = .en
        }
    }

    @Test func settingIsKeptAndOldFilesStillOpen() throws {
        let old = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"general":{"keepRunning":true}}"#.utf8))
        #expect(old.general.language == .auto && old.general.keepRunning)
        let odd = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"general":{"language":"fr","keepRunning":true}}"#.utf8))
        #expect(odd.general.language == .auto && odd.general.keepRunning)
        var c = AppConfig(); c.general.language = .en
        c.reset("general"); #expect(c.general.language == .en)
        #expect(try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(c)).general.language == .en)
    }
}
