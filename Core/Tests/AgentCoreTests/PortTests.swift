import Foundation
import Testing
@testable import AgentCore
@testable import ServerCore

// Windows 版 0.1.10 から移した機能の試験（スキル・計画・チェックポイント・フック・定期実行・プロジェクト・書き出し・設定）

private func write(_ dir: URL, _ text: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: dir.appending(path: "SKILL.md"))
}

@Suite struct SkillTests {
    @Test func readsFrontMatter() throws {
        let d = tempDir().appending(path: "notes")
        try write(d, "---\nname: meeting-notes\ndescription: \"Make minutes: from notes\"\nlicense: MIT\n---\n# Steps\n1. Do it\n")
        try FileManager.default.createDirectory(at: d.appending(path: "scripts"), withIntermediateDirectories: true)
        try Data("print(1)".utf8).write(to: d.appending(path: "scripts/fill.py"))
        try Data("x".utf8).write(to: d.appending(path: "template.md"))
        let s = try #require(Skill.load(d, source: .user))
        #expect(s.name == "meeting-notes" && s.description == "Make minutes: from notes" && s.hasScripts)
        #expect(try s.body() == "# Steps\n1. Do it")
        #expect(s.files() == ["scripts/fill.py", "template.md"])
        #expect(throws: ToolError.self) { try s.filePath("../x") }
        #expect(try s.filePath("template.md").lastPathComponent == "template.md")
        #expect(try s.instructions().contains("template.md"))
    }

    @Test func foldedAndMissingFront() throws {
        let t = tempDir()
        try write(t.appending(path: "plain"), "---\nname: plain\ndescription: >\n  line one\n  line two\n---\nbody")
        #expect(Skill.load(t.appending(path: "plain"), source: .user)?.description == "line one line two")
        try write(t.appending(path: "bare"), "# Title\nFirst real line.\n")
        let s = try #require(Skill.load(t.appending(path: "bare"), source: .user))
        #expect(s.name == "bare" && s.description == "First real line.")
    }

    @Test func slashAndList() throws {
        let list = [Skill(name: "notes", description: "d", dir: tempDir(), source: .user, hasScripts: false)]
        let (k, rest) = try #require(Skills.invoked("/notes  today's meeting", list))
        #expect(k.name == "notes" && rest == "today's meeting")
        #expect(Skills.invoked("/other x", list) == nil && Skills.invoked("notes", list) == nil)
        #expect(Skills.promptList(list).contains("- notes: d") && Skills.promptList([]).isEmpty)
    }

    @Test func workspaceSkillsComeFirst() throws {
        let w = tempDir()
        try write(w.appending(path: ".claude/skills/lint"), "---\nname: lint\ndescription: Check style\n---\nRun the linter.")
        let found = Skills.scan(workspace: w)
        #expect(found.first?.name == "lint" && found.first?.source == .workspace)
        var cfg = AppConfig(); cfg.agent.skills["lint"] = false
        #expect(!Skills.enabled(cfg, workspace: w).contains { $0.name == "lint" })
    }

    /// AI がスキルの一覧を受け取り、use_skill で本文を読む。「/名前」でも呼べる
    @Test func listedReadAndInvoked() async throws {
        let d = tempDir().appending(path: "notes")
        try write(d, "---\nname: notes\ndescription: Make minutes\n---\nStep one: list decisions.")
        let skill = try #require(Skill.load(d, source: .user))
        let model = FakeModel([[.toolCalls([FunctionCall(id: "c1", name: "use_skill", arguments: #"{"name":"notes"}"#)])], [.text("ok")]])
        let ctx = ToolContext(mode: .chat, workspace: nil, folders: [], config: AppConfig(), memory: nil, skills: [skill])
        let tools = Toolbox.tools(for: ctx)
        #expect(tools.contains { $0.spec.name == "use_skill" } && tools.contains { $0.spec.name == "read_skill_file" })
        let start = Conversation(mode: .chat, model: "fake")
        let c = try await AgentRunner(client: model, tools: tools, context: ctx, host: FakeHost(.deny, start))
            .send(StoredMessage(role: "user", text: "minutes please"), in: start)
        #expect(model.bodies[0].messages[0]["content"]?.string?.contains("- notes: Make minutes") == true)
        #expect(c.messages[2].text.contains("Step one: list decisions."))
        var m = StoredMessage(role: "user", text: "/notes today")
        #expect(try Skills.attach(&m, [skill]))
        #expect(m.text == "today" && m.skill?.name == "notes")
        let j = AgentRunner.userJSON(m)["content"]?.string ?? ""
        #expect(j.contains("Step one") && j.contains("My request: today"))
        // スキルが無ければ道具は出さない
        #expect(!Toolbox.tools(for: ToolContext(mode: .chat, workspace: nil, folders: [], config: AppConfig(), memory: nil)).contains { $0.spec.name == "use_skill" })
    }
}

@Suite struct PlanTests {
    @Test func planToolWritesChecklist() async throws {
        let ctx = ToolContext(mode: .work, workspace: tempDir(), folders: [], config: AppConfig(), memory: nil)
        let out = try await UpdatePlanTool().run(JSON(text: #"{"steps":[{"step":"Read","status":"done"},{"step":"Fix","status":"in_progress"},{"step":"Test","status":"pending"}]}"#)!, ctx)
        #expect(out.text.hasPrefix("- [x] Read\n- [>] Fix\n- [ ] Test"))
        #expect(out.text.contains("Now work on: Fix"))
        let rows = UpdatePlanTool.parse(out.text)
        #expect(rows.map(\.mark) == ["x", ">", " "] && rows.map(\.step) == ["Read", "Fix", "Test"])
        #expect(UpdatePlanTool().summary(JSON(text: #"{"steps":[{"step":"a","status":"done"},{"step":"b","status":"pending"}]}"#)!).contains("1/2"))
        // 作業モードだけ
        #expect(Toolbox.tools(for: ctx).contains { $0.spec.name == "update_plan" })
        #expect(!Toolbox.tools(for: ToolContext(mode: .chat, workspace: nil, folders: [], config: AppConfig(), memory: nil)).contains { $0.spec.name == "update_plan" })
    }
}

@Suite struct CheckpointTests {
    /// 道具で変えたファイルを、頼みの前に戻す（書き換え・新しいファイル・動かす・新しいフォルダ）
    @Test func restoresFileChanges() async throws {
        let w = tempDir(), root = tempDir()
        try Data("old".utf8).write(to: w.appending(path: "a.txt"))
        try Data("keep".utf8).write(to: w.appending(path: "m.txt"))
        let conv = UUID(), turn = UUID()
        var ctx = ToolContext(mode: .work, workspace: w, folders: [], config: AppConfig(), memory: nil)
        ctx.checkpoint = Checkpoints.Recorder(conversation: conv, turn: turn, root: root)
        _ = try await WriteFileTool().run(JSON(text: #"{"path":"a.txt","content":"new"}"#)!, ctx)
        _ = try await WriteFileTool().run(JSON(text: #"{"path":"sub/dir/b.txt","content":"b"}"#)!, ctx)
        _ = try await MoveFileTool().run(JSON(text: #"{"from":"m.txt","to":"moved.txt"}"#)!, ctx)
        #expect(Checkpoints.turns(conv, root: root) == [turn])
        let r = Checkpoints.restore(conv, turns: [turn], root: root)
        #expect(r.failed.isEmpty && r.changed >= 4)
        #expect(try String(contentsOf: w.appending(path: "a.txt"), encoding: .utf8) == "old")
        #expect(!FileManager.default.fileExists(atPath: w.appending(path: "sub").path))
        #expect(FileManager.default.fileExists(atPath: w.appending(path: "m.txt").path))
        #expect(!FileManager.default.fileExists(atPath: w.appending(path: "moved.txt").path))
        #expect(Checkpoints.turns(conv, root: root).isEmpty)
    }

    @Test func discardKeepsFiles() async throws {
        let w = tempDir(), root = tempDir(), conv = UUID(), turn = UUID()
        var ctx = ToolContext(mode: .work, workspace: w, folders: [], config: AppConfig(), memory: nil)
        ctx.checkpoint = Checkpoints.Recorder(conversation: conv, turn: turn, root: root)
        _ = try await WriteFileTool().run(JSON(text: #"{"path":"x.txt","content":"x"}"#)!, ctx)
        Checkpoints.discard(conv, turns: [turn], root: root)
        #expect(Checkpoints.turns(conv, root: root).isEmpty)
        #expect(FileManager.default.fileExists(atPath: w.appending(path: "x.txt").path))
    }
}

@Suite struct HookTests {
    @Test func matching() {
        #expect(Hook(event: .beforeTool, tools: "", command: "x").matches(.beforeTool, tool: "write_file"))
        #expect(Hook(event: .beforeTool, tools: "read_file, mcp_*", command: "x").matches(.beforeTool, tool: "mcp_search"))
        #expect(!Hook(event: .beforeTool, tools: "read_file", command: "x").matches(.beforeTool, tool: "write_file"))
        #expect(!Hook(event: .afterTool, command: "x").matches(.beforeTool, tool: "a"))
        #expect(!Hook(event: .beforeTool, command: "x", enabled: false).matches(.beforeTool, tool: "a"))
        #expect(Hook(event: .stop, tools: "nothing", command: "x").matches(.stop, tool: ""))
    }

    /// 道具の前のフックが 2 で終われば止める。後のフックは結果に足す。JSON は標準入力に来る
    @Test func blocksAndAddsFeedback() async throws {
        let dir = tempDir()
        var cfg = AppConfig()
        cfg.agent.hooks = [
            Hook(event: .beforeTool, tools: "run_command", command: "echo 'no commands' >&2; exit 2"),
            Hook(event: .afterTool, tools: "write_file", command: "grep -q '\"tool\":\"write_file\"' && { echo 'checked' >&2; exit 2; }"),
            Hook(event: .stop, command: "cat > stop.json"),
        ]
        cfg.agent.approval = .fullAuto
        let model = FakeModel([[.toolCalls([FunctionCall(id: "a", name: "run_command", arguments: #"{"command":"touch x"}"#),
                                            FunctionCall(id: "b", name: "write_file", arguments: #"{"path":"w.txt","content":"w"}"#)])],
                               [.text("done")]])
        let start = Conversation(mode: .work, model: "fake", workspace: dir.path)
        let ctx = ToolContext(mode: .work, workspace: dir, folders: [], config: cfg, memory: nil)
        let c = try await AgentRunner(client: model, tools: Toolbox.tools(for: ctx), context: ctx, host: FakeHost(.allow, start))
            .send(StoredMessage(role: "user", text: "go"), in: start)
        let tools = c.messages.filter { $0.role == "tool" }
        #expect(tools[0].toolUse?.status == .denied && tools[0].text.contains("no commands"))
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "x").path))
        #expect(tools[1].toolUse?.status == .done && tools[1].text.contains("[Hook] checked"))
        let stop = try String(contentsOf: dir.appending(path: "stop.json"), encoding: .utf8)
        #expect(stop.contains("\"event\":\"stop\"") && stop.contains("done"))
    }

    /// 渡した中身を読まずに終わるフックでも、アプリごと落ちない（SIGPIPE）
    @Test func survivesAHookThatDoesNotReadItsInput() async throws {
        let big = JSON.object(["result": .string(String(repeating: "x", count: 1_000_000))])
        let (code, _) = try await Hooks.exec("exit 0", payload: big, cwd: nil)
        #expect(code == 0)
        try await Task.sleep(for: .milliseconds(300))   // 書き込みは裏で続く
    }

    /// 途中で終わった MCP のプログラムに頼んでも、アプリごと落ちずにエラーになる
    @Test func survivesAnMCPServerThatStops() async throws {
        let script = #"read l; echo '{"jsonrpc":"2.0","id":1,"result":{}}'; exec 0<&-; sleep 1"#
        let client = MCPClient(MCPServer(name: "gone", command: "/bin/sh", args: ["-c", script]))
        do { try await client.start() } catch {}   // 初めの知らせを書くときに、もう読む相手がいないことがある
        try await Task.sleep(for: .milliseconds(300))
        await #expect(throws: (any Error).self) { try await client.call("x", .object([:])) }
        client.stop()
    }
}

@Suite struct ScheduleTests {
    @Test func dueOnceADayInTheWindow() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // 2026-12-10 は木曜（3）
        func at(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: h, minute: m))! }
        func s(_ time: String, _ days: [Int] = []) -> Schedule { Schedule(name: "n", prompt: "p", time: time, days: days) }
        #expect(!s("07:30").due(now: at(7, 29), lastDay: nil, calendar: cal))
        #expect(s("07:30").due(now: at(7, 30), lastDay: nil, calendar: cal))
        #expect(s("07:30").due(now: at(8, 29), lastDay: nil, calendar: cal))
        #expect(!s("07:30").due(now: at(8, 31), lastDay: nil, calendar: cal))
        #expect(!s("07:30").due(now: at(7, 45), lastDay: "2026-12-10", calendar: cal))
        #expect(s("07:30", [3]).due(now: at(7, 40), lastDay: nil, calendar: cal))
        #expect(!s("07:30", [0, 1]).due(now: at(7, 40), lastDay: nil, calendar: cal))
        #expect(!s("7時").due(now: at(7, 40), lastDay: nil, calendar: cal))
    }

    /// Windows 版の設定ファイル（camelCase・曜日の数）がそのまま読める
    @Test func readsWindowsConfig() throws {
        let id = UUID(), pid = UUID()
        let json = """
        {"schedules":[{"id":"\(id.uuidString)","name":"朝","prompt":"今日の予定","time":"07:30","days":[0,4],"mode":"work","workspace":"/tmp","project":"\(pid.uuidString)","enabled":true}],
         "projects":[{"id":"\(pid.uuidString)","name":"庭","instructions":"庭師として","files":[]}],
         "agent":{"skills":{"notes":false},"hooks":[{"event":"afterTool","tools":"write_file","command":"echo","enabled":true}],
                  "mcp":[{"name":"remote","url":"https://example.com/mcp","headers":{"Authorization":"Bearer t"}}]}}
        """
        let c = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(c.schedules.first?.days == [0, 4] && c.schedules.first?.mode == .work && c.schedules.first?.project == pid)
        #expect(c.projects.first?.name == "庭" && c.agent.skills["notes"] == false)
        #expect(c.agent.hooks.first?.event == .afterTool && c.agent.mcp.first?.httpURL == "https://example.com/mcp")
        #expect(c.agent.mcp.first?.command == "" && c.agent.mcp.first?.headers["Authorization"] == "Bearer t")
        // 書いて読み直しても同じ
        let again = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(c))
        #expect(again == c)
        #expect(try ConfigFile.set(c, "agent.skills.other", "false").agent.skills["other"] == false)
    }
}

@Suite struct ProjectAndExportTests {
    @Test func promptHasInstructionsAndFiles() throws {
        let t = tempDir()
        try Data("Use metric units.".utf8).write(to: t.appending(path: "terms.md"))
        var p = Project(name: " Garden ")
        p.instructions = "Answer as a gardener."
        p.files = [t.appending(path: "terms.md").path, t.appending(path: "missing.txt").path]
        let s = p.prompt()
        #expect(s.contains("“Garden”") && s.contains("Answer as a gardener."))
        #expect(s.contains("[File: terms.md]") && s.contains("Use metric units."))
        #expect(s.contains("missing.txt] (could not be read)"))
        let ctx = ToolContext(mode: .chat, workspace: nil, folders: [], config: AppConfig(), memory: nil, project: p)
        let r = AgentRunner(client: FakeModel([]), tools: [], context: ctx, host: FakeHost(.deny, Conversation()))
        #expect(r.system(Conversation()).contains("Answer as a gardener."))
        // 名前の読み（Windows 版と同じ一文）
        #expect(r.system(Conversation()).contains("read りぞりぞん (Rizorizon)"))
    }

    @Test func markdownHasTurnsAndTools() {
        var c = Conversation(title: "Hello", mode: .chat, model: "gemma")
        c.messages.append(StoredMessage(role: "user", text: "hi there"))
        c.messages.append(StoredMessage(role: "tool", text: "12:00", toolUse: ToolUse(status: .done, summary: "Check the time")))
        c.messages.append(StoredMessage(role: "assistant", text: "It is noon.", thinking: "secret"))
        let md = c.markdown()
        #expect(md.hasPrefix("# Hello\n"))
        #expect(md.contains("gemma") && md.contains("hi there") && md.contains("It is noon.") && md.contains("🔧 Check the time"))
        #expect(!md.contains("secret"))
    }

    /// 前の版の会話ファイル（skill・project が無い）も読める
    @Test func oldConversationsStillLoad() throws {
        var c = Conversation(title: "old", mode: .chat)
        c.messages.append(StoredMessage(role: "user", text: "x"))
        var json = try #require(JSON(text: String(decoding: JSONEncoder().encode(c), as: UTF8.self)))
        if case .object(var o) = json { o["project"] = nil; json = .object(o) }
        let back = try JSONDecoder().decode(Conversation.self, from: Data(json.text.utf8))
        #expect(back.project == nil && back.messages.first?.skill == nil)
    }
}

@Suite struct MarkdownBlockTests {
    @Test func splitsBlocks() {
        let md = """
        # Title
        Some **bold** text
        still the same paragraph

        | Name | Age |
        |:-----|----:|
        | A \\| B | 3 |
        | C |

        ```swift
        let x = 1
        ```
        ---
        tail
        """
        let b = MarkdownBlock.parse(md)
        #expect(b == [
            .heading(level: 1, text: "Title"),
            .text("Some **bold** text\nstill the same paragraph"),
            .table([["Name", "Age"], ["A | B", "3"], ["C", ""]]),
            .code(language: "swift", code: "let x = 1"),
            .rule,
            .text("tail"),
        ])
    }

    @Test func unfinishedCodeAndPlainPipes() {
        #expect(MarkdownBlock.parse("look:\n```\nhalf") == [.text("look:"), .code(language: "", code: "half")])
        // 区切りの行が無ければ表ではない
        #expect(MarkdownBlock.parse("| just a pipe |") == [.text("| just a pipe |")])
        #expect(MarkdownBlock.parse("#hashtag") == [.text("#hashtag")])
        #expect(MarkdownBlock.parse("- a\n- b") == [.text("- a\n- b")])
    }
}

@Suite struct TermMarkdownTests {
    func run(_ chunks: [String], color: Bool = false) -> String {
        var md = TermMarkdown(color: color)
        return chunks.map { md.feed($0) }.joined() + md.finish()
    }
    /// Windows 版と同じ：かたまりの切れ目をまたいでも箇条書きを見分ける
    @Test func bulletsSplitAcrossChunks() {
        #expect(run(["*", "   a\n", "-", " b"]) == "•   a\n   • b")
        #expect(run(["**bold** x"]) == "**bold** x")
        #expect(run(["-1 and *x"]) == "-1 and *x")
        #expect(run(["*"]) == "*")
    }
    @Test func colorsCodeAndBold() {
        let out = run(["# T\n", "**b** `c`\n```\nx\n```"], color: true)
        #expect(out.contains("\u{1B}[1;38;2;77;159;255mT"))       // 見出しは青の太字
        #expect(out.contains("\u{1B}[1;38;2;240;245;255mb"))      // 太字は白
        #expect(out.contains("\u{1B}[38;2;185;218;255mc"))        // インラインのコードはとても薄い青
        #expect(out.contains("\u{1B}[38;2;158;201;255mx"))        // コードブロックは氷のような青
    }
}
