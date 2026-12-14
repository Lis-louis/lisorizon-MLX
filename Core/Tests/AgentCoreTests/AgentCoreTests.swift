import Foundation
import Testing
@testable import AgentCore
@testable import ServerCore

func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "lisorizon-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return FileAccess.canonical(u)
}

@Suite struct ConfigTests {
    @Test func missingFieldsBecomeRecommended() throws {
        let c = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"chat":{"temperature":1.2},"api":{"port":9000}}"#.utf8))
        #expect(c.chat.temperature == 1.2 && c.chat.contextMode == .auto && c.chat.autoCompact)
        #expect(c.api.port == 9000 && c.api.autoLoad && !c.web.enabled && c.agent.approval == .ask)
        #expect(try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8)) == AppConfig())
    }
    /// 2026-12-14 Louis：ログイン時の起動と CLI は初めからオン。前の版の設定（項目が無い）でもオンになり、切ったら切ったまま
    @Test func loginAndCLIAreOnByDefault() throws {
        let old = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"general":{"keepRunning":true},"cli":{"launchApp":true}}"#.utf8))
        #expect(old.general.openAtLogin && old.cli.install && old.general.keepRunning)
        var c = try ConfigFile.set(old, "general.openAtLogin", "false")
        c = try ConfigFile.set(c, "cli.install", "false")
        let back = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(c))
        #expect(!back.general.openAtLogin && !back.cli.install)
    }
    @Test func badValuesAreClamped() throws {
        var c = AppConfig()
        c.models.memoryPercent = 99; c.chat.contextTokens = 10; c.chat.temperature = .nan; c.api.port = 80
        let n = c.normalized
        #expect(n.models.memoryPercent == 85 && n.chat.contextTokens == ContextPlanner.floor && n.chat.temperature == 0.7 && n.api.port == 8081)
    }
    @Test func getAndSetByName() throws {
        var c = AppConfig()
        c = try ConfigFile.set(c, "chat.temperature", "0.3")
        c = try ConfigFile.set(c, "agent.approval", "full-auto")
        c = try ConfigFile.set(c, "chat.instructions", "日本語で短く")
        c = try ConfigFile.set(c, "profiles.fast.temperature", "0.1")
        c = try ConfigFile.set(c, "agent.enabled.run_command", "false")
        #expect(try ConfigFile.get(c, "models.folder") == .null)
        c = try ConfigFile.set(c, "models.folder", "/Volumes/x/models")
        #expect(c.models.folder == "/Volumes/x/models")
        #expect(c.chat.temperature == 0.3 && c.agent.approval == .fullAuto && c.chat.instructions == "日本語で短く")
        #expect(c.profiles["fast"]?.temperature == 0.1 && c.agent.enabled["run_command"] == false)
        #expect(try ConfigFile.get(c, "chat.temperature") == .double(0.3))
        #expect(throws: ConfigError.self) { try ConfigFile.set(c, "chat.nope", "1") }
        #expect(throws: ConfigError.self) { try ConfigFile.set(c, "agent.approval", "whatever") }
    }
    @Test func saveAndLoad() throws {
        let f = tempDir().appending(path: "config.json")
        var c = AppConfig(); c.web.enabled = true; c.agent.folders = ["/tmp"]
        try ConfigFile.save(c, to: f)
        #expect(ConfigFile.load(f) == c)
        let perms = try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
    }
    @Test func resetKeepsPersonalData() {
        var c = AppConfig()
        c.chat.temperature = 1.5; c.chat.model = "m"; c.agent.folders = ["/x"]; c.agent.approval = .fullAuto
        c.reset("chat"); c.reset("agent")
        #expect(c.chat.temperature == 0.7 && c.chat.model == "m" && c.agent.folders == ["/x"] && c.agent.approval == .ask)
    }
}

@Suite struct ContextTests {
    @Test func readsShape() {
        let d = Data(#"{"num_hidden_layers":32,"num_attention_heads":32,"num_key_value_heads":8,"hidden_size":4096,"max_position_embeddings":131072}"#.utf8)
        #expect(ModelShape(configJSON: d) == ModelShape(layers: 32, kvHeads: 8, headDim: 128, maxPositions: 131072))
        let v = Data(#"{"vision_config":{},"text_config":{"num_hidden_layers":4,"num_attention_heads":4,"head_dim":64}}"#.utf8)
        #expect(ModelShape(configJSON: v) == ModelShape(layers: 4, kvHeads: 4, headDim: 64))
        #expect(ModelShape(configJSON: Data("{}".utf8)) == nil)
    }
    @Test func moreMemoryGivesLongerConversations() {
        let s = ModelShape(layers: 32, kvHeads: 8, headDim: 128, maxPositions: 131072)   // 128 KB / 字句
        let small = ContextPlanner.memoryLimit(shape: s, usedGB: 5, budgetGB: 8)
        let large = ContextPlanner.memoryLimit(shape: s, usedGB: 5, budgetGB: 40)
        #expect(small < large && small >= ContextPlanner.floor && large <= 131072)
        #expect(ContextPlanner.memoryLimit(shape: s, usedGB: 20, budgetGB: 10) == ContextPlanner.floor)
        #expect(ContextPlanner.memoryLimit(shape: nil, usedGB: 1, budgetGB: 100) == ContextPlanner.unknown)
        #expect(ContextPlanner.memoryLimit(shape: ModelShape(layers: 1, kvHeads: 1, headDim: 8, maxPositions: 8192), usedGB: 0, budgetGB: 100) == 8192)
    }
    @Test func workGetsMoreThanChat() {
        #expect(ContextPlanner.limit(mode: .auto, manual: 0, growForWork: true, memoryLimit: 100_000, task: .chat) == ContextPlanner.chatCeiling)
        #expect(ContextPlanner.limit(mode: .auto, manual: 0, growForWork: true, memoryLimit: 100_000, task: .work) == 100_000)
        #expect(ContextPlanner.limit(mode: .manual, manual: 50_000, growForWork: false, memoryLimit: 20_000, task: .chat) == 20_000)
        #expect(ContextPlanner.limit(mode: .manual, manual: 8_000, growForWork: true, memoryLimit: 60_000, task: .work) == 60_000)
        #expect(ContextPlanner.limit(mode: .manual, manual: 8_000, growForWork: false, memoryLimit: 60_000, task: .work) == 8_000)
    }
}

@Suite struct StoreTests {
    @Test func conversationsRoundTripAndSearch() throws {
        let store = ConversationStore(directory: tempDir())
        var a = Conversation(mode: .chat)
        a.apply(.append(StoredMessage(role: "user", text: "夕ごはんの献立を考えて\n2行目")))
        a.apply(.append(StoredMessage(role: "assistant", text: "")))
        a.apply(.delta(text: "カレーは", thinking: ""))
        a.apply(.delta(text: "どうですか", thinking: "考え"))
        #expect(a.title == "夕ごはんの献立を考えて" && a.messages[1].text == "カレーはどうですか" && a.messages[1].thinking == "考え")
        try store.save(a)
        var b = Conversation(title: "Work", mode: .work); b.updated = Date().addingTimeInterval(10)
        try store.save(b)
        #expect(store.load(a.id) == a)
        #expect(store.list().map(\.id) == [b.id, a.id])
        #expect(store.list(query: "カレー").map(\.id) == [a.id])
        #expect(store.find(String(a.id.uuidString.prefix(8)))?.id == a.id)
        store.delete(a.id)
        #expect(store.list().count == 1)
    }
    @Test func memoryKeepsUniqueItems() throws {
        let m = MemoryStore(file: tempDir().appending(path: "memory.json"))
        try m.add("猫が好き"); try m.add("猫が好き"); try m.add("  ")
        #expect(m.items.map(\.text) == ["猫が好き"])
        try m.remove(m.items[0].id)
        #expect(m.items.isEmpty)
    }
}

@Suite struct ToolTests {
    func ctx(_ dir: URL, mode: ConversationMode = .work) -> ToolContext {
        ToolContext(mode: mode, workspace: mode == .work ? dir : nil, folders: mode == .chat ? [dir] : [], config: AppConfig(), memory: nil)
    }
    @Test func filesStayInside() throws {
        let dir = tempDir(), c = ctx(dir)
        #expect(try FileAccess.resolve("a/b.txt", c).path == dir.appending(path: "a/b.txt").path)
        #expect(throws: ToolError.self) { try FileAccess.resolve("../x", c) }
        #expect(throws: ToolError.self) { try FileAccess.resolve("/etc/hosts", c) }
        // リンクで外へ出られない
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "out"), withDestinationURL: URL(fileURLWithPath: "/private/etc"))
        #expect(throws: ToolError.self) { try FileAccess.resolve("out/hosts", c) }
        #expect(throws: ToolError.self) { try FileAccess.resolve("x", ToolContext(mode: .chat, workspace: nil, folders: [], config: AppConfig(), memory: nil)) }
    }
    @Test func writeEditReadMove() async throws {
        let dir = tempDir(), c = ctx(dir)
        let w = try await WriteFileTool().run(.object(["path": .string("n/a.txt"), "content": .string("one\ntwo\nthree")]), c)
        #expect(w.diff?.contains("+two") == true)
        let e = try await EditFileTool().run(.object(["path": .string("n/a.txt"), "old_text": .string("two"), "new_text": .string("2")]), c)
        #expect(e.diff?.contains("-two") == true && e.diff?.contains("+2") == true)
        await #expect(throws: ToolError.self) { try await EditFileTool().run(.object(["path": .string("n/a.txt"), "old_text": .string("zzz"), "new_text": .string("")]), c) }
        let r = try await ReadFileTool().run(.object(["path": .string("n/a.txt")]), c)
        #expect(r.text == "1\tone\n2\t2\n3\tthree")
        _ = try await MoveFileTool().run(.object(["from": .string("n/a.txt"), "to": .string("m/b.txt")]), c)
        let s = try await SearchFilesTool().run(.object(["query": .string("three"), "content": .bool(true)]), c)
        #expect(s.text == "m/b.txt:3: three", "\(s.text)")
        let l = try await ListFilesTool().run(.object(["recursive": .bool(true)]), c)
        #expect(l.text.contains("m/b.txt"))
    }
    @Test func calculator() throws {
        #expect(try Calculator.evaluate("(1200 * 1.1) / 3") == 440)
        #expect(try Calculator.evaluate("2^3^2") == 512)
        #expect(try Calculator.evaluate("-sqrt(16) + 10 % 4") == -2)
        #expect(Calculator.format(try Calculator.evaluate("1/3")) == "0.333333333333")
        #expect(throws: ToolError.self) { try Calculator.evaluate("1/0") }
        #expect(throws: ToolError.self) { try Calculator.evaluate("system(1)") }
        #expect(throws: ToolError.self) { try Calculator.evaluate(String(repeating: "(", count: 500)) }
    }
    @Test func approvalPolicy() {
        #expect(!ApprovalPolicy.needsApproval(.read, mode: .ask))
        #expect(ApprovalPolicy.needsApproval(.write, mode: .ask) && !ApprovalPolicy.needsApproval(.write, mode: .autoEdit))
        #expect(ApprovalPolicy.needsApproval(.execute, mode: .autoEdit) && !ApprovalPolicy.needsApproval(.execute, mode: .fullAuto))
        #expect(ApprovalPolicy.needsApproval(.memory, mode: .fullAuto))
    }
    @Test func toolboxFollowsModeAndSettings() {
        let dir = tempDir()
        var cfg = AppConfig()
        func names(_ mode: ConversationMode, folders: [URL] = []) -> Set<String> {
            Set(Toolbox.tools(for: ToolContext(mode: mode, workspace: mode == .work ? dir : nil, folders: folders, config: cfg, memory: MemoryStore(file: dir.appending(path: "m.json")))).map(\.spec.name))
        }
        #expect(names(.chat) == ["current_time", "calculate", "remember", "clipboard_read", "clipboard_write"])
        #expect(names(.chat, folders: [dir]).contains("read_file") && !names(.chat, folders: [dir]).contains("run_command"))
        #expect(names(.work).contains("run_command") && !names(.work).contains("web_search"))
        cfg.web.enabled = true; cfg.agent.enabled["run_command"] = false
        #expect(names(.work).contains("web_search") && !names(.work).contains("run_command"))
    }
    @Test func sandboxBlocksWritesOutside() async throws {
        let dir = tempDir()
        let outside = FileManager.default.homeDirectoryForCurrentUser.appending(path: "lisorizon-sandbox-\(UUID().uuidString).txt")
        let r = try await Sandbox.run("echo ok > inside.txt; echo bad > '\(outside.path)'; cat inside.txt", in: dir, network: false, timeout: 20)
        #expect(r.output.contains("ok") && r.output.contains("not permitted"))
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "inside.txt").path))
        #expect(!FileManager.default.fileExists(atPath: outside.path))
        let t = try await Sandbox.run("sleep 30", in: dir, network: false, timeout: 1)
        #expect(t.timedOut)
    }
}

@Suite struct WebTests {
    @Test func onlyPublicAddresses() {
        for u in ["http://127.0.0.1:8081/v1", "http://localhost/", "http://192.168.1.2/", "http://10.0.0.1", "http://[::1]/", "file:///etc/hosts",
                  "http://169.254.169.254/", "http://printer.local/", "http://intranet/", "http://0x7f000001/"] {
            #expect(!Web.isPublic(URL(string: u)!), "\(u)")
        }
        #expect(Web.isPublic(URL(string: "https://example.com/a")!))
    }
    @Test func htmlToText() {
        let t = Web.text(fromHTML: "<html><head><title>x</title><script>bad()</script></head><body><h1>見出し</h1><p>A &amp; B&#12354;</p></body></html>")
        #expect(t == "見出し\nA & Bあ")
    }
    @Test func parsesDuckDuckGo() {
        let html = """
        <div class="result results_links"><div class="links_main links_deep result__body"><h2 class="result__title">
        <a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fpage&amp;rut=1">Example <b>Page</b></a></h2>
        <a class="result__snippet" href="x">A short <b>snippet</b>.</a></div></div>
        """
        #expect(Web.parseDuckDuckGo(html) == [Web.Hit(title: "Example Page", url: "https://example.com/page", snippet: "A short snippet .")], "\(Web.parseDuckDuckGo(html))")
    }
}

@Suite struct SSETests {
    @Test func readsStreamWithTools() throws {
        var p = SSEParser()
        var events: [ModelEvent] = []
        for line in [
            #"data: {"model":"m","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}"#,
            #"data: {"model":"m","choices":[{"index":0,"delta":{"reasoning_content":"hmm"},"finish_reason":null}]}"#,
            #"data: {"model":"m","choices":[{"index":0,"delta":{"content":"Hi"},"finish_reason":null}]}"#,
            #"data: {"model":"m","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"calculate","arguments":"{\"expression\":\"1+1\"}"}}]},"finish_reason":null}]}"#,
            #"data: {"model":"m","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#,
            #"data: {"model":"m","choices":[],"usage":{"prompt_tokens":42,"completion_tokens":3,"total_tokens":45,"tokens_per_second":12.5}}"#,
            "data: [DONE]",
        ] { events += try p.push(line) }
        events += p.finish()
        #expect(p.done)
        #expect(events == [.reasoning("hmm"), .text("Hi"), .toolCalls([FunctionCall(id: "c1", name: "calculate", arguments: #"{"expression":"1+1"}"#)]),
                           .finished(model: "m", reason: "tool_calls", promptTokens: 42, tokensPerSecond: 12.5)])
    }
    @Test func errorsInTheStreamThrow() {
        var p = SSEParser()
        #expect(throws: APIError.self) { try p.push(#"data: {"error":{"message":"too long","code":"context_length_exceeded"}}"#) }
    }
}

// MARK: エージェント

/// 決まった返事をするモデル
final class FakeModel: ModelClient, @unchecked Sendable {
    let lock = NSLock()
    var replies: [[ModelEvent]]
    var failFirst: APIError?
    var bodies: [CompletionBody] = []
    let limit: Int
    init(_ replies: [[ModelEvent]], limit: Int = 32_768, failFirst: APIError? = nil) { self.replies = replies; self.limit = limit; self.failFirst = failFirst }
    func contextLimit(model: String?, task: TaskKind) async -> Int { limit }
    func complete(_ body: CompletionBody) -> AsyncThrowingStream<ModelEvent, Error> {
        let (events, fail): ([ModelEvent], APIError?) = lock.withLock {
            bodies.append(body)
            if let f = failFirst { failFirst = nil; return ([], f) }
            return (replies.isEmpty ? [.text("…")] : replies.removeFirst(), nil)
        }
        return AsyncThrowingStream { c in
            if let fail { c.finish(throwing: fail); return }
            for e in events { c.yield(e) }
            c.yield(.finished(model: "fake", reason: "stop", promptTokens: 100, tokensPerSecond: 10))
            c.finish()
        }
    }
}

final class FakeHost: AgentHost, @unchecked Sendable {
    let lock = NSLock()
    var answer: ApprovalDecision
    var asked: [ApprovalRequest] = []
    var mirror: Conversation
    init(_ answer: ApprovalDecision, _ c: Conversation) { self.answer = answer; mirror = c }
    func approve(_ r: ApprovalRequest) async -> ApprovalDecision { lock.withLock { asked.append(r); return answer } }
    func handle(_ e: AgentEvent) async { lock.withLock { mirror.apply(e) } }
}

@Suite struct AgentTests {
    func call(_ name: String, _ args: String) -> ModelEvent { .toolCalls([FunctionCall(id: "c_\(name)", name: name, arguments: args)]) }

    @Test func usesToolThenAnswers() async throws {
        let dir = tempDir()
        let model = FakeModel([[call("write_file", #"{"path":"a.txt","content":"hello"}"#)], [.text("できました")]])
        let start = Conversation(mode: .work, model: "fake", workspace: dir.path)
        let host = FakeHost(.allow, start)
        let ctx = ToolContext(mode: .work, workspace: dir, folders: [], config: AppConfig(), memory: nil)
        let agent = AgentRunner(client: model, tools: Toolbox.tools(for: ctx), context: ctx, host: host)
        let c = try await agent.send(StoredMessage(role: "user", text: "a.txt を作って"), in: start)
        #expect(c.messages.map(\.role) == ["user", "assistant", "tool", "assistant"])
        #expect(c.messages[2].toolUse?.status == .done && c.messages.last?.text == "できました")
        #expect(try String(contentsOf: dir.appending(path: "a.txt"), encoding: .utf8) == "hello")
        #expect(host.asked.count == 1 && host.asked[0].detail?.contains("+hello") == true)
        #expect(host.mirror.messages == c.messages)
        // 2 回目の頼みには、道具の結果が tool の発言として入る
        let second = model.bodies[1].messages
        #expect(second.contains { $0["role"]?.string == "tool" && $0["tool_call_id"]?.string == "c_write_file" })
        #expect(second.first?["content"]?.string?.contains(dir.path) == true)
    }

    @Test func deniedToolIsNotRun() async throws {
        let dir = tempDir()
        let model = FakeModel([[call("run_command", #"{"command":"touch x"}"#)], [.text("やめました")]])
        let start = Conversation(mode: .work, model: "fake", workspace: dir.path)
        let host = FakeHost(.deny, start)
        let ctx = ToolContext(mode: .work, workspace: dir, folders: [], config: AppConfig(), memory: nil)
        let c = try await AgentRunner(client: model, tools: Toolbox.tools(for: ctx), context: ctx, host: host)
            .send(StoredMessage(role: "user", text: "x を作って"), in: start)
        #expect(c.messages[2].toolUse?.status == .denied)
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "x").path))
    }

    @Test func compactsWhenTooLong() async throws {
        var start = Conversation(mode: .chat, model: "fake")
        for i in 0..<6 {
            start.messages.append(StoredMessage(role: "user", text: "質問 \(i) " + String(repeating: "あ", count: 3000)))
            start.messages.append(StoredMessage(role: "assistant", text: "答え \(i)"))
        }
        let model = FakeModel([[.text("要約です")], [.text("続きの答え")]], limit: 8_192)
        let host = FakeHost(.allow, start)
        let ctx = ToolContext(mode: .chat, workspace: nil, folders: [], config: AppConfig(), memory: nil)
        let c = try await AgentRunner(client: model, tools: [], context: ctx, host: host).send(StoredMessage(role: "user", text: "続けて"), in: start)
        #expect(c.summary == "要約です" && c.messages.last?.text == "続きの答え")
        #expect(c.messages.filter(\.compacted).count >= 10)
        #expect(model.bodies.last?.messages.first?["content"]?.string?.contains("要約です") == true)
        #expect(host.mirror.summary == c.summary)
    }

    @Test func retriesAfterContextError() async throws {
        var start = Conversation(mode: .chat, model: "fake")
        start.messages = [StoredMessage(role: "user", text: "前の質問"), StoredMessage(role: "assistant", text: "前の答え")]
        let model = FakeModel([[.text("要約")], [.text("答え")]], failFirst: APIError(400, "too long", code: APIError.contextLengthExceeded))
        let host = FakeHost(.allow, start)
        let ctx = ToolContext(mode: .chat, workspace: nil, folders: [], config: AppConfig(), memory: nil)
        let c = try await AgentRunner(client: model, tools: [], context: ctx, host: host).send(StoredMessage(role: "user", text: "今の質問"), in: start)
        #expect(c.messages.last?.text == "答え" && c.summary == "要約")
        #expect(c.messages.filter { $0.role == "assistant" && $0.text.isEmpty }.isEmpty)
        #expect(host.mirror.messages == c.messages)
    }

    @Test func rememberAlwaysAsks() async throws {
        let dir = tempDir()
        var cfg = AppConfig(); cfg.agent.approval = .fullAuto
        let mem = MemoryStore(file: dir.appending(path: "m.json"))
        let model = FakeModel([[call("remember", #"{"text":"誕生日は5月"}"#)], [.text("覚えました")]])
        let start = Conversation(mode: .chat, model: "fake")
        let host = FakeHost(.allowForConversation, start)
        let ctx = ToolContext(mode: .chat, workspace: nil, folders: [], config: cfg, memory: mem)
        _ = try await AgentRunner(client: model, tools: Toolbox.tools(for: ctx), context: ctx, host: host).send(StoredMessage(role: "user", text: "覚えて"), in: start)
        #expect(host.asked.count == 1 && mem.items.map(\.text) == ["誕生日は5月"])
    }
}

@Suite struct UpdateTests {
    @Test func comparesVersions() {
        #expect(Updates.isNewer("0.5.1", than: "0.5.0"))
        #expect(Updates.isNewer("v0.10.0", than: "0.9.9"))
        #expect(Updates.isNewer("1.0", than: "0.9.9"))
        #expect(!Updates.isNewer("0.5", than: "0.5.0"))
        #expect(!Updates.isNewer("0.4.9", than: "0.5.0"))
        #expect(!Updates.isNewer("0.6.0", than: "dev"))
        #expect(!Updates.isNewer("junk", than: "0.5.0"))
        #expect(Updates.numbers("v0.6.0-beta") == [0, 6, 0])
    }
    @Test func readsOnlyPublishedReleasesOfThisRepository() {
        func json(_ tag: String, url: String = "https://github.com/Lis-louis/lisorizon-MLX/releases/tag/v0.6.0", draft: Bool = false, pre: Bool = false) -> Data {
            try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "html_url": url, "name": "", "draft": draft, "prerelease": pre])
        }
        let r = Updates.parse(json("v0.6.0"))
        #expect(r?.version == "0.6.0" && r?.name == "lisorizon-MLX 0.6.0")
        #expect(Updates.parse(json("v0.6.0", draft: true)) == nil)
        #expect(Updates.parse(json("v0.6.0", pre: true)) == nil)
        #expect(Updates.parse(json("v0.6.0", url: "https://example.com/evil")) == nil)
        #expect(Updates.parse(json("nightly")) == nil)
        #expect(Updates.parse(Data("not json".utf8)) == nil)
    }
}
