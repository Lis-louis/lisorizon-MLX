import Foundation
import Testing
@testable import AgentCore
import ServerCore

/// API から Web を使う頼み。ネットにはつながない
@Suite struct WebAPITests {
    @Test func readsTheBody() throws {
        #expect(try WebRequest(search: Data(#"{"query":" 天気 "}"#.utf8)) == .search("天気"))
        #expect(try WebRequest(fetch: Data(#"{"url":"https://example.com"}"#.utf8)) == .fetch("https://example.com"))
        for bad in ["", "[]", "{}", #"{"query":""}"#, #"{"query":1}"#, #"{"query":"\#(String(repeating: "あ", count: 501))"}"#] {
            #expect(throws: APIError.self) { try WebRequest(search: Data(bad.utf8)) }
        }
    }
    @Test func refusesWhenTurnedOff() async {
        var cfg = AppConfig.Web(); cfg.enabled = false
        await #expect { try await Web.answer(.search("x"), cfg) } throws: { ($0 as? APIError)?.status == 403 && ($0 as? APIError)?.code == "web_disabled" }
    }
    @Test func refusesPrivateAddresses() async {
        var cfg = AppConfig.Web(); cfg.enabled = true
        for url in ["http://127.0.0.1:8081/v1/models", "http://192.168.1.1/", "file:///etc/hosts", "http://printer/"] {
            await #expect { try await Web.answer(.fetch(url), cfg) } throws: { ($0 as? APIError)?.status == 400 }
        }
    }
    @Test func readsJapaneseEncodings() {
        let sjis = Data([0x93, 0x9D, 0x8C, 0x76, 0x87, 0x40])   // 統計①（①は Windows の拡張）
        #expect(Web.decode(sjis, "text/html; charset=Shift_JIS") == "統計①")
        #expect(Web.decode(Data("<meta charset=\"euc-jp\">".utf8) + Data([0xC5, 0xFD, 0xB7, 0xD7]), "text/html").hasSuffix("統計"))
        #expect(Web.decode(Data("統計".utf8), "text/html; charset=Shift_JIS") == "統計")
    }
}
