import Foundation
import Testing
@testable import ServerCore

@Suite struct HTTPTests {
    func parse(_ s: String, maxBody: Int = 100) -> HTTPParse { HTTPParser.parse(Data(s.utf8), maxBody: maxBody) }
    func isBad(_ p: HTTPParse) -> Bool { if case .bad = p { true } else { false } }

    @Test func badLengthsAreRejectedNotCrashed() {
        for n in ["-5", "+5", "abc", "", "5 5", "99999999999999999999"] {
            #expect(isBad(parse("POST / HTTP/1.1\r\nContent-Length: \(n)\r\n\r\nhello")), "\(n)")
        }
        #expect(parse("POST / HTTP/1.1\r\nContent-Length: 101\r\n\r\n") == .bad(413, "body too large"))
    }
    @Test func waitsForWholeBody() {
        #expect(parse("POST / HTTP/1.1\r\nContent-Length: 5\r\n\r\nhel") == .needMore)
        guard case .done(let r) = parse("POST /a?b HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhelloEXTRA") else { Issue.record(); return }
        #expect(r.path == "/a" && r.body == Data("hello".utf8))
    }
    @Test func ambiguousRequestsAreRejected() {
        #expect(isBad(parse("POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nhi")))
        #expect(isBad(parse("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")))
        #expect(isBad(parse("garbage\r\n\r\n")))
        #expect(isBad(parse("GET ? HTTP/1.1 x\r\n\r\n")))
    }
    @Test func oddPathsDoNotCrash() { _ = parse("GET ? HTTP/1.1\r\n\r\n"); _ = parse("GET ?? HTTP/1.1\r\n\r\n") }
    @Test func websitesAreRejected() {
        func r(_ h: [String: String], _ m: String = "POST") -> String? { RequestGuard.rejection(HTTPRequest(method: m, path: "/", headers: h), port: 8081) }
        let ok = ["host": "127.0.0.1:8081", "content-type": "application/json; charset=utf-8"]
        #expect(r(ok) == nil)
        #expect(r(ok.merging(["origin": "https://evil.example"]) { $1 }) != nil)
        #expect(r(ok.merging(["host": "evil.example:8081"]) { $1 }) != nil)
        #expect(r(ok.merging(["content-type": "text/plain"]) { $1 }) != nil)
        #expect(r(ok.merging(["sec-fetch-site": "cross-site"]) { $1 }) != nil)
        #expect(r([:], "GET") != nil)
    }
}

@Suite struct OpenAITests {
    func request(_ s: String) throws -> ChatRequest { try ChatRequest(json: Data(s.utf8)) }
    @Test func readsRequest() throws {
        let r = try request(#"{"model":"m","messages":[{"role":"developer","content":"a"},{"role":"user","content":[{"type":"text","text":"b"}]}],"stream":true,"stop":"END","max_tokens":5}"#)
        #expect(r.messages == [ChatTurn(role: "system", content: "a"), ChatTurn(role: "user", content: "b")])
        #expect(r.stream && r.stop == ["END"] && r.maxTokens == 5)
    }
    @Test func refusesWhatItCannotDo() {
        for s in ["[]", "{}", #"{"messages":[]}"#,
                  #"{"messages":[{"role":"user","content":"a"}],"tools":[{}]}"#,
                  #"{"messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"/etc/passwd"}}]}]}"#,
                  #"{"messages":[{"role":"user","content":"a"}],"max_tokens":-1}"#,
                  #"{"messages":[{"role":"user","content":"a"}],"temperature":true}"#] {
            #expect(throws: APIError.self) { try request(s) }
        }
    }
    @Test func findsSplitStopWords() {
        var f = StopFilter(["STOP"])
        #expect(f.push("abcST") == "abc")
        #expect(f.push("OPxyz") == "" && f.stopped)
        var g = StopFilter(["STOP"])
        #expect(g.push("abST") + g.push("AR") + g.finish() == "abSTAR")
        var h = StopFilter([])
        #expect(h.push("abc") == "abc")
    }
    @Test func streamShape() {
        let s = String(decoding: OpenAIJSON.chunk(id: "i", model: "m", created: 1, delta: ["content": "あ"]), as: UTF8.self)
        #expect(s.hasPrefix("data: {") && s.hasSuffix("\n\n") && s.contains("\"finish_reason\":null"))
    }
}
