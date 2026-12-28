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
                  #"{"messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"file:///etc/passwd"}}]}]}"#,
                  #"{"messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"https://example.com/a.png"}}]}]}"#,
                  #"{"messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"data:text/plain;base64,aGk="}}]}]}"#,
                  #"{"messages":[{"role":"system","content":[{"type":"image_url","image_url":{"url":"data:image/png;base64,aGk="}}]}]}"#,
                  #"{"messages":[{"role":"user","content":null}]}"#,
                  #"{"messages":[{"role":"user","content":"a"}],"tool_choice":"required","tools":[{"type":"function","function":{"name":"f"}}]}"#,
                  #"{"messages":[{"role":"user","content":"a"}],"reasoning_effort":"max"}"#,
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

@Suite struct ToolAndImageTests {
    func request(_ s: String) throws -> ChatRequest { try ChatRequest(json: Data(s.utf8)) }
    @Test func readsTools() throws {
        let r = try request(#"{"messages":[{"role":"user","content":"天気は？"},{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"weather","arguments":"{\"city\":\"Tokyo\"}"}}]},{"role":"tool","tool_call_id":"c1","content":"晴れ"}],"tools":[{"type":"function","function":{"name":"weather","parameters":{"type":"object"}}}],"tool_choice":"auto"}"#)
        #expect(r.tools.count == 1 && r.tools[0]["function"]?["name"]?.string == "weather")
        #expect(r.messages[1].toolCalls == [FunctionCall(id: "c1", name: "weather", arguments: #"{"city":"Tokyo"}"#)])
        #expect(r.messages[1].content == "")
        #expect(r.messages[2].role == "tool" && r.messages[2].toolCallID == "c1" && r.messages[2].content == "晴れ")
    }
    @Test func toolChoiceNoneDropsTools() throws {
        let r = try request(#"{"messages":[{"role":"user","content":"a"}],"tools":[{"type":"function","function":{"name":"f"}}],"tool_choice":"none"}"#)
        #expect(r.tools.isEmpty)
    }
    @Test func objectArgumentsBecomeText() throws {
        let r = try request(#"{"messages":[{"role":"assistant","tool_calls":[{"function":{"name":"f","arguments":{"a":1}}}]}]}"#)
        #expect(r.messages[0].toolCalls[0].arguments == #"{"a":1}"#)
    }
    @Test func readsTemplateContext() throws {
        let r = try request(#"{"messages":[{"role":"user","content":"a"}],"chat_template_kwargs":{"enable_thinking":false},"reasoning_effort":"low"}"#)
        #expect(r.templateContext["enable_thinking"] == .bool(false) && r.templateContext["reasoning_effort"] == .string("low"))
    }
    @Test func readsImages() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let r = try request(#"{"messages":[{"role":"user","content":[{"type":"text","text":"これは？"},{"type":"image_url","image_url":{"url":"data:image/png;base64,\#(png)"}}]}]}"#)
        #expect(r.hasImages && r.messages[0].images == [Data([0x89, 0x50, 0x4E, 0x47])] && r.messages[0].content == "これは？")
    }
    @Test func answersWithToolCalls() throws {
        let call = FunctionCall(id: "c1", name: "f", arguments: "{}")
        let body = OpenAIJSON.completion(id: "i", model: "m", created: 1, text: "", finish: "tool_calls", usage: Usage(prompt: 1, completion: 1), toolCalls: [call])
        let json = JSON(try JSONSerialization.jsonObject(with: body))
        guard case .array(let choices)? = json["choices"], let message = choices.first?["message"], case .array(let calls)? = message["tool_calls"] else { Issue.record(); return }
        #expect(calls.first?["function"]?["name"]?.string == "f" && calls.first?["type"]?.string == "function")
        let chunk = String(decoding: OpenAIJSON.chunk(id: "i", model: "m", created: 1, delta: OpenAIJSON.toolCallsDelta([call])), as: UTF8.self)
        #expect(chunk.contains("\"index\":0") && chunk.contains("\"tool_calls\""))
    }
}

@Suite struct SchedulingTests {
    @Test func higherPriorityGoesFirst() async throws {
        let gate = PriorityGate()
        try await gate.enter()
        let order = Order()
        let low = Task { try await gate.enter(.low); await order.add("low"); await gate.leave() }
        while await gate.waitingCount < 1 { await Task.yield() }
        let normal = Task { try await gate.enter(.normal); await order.add("normal"); await gate.leave() }
        while await gate.waitingCount < 2 { await Task.yield() }
        let high = Task { try await gate.enter(.high); await order.add("high"); await gate.leave() }
        while await gate.waitingCount < 3 { await Task.yield() }
        await gate.leave()
        _ = try await (low.value, normal.value, high.value)
        #expect(await order.items == ["high", "normal", "low"])
        #expect(await gate.isBusy == false)
    }
    @Test func samePriorityIsFirstComeFirstServed() async throws {
        let gate = PriorityGate()
        try await gate.enter()
        let order = Order()
        var tasks: [Task<Void, Error>] = []
        for i in 0..<4 {
            tasks.append(Task { try await gate.enter(); await order.add("\(i)"); await gate.leave() })
            while await gate.waitingCount < i + 1 { await Task.yield() }
        }
        await gate.leave()
        for t in tasks { try await t.value }
        #expect(await order.items == ["0", "1", "2", "3"])
    }
    @Test func cancelledWaiterLeavesTheLine() async throws {
        let gate = PriorityGate()
        try await gate.enter()
        let t = Task { try await gate.enter() }
        while await gate.waitingCount < 1 { await Task.yield() }
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(await gate.waitingCount == 0)
        await gate.leave()
        #expect(await gate.isBusy == false)
    }
    @Test func planner() {
        let a = PoolEntry(name: "a", gb: 6, busy: false, lastUsed: 1), b = PoolEntry(name: "b", gb: 6, busy: false, lastUsed: 2)
        #expect(PoolPlanner.plan(want: "a", wantGB: 6, loaded: [a], budgetGB: 16) == .ready)
        #expect(PoolPlanner.plan(want: "c", wantGB: 20, loaded: [], budgetGB: 16) == .tooLarge)
        #expect(PoolPlanner.plan(want: "c", wantGB: 6, loaded: [], budgetGB: 16) == .load(evict: []))
        // 古いほうから降ろす
        #expect(PoolPlanner.plan(want: "c", wantGB: 6, loaded: [b, a], budgetGB: 16) == .load(evict: ["a"]))
        // 使い中は降ろさない
        var busyA = a; busyA.busy = true
        #expect(PoolPlanner.plan(want: "c", wantGB: 6, loaded: [b, busyA], budgetGB: 16) == .load(evict: ["b"]))
        var busyB = b; busyB.busy = true
        #expect(PoolPlanner.plan(want: "c", wantGB: 6, loaded: [busyB, busyA], budgetGB: 16) == .wait)
        #expect(PoolPlanner.plan(want: "c", wantGB: 12, loaded: [b, a], budgetGB: 16) == .load(evict: ["a", "b"]))
    }
    @Test func largeModelRunsAlone() {
        // 24 GB の Mac：40% は 9.6 GB。gpt-oss（11 GB → 12.65）は大きい、Gemma 12B（6.3 GB → 7.2）は小さい
        let small = PoolEntry(name: "gemma", gb: 6.3, busy: false, lastUsed: 1)
        let large = PoolEntry(name: "gpt", gb: 11, busy: false, lastUsed: 2)
        // 大きいモデルを読むなら、空きがあっても、ほかをすべて降ろす
        #expect(PoolPlanner.plan(want: "gpt", wantGB: 11, loaded: [small], budgetGB: 30, largeGB: 9.6) == .load(evict: ["gemma"]))
        // 大きいモデルが入っていたら、小さいモデルを読む前に降ろす
        #expect(PoolPlanner.plan(want: "gemma", wantGB: 6.3, loaded: [large], budgetGB: 30, largeGB: 9.6) == .load(evict: ["gpt"]))
        // 小さいもの同士は並べてよい
        #expect(PoolPlanner.plan(want: "e4b", wantGB: 4.8, loaded: [small], budgetGB: 30, largeGB: 9.6) == .load(evict: []))
        // 降ろすべきモデルが使い中なら待つ
        var busy = small; busy.busy = true
        #expect(PoolPlanner.plan(want: "gpt", wantGB: 11, loaded: [busy], budgetGB: 30, largeGB: 9.6) == .wait)
    }
    @Test func embeddingModelsStayBesideLargeModels() {
        // 24 GB の Mac：大きいモデル（gpt-oss）の隣に、埋め込みのモデル（0.4 GB）を置ける
        let large = PoolEntry(name: "gpt", gb: 11, busy: false, lastUsed: 1)
        let embed = PoolEntry(name: "embed", gb: 0.4, busy: false, lastUsed: 2, companion: true)
        #expect(PoolPlanner.plan(want: "embed", wantGB: 0.4, loaded: [large], budgetGB: 18, largeGB: 9.6, companion: true) == .load(evict: []))
        // 大きいモデルを読むときも、埋め込みのモデルは降ろさない
        let small = PoolEntry(name: "gemma", gb: 6.3, busy: false, lastUsed: 3)
        #expect(PoolPlanner.plan(want: "gpt", wantGB: 11, loaded: [small, embed], budgetGB: 18, largeGB: 9.6) == .load(evict: ["gemma"]))
        // 小さいモデルを読むときも、大きいモデルだけ降ろし、埋め込みのモデルは残す
        #expect(PoolPlanner.plan(want: "gemma", wantGB: 6.3, loaded: [large, embed], budgetGB: 18, largeGB: 9.6) == .load(evict: ["gpt"]))
        // メモリが足りなければ、埋め込みのモデルもほかと同じく古い順に降ろす
        #expect(PoolPlanner.plan(want: "gpt", wantGB: 11, loaded: [embed], budgetGB: 12.8, largeGB: 9.6) == .load(evict: ["embed"]))
    }
    @Test func embeddingRequests() throws {
        let one = try EmbeddingRequest(json: Data(#"{"model":"e","input":"こんにちは"}"#.utf8))
        #expect(one.input == ["こんにちは"] && one.model == "e" && !one.base64 && one.dimensions == nil)
        let many = try EmbeddingRequest(json: Data(#"{"input":["a","b"],"dimensions":2,"encoding_format":"base64"}"#.utf8))
        #expect(many.input == ["a", "b"] && many.model == nil && many.base64 && many.dimensions == 2)
        #expect(throws: APIError.self) { try EmbeddingRequest(json: Data(#"{"input":[]}"#.utf8)) }
        #expect(throws: APIError.self) { try EmbeddingRequest(json: Data(#"{"input":[1,2]}"#.utf8)) }
        #expect(throws: APIError.self) { try EmbeddingRequest(json: Data(#"{"model":"e"}"#.utf8)) }
        #expect(throws: APIError.self) { try EmbeddingRequest(json: Data(#"{"input":"a","encoding_format":"int8"}"#.utf8)) }
        let tooMany = "[" + Array(repeating: #""a""#, count: EmbeddingRequest.maxInputs + 1).joined(separator: ",") + "]"
        #expect(throws: APIError.self) { try EmbeddingRequest(json: Data(#"{"input":\#(tooMany)}"#.utf8)) }
        // 前から切って、長さを 1 にそろえ直す
        let short = EmbeddingRequest.shorten([3, 4, 12], to: 2)
        #expect(short == [0.6, 0.8])
        #expect(EmbeddingRequest.shorten([1, 0], to: 5) == [1, 0])
        // 返事の形（OpenAI と同じ）
        let body = try #require(try JSONSerialization.jsonObject(with: OpenAIJSON.embeddings(model: "e", vectors: [[1, 0]], tokens: 3, base64: false)) as? [String: Any])
        #expect(body["object"] as? String == "list")
        let item = try #require((body["data"] as? [[String: Any]])?.first)
        #expect(item["embedding"] as? [Double] == [1, 0] && item["index"] as? Int == 0)
        #expect((body["usage"] as? [String: Any])?["prompt_tokens"] as? Int == 3)
        let b64 = try #require(try JSONSerialization.jsonObject(with: OpenAIJSON.embeddings(model: "e", vectors: [[1, 0]], tokens: 3, base64: true)) as? [String: Any])
        let text = try #require((b64["data"] as? [[String: Any]])?.first?["embedding"] as? String)
        #expect(Data(base64Encoded: text)?.count == 8)
    }
    @Test func makesRoomForImagesByUnloadingIdleModels() {
        let loaded = [PoolEntry(name: "new", gb: 5, busy: false, lastUsed: 9, idleSeconds: 10), PoolEntry(name: "old", gb: 3, busy: false, lastUsed: 1, idleSeconds: 900),
                      PoolEntry(name: "busy", gb: 9, busy: true, lastUsed: 0, idleSeconds: 900)]
        #expect(PoolPlanner.makeRoom(shortGB: 2, loaded: loaded) == ["old"])
        #expect(PoolPlanner.makeRoom(shortGB: 4, loaded: loaded) == ["old", "new"])
        #expect(PoolPlanner.makeRoom(shortGB: 10, loaded: loaded) == [])
        #expect(PoolPlanner.makeRoom(shortGB: 4, loaded: loaded, keepRecentSeconds: 120) == [])
        #expect(PoolPlanner.makeRoom(shortGB: 2, loaded: []) == [])
    }

    @Test func recentlyUsedModelsAreNotSwappedOut() {
        let recent = PoolEntry(name: "a", gb: 11, busy: false, lastUsed: 1, idleSeconds: 30)
        #expect(PoolPlanner.plan(want: "b", wantGB: 11, loaded: [recent], budgetGB: 18, keepRecentSeconds: 120) == .tooSoon(90))
        var old = recent; old.idleSeconds = 200
        #expect(PoolPlanner.plan(want: "b", wantGB: 11, loaded: [old], budgetGB: 18, keepRecentSeconds: 120) == .load(evict: ["a"]))
        // 降ろさずに済むなら、最近使ったものがあっても読む
        #expect(PoolPlanner.plan(want: "b", wantGB: 4, loaded: [recent], budgetGB: 18, keepRecentSeconds: 120) == .load(evict: []))
    }
    @Test func eachAppTakesTurns() async throws {
        let gate = PriorityGate()
        try await gate.enter(owner: "busy-app")
        let order = Order()
        var tasks: [Task<Void, Error>] = []
        // 頼み続けるアプリの 3 件のあとに、別のアプリの 1 件が来る
        for (i, owner) in ["busy-app", "busy-app", "busy-app", "other"].enumerated() {
            tasks.append(Task { try await gate.enter(owner: owner); await order.add(owner); await gate.leave() })
            while await gate.waitingCount < i + 1 { await Task.yield() }
        }
        await gate.leave()
        for t in tasks { try await t.value }
        #expect(await order.items == ["other", "busy-app", "busy-app", "busy-app"])
    }
    @Test func admissionLimitsEachAppAndTheTotal() throws {
        let a = Admission(perCaller: 2, total: 3)
        try a.enter("x"); try a.enter("x")
        #expect(throws: APIError.self) { try a.enter("x") }
        try a.enter("y")
        do { try a.enter("z"); Issue.record("should be full") } catch let e as APIError {
            #expect(e.status == 429 && e.code == APIError.tooManyRequests && e.retryAfter == 5)
        }
        a.leave("x")
        try a.enter("z")
        #expect(a.running == 3)
        a.leave("nobody")
        #expect(a.running == 3)
    }
}

@Suite struct AccessTests {
    @Test func oldKeysKeepWorkingAndKeyRulesApply() throws {
        // 前の版の keys.json（決まりの欄がない）も読め、設定に従う
        let old = #"[{"id":"6F1C9B4E-0000-4000-8000-000000000001","name":"suzu","hash":"x","hint":"abcd","priority":"normal","canManage":false,"created":0}]"#
        let keys = try JSONDecoder().decode([APIKey].self, from: Data(old.utf8))
        #expect(keys[0].autoLoad == nil && keys[0].models == nil && keys[0].maxTokens == nil)
        var (key, secret) = APIKey.make(name: "app")
        key.models = ["gemma"]; key.maxTokens = 512
        let c = try Access.caller(authorization: "Bearer \(secret)", keys: [key], required: false)
        #expect(c.may(use: "gemma") && !c.may(use: "gpt") && c.maxTokens == 512 && c.owner == "key:app")
        #expect(Caller(name: nil, priority: .normal, canManage: false).may(use: "gpt"))
    }
    @Test func keys() throws {
        let (key, secret) = APIKey.make(name: "app", priority: .high, canManage: true)
        #expect(secret.hasPrefix("lsk-") && secret.count > 40 && key.hint == String(secret.suffix(4)) && !key.hash.contains(secret))
        let c = try Access.caller(authorization: "Bearer \(secret)", keys: [key], required: true)
        // 新しい鍵は、すでに読み込んだモデルだけ使える
        #expect(c == Caller(name: "app", priority: .high, canManage: true, autoLoad: false))
        #expect(throws: APIError.self) { try Access.caller(authorization: nil, keys: [key], required: true) }
        #expect(throws: APIError.self) { try Access.caller(authorization: "Bearer lsk-wrong", keys: [key], required: true) }
        #expect(throws: APIError.self) { try Access.caller(authorization: "Bearer lsk-wrong", keys: [key], required: false) }
        // 鍵が要らない設定なら、鍵なしでも今までどおり使える
        #expect(try Access.caller(authorization: nil, keys: [key], required: false) == Caller(name: nil, priority: .normal, canManage: true))
        // 鍵が要る設定では、鍵なしで管理はできない
        let (plain, s2) = APIKey.make(name: "b")
        #expect(try Access.caller(authorization: "bearer \(s2)", keys: [key, plain], required: true).canManage == false)
        #expect(APIKey.make(name: "x").secret != APIKey.make(name: "x").secret)
    }
    @Test func shortNumbers() {
        #expect(JSON.object(["a": .double(8.8), "b": .double(.nan)]).text == #"{"a":8.8,"b":null}"#)
    }
    @Test func manageBody() throws {
        #expect(try ManageRequest(json: Data()).model == nil)
        #expect(try ManageRequest(json: Data(#"{"model":"m"}"#.utf8)).model == "m")
        #expect(throws: APIError.self) { try ManageRequest(json: Data(#"{"model":3}"#.utf8)) }
    }
}

actor Order { var items: [String] = []; func add(_ s: String) { items.append(s) } }
