import AgentCore
import Foundation
import ServerCore

/// 端末でのエージェントの知らせ方と、許可のたずね方（鈴の見た目。Windows 版と同じ）
final class CLIHost: AgentHost, @unchecked Sendable {
    let showThinking: Bool
    /// たずねられないとき（端末が無い）にどうするか
    let interactive: Bool
    let quiet: Bool
    private let lock = NSLock()
    private var thinking = false
    private var wroteText = false
    private var toldNoTTY = false
    private var spinner: Spinner?
    private var md = TermMarkdown(color: Terminal.color)
    /// 返事の折り返し（続きの行も「❀  」の後ろにそろえる）
    private var wrap: Wrap?

    init(showThinking: Bool, interactive: Bool, quiet: Bool = false) {
        self.showThinking = showThinking; self.interactive = interactive; self.quiet = quiet
    }

    /// 「書く：card.txt」を「書く(card.txt)」にする
    static func toolTitle(_ summary: String) -> String {
        let parts = summary.components(separatedBy: "：").count > 1 ? summary.split(separator: "：", maxSplits: 1).map(String.init)
            : summary.components(separatedBy: ": ").count > 1 ? summary.components(separatedBy: ": ") : [summary]
        if parts.count >= 2 {
            let what = parts.dropFirst().joined(separator: ": ").trimmingCharacters(in: .whitespaces)
            if !what.isEmpty {
                return Terminal.bold(Terminal.gold(parts[0].trimmingCharacters(in: .whitespaces))) + " " + Terminal.gray("(") + Terminal.gray(Terminal.fit(what, 70)) + Terminal.gray(")")
            }
        }
        return Terminal.bold(Terminal.gold(summary))
    }

    func approve(_ r: ApprovalRequest) async -> ApprovalDecision {
        guard interactive else {
            let first = lock.withLock { defer { toldNoTTY = true }; return !toldNoTTY }
            if first { Terminal.note(L("（端末が無いので、許可のいる操作は断ります。--approval で許す範囲を広げられます）", "(no terminal: actions that need approval are denied; see --approval)")) }
            return .deny
        }
        endLine()
        let head = L("🔔  許可が必要です", "🔔  Permission needed")
        let what = Terminal.fit(r.summary, Terminal.width - 8)
        Terminal.err(Terminal.boxed([(head, Terminal.bold(Terminal.gold(head))), (what, what)], Terminal.accent))
        if let d = r.detail, !d.isEmpty {
            let lines = d.components(separatedBy: "\n")
            let shown = lines.prefix(60).joined(separator: "\n")
            let body = d.hasPrefix("--- ") ? Terminal.diff(shown) : Terminal.gray(shown)
            Terminal.err(body.components(separatedBy: "\n").map { "  " + $0 }.joined(separator: "\n"))
            if lines.count > 60 { Terminal.err(Terminal.gray("  … (\(lines.count - 60) more lines)")) }
        }
        let memory = r.risk == .memory
        // 会話の画面では、入力欄のところで ↑↓ か数字で選ぶ
        if Screen.active {
            var options = [L("はい", "Yes")]
            if !memory { options.append(L("はい、この会話ではもう聞かない", "Yes, and don't ask again in this session")) }
            options.append(L("いいえ", "No"))
            switch await Screen.choose(options) {
            case 0?: return .allow
            case 1? where options.count == 3: return .allowForConversation
            default: return .deny
            }
        }
        Terminal.err("  " + Terminal.leaf("1. " + L("はい", "Yes")))
        if !memory { Terminal.err("  " + Terminal.sky("2. " + L("はい、この会話ではもう聞かない", "Yes, and don't ask again in this session"))) }
        Terminal.err("  " + Terminal.pink((memory ? "2. " : "3. ") + L("いいえ", "No")))
        while true {
            guard let a = Terminal.askInline(Terminal.gold("❯") + " ")?.trimmingCharacters(in: .whitespaces).lowercased() else { return .deny }
            switch (a, memory) {
            case ("1", _), ("y", _), ("yes", _), ("はい", _): return .allow
            case ("2", false), ("a", false), ("always", false): return .allowForConversation
            case ("3", false), ("2", true), ("n", _), ("no", _), ("", _), ("いいえ", _): return .deny
            default: break
            }
        }
    }

    func handle(_ e: AgentEvent) async {
        guard !quiet else { return }
        switch e {
        case .status(.thinking): spin(L("考えています…", "Thinking…"))
        case .status(.runningTool(let s)): endLine(); spin(Terminal.fit(s, 60) + "…")
        case .status(.waitingApproval): stopSpinner()
        case .status(.compacting): endLine(); spin(L("会話を要約して縮めています…", "Summarizing earlier messages…"))
        case .delta(let text, let th):
            if !th.isEmpty, showThinking {
                stopSpinner()
                lock.withLock {
                    if !thinking { Terminal.out(Terminal.sky("∘") + "  "); thinking = true; wrap = Wrap(start: 3, indent: 3) }
                    let shown = Terminal.rgb(th.replacingOccurrences(of: "\n", with: "\n   "), 130, 145, 175)
                    Terminal.out(wrap?.feed(shown) ?? shown)
                }
            }
            if !text.isEmpty {
                stopSpinner()
                lock.withLock {
                    if thinking { Terminal.out("\n\n"); thinking = false; wrap = nil }
                    var t = Substring(text)
                    if !wroteText {
                        Terminal.out(Terminal.pink("❀") + "  ")
                        wroteText = true
                        wrap = Wrap(start: 3, indent: 3)
                        while t.first == "\n" { t = t.dropFirst() }
                    }
                    let shown = md.feed(String(t))
                    Terminal.out(wrap?.feed(shown) ?? shown)
                }
            }
        case .append(let m) where m.role == "tool":
            endLine()
            let status = m.toolUse?.status
            let dot = status == .done ? Terminal.accent("●") : status == .denied ? Terminal.yellow("●") : Terminal.red("●")
            Terminal.err(dot + "  " + Self.toolTitle(m.toolUse?.summary ?? m.toolName ?? ""))
            let corner = Terminal.gray("  └ "), pad = "    "
            if m.toolName == "update_plan", status == .done {
                let rows = UpdatePlanTool.parse(m.text).map { r in
                    r.mark == "x" ? Terminal.leaf("☒") + " " + Terminal.gray(r.step)
                        : r.mark == ">" ? Terminal.gold("☐") + " " + Terminal.bold(Terminal.gold(r.step)) : Terminal.gray("☐") + " " + r.step
                }
                for (i, r) in rows.enumerated() { Terminal.err((i == 0 ? corner : pad) + r) }
            } else if let d = m.toolUse?.diff, !d.isEmpty, status == .done {
                Terminal.err(corner + Terminal.gray(m.text.components(separatedBy: "\n").first ?? ""))
                let lines = d.components(separatedBy: "\n").filter { !$0.hasPrefix("---") && !$0.hasPrefix("+++") }
                Terminal.err(Terminal.diff(lines.prefix(30).joined(separator: "\n")).components(separatedBy: "\n").map { pad + $0 }.joined(separator: "\n"))
                if lines.count > 30 { Terminal.err(Terminal.gray(pad + "… (\(lines.count - 30) more lines)")) }
            } else {
                let lines = m.text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                let first = lines.first.map { Terminal.fit($0.trimmingCharacters(in: .whitespaces), Terminal.width - 10) } ?? ""
                let more = lines.count > 1 ? Terminal.gray(" … +\(lines.count - 1) " + L("行", "lines")) : ""
                Terminal.err(corner + (status == .done ? Terminal.gray(first) : Terminal.red(first)) + more)
            }
            Terminal.err("")
        default: break
        }
    }

    private func spin(_ label: String) {
        guard !quiet, interactive else { return }
        let busy = lock.withLock { thinking || wroteText }
        guard !busy else { return }
        stopSpinner()
        let s = Spinner.start(label)
        lock.withLock { spinner = s }
    }

    private func stopSpinner() {
        let s = lock.withLock { defer { spinner = nil }; return spinner }
        s?.stop()
    }

    func endLine() {
        stopSpinner()
        lock.withLock {
            if wroteText { let tail = md.finish(); Terminal.out(wrap?.feed(tail) ?? tail) }
            wrap = nil
            if thinking || wroteText { Terminal.out("\n"); thinking = false; wroteText = false }
        }
    }
}

/// 会話を進める（端末での 1 回分の頼みと、続けての会話）
final class Session: @unchecked Sendable {
    var config: AppConfig
    let client: APIClient
    let store = ConversationStore()
    let memory = MemoryStore()
    let mcp = MCPHub()
    var conversation: Conversation
    var allowed: Set<String> = []
    let host: CLIHost
    /// 「いいえ」と言われた、すすめたモデル（この会話ではもう聞かない）
    var declinedModels: Set<String> = []
    /// 「この会話ではもう聞かない」
    var suggestOff = false
    private var current: Task<Conversation, Error>?

    init(config: AppConfig, client: APIClient, conversation: Conversation, interactive: Bool, quiet: Bool = false) {
        self.config = config; self.client = client; self.conversation = conversation
        host = CLIHost(showThinking: config.cli.showThinking, interactive: interactive, quiet: quiet)
    }

    var context: ToolContext {
        let w = conversation.workspace.map { URL(fileURLWithPath: $0) }
        return ToolContext(mode: conversation.mode, workspace: w, folders: config.agent.folders.map { URL(fileURLWithPath: $0) }, config: config,
                           memory: config.chat.memory ? memory : nil, skills: Skills.enabled(config, workspace: conversation.mode == .work ? w : nil),
                           project: conversation.project.flatMap { id in config.projects.first { $0.id == id } })
    }

    /// 1 つの発言を送って、答え終わるまで待つ。Ctrl-C・Esc で止める（止めたら true）
    @discardableResult
    func send(_ message: StoredMessage) async throws -> Bool {
        var message = message
        var ctx = context
        // 「/名前」ならスキルの手順書を添える
        if message.role == "user", message.skill == nil { _ = try Skills.attach(&message, ctx.skills) }
        if message.role == "user" { ctx.checkpoint = Checkpoints.Recorder(conversation: conversation.id, turn: message.id) }
        let useTools = conversation.tools ?? config.agent.tools
        let mcpTools = useTools ? await mcp.tools(for: config.agent.mcp) : []
        for (name, p) in await mcp.problems { Terminal.note("MCP \(name): \(p)") }
        let tools = useTools ? Toolbox.tools(for: ctx, mcp: mcpTools) : []
        let runner = AgentRunner(client: client, tools: tools, context: ctx, host: host)
        runner.allowed = allowed
        let start = conversation
        let watch = Task { await self.watchProtection() }
        let task = Task { try await runner.send(message, in: start) }
        current = task
        Interrupt.onInterrupt = { task.cancel() }
        Screen.generating(true) { task.cancel() }
        defer { Interrupt.onInterrupt = nil; Screen.generating(false); current = nil; watch.cancel(); allowed = runner.allowed }
        do {
            conversation = try await task.value
            host.endLine()
            save()
            return false
        } catch is CancellationError {
            host.endLine()
            Terminal.err("  " + Terminal.gray(L("└ 止めました · 次はどうしますか？", "└ Interrupted · What should lisorizon do instead?")))
            return true
        } catch {
            host.endLine()
            throw error
        }
    }

    func save() {
        guard config.chat.saveHistory, !conversation.messages.isEmpty else { return }
        try? store.save(conversation)
    }

    /// 保護で止まっていたら知らせる
    private func watchProtection() async {
        var told = false
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            guard let s = try? await client.get("/api/v1/status") else { continue }
            let paused = s["protection"]?["state"]?.string == "paused"
            if paused && !told { host.endLine(); Terminal.note(L("（Mac の保護のため一時停止中です。落ち着いたら続けます）", "(paused to protect your Mac; it will continue once things settle)")); told = true }
            if !paused { told = false }
        }
    }

    func compact() async throws {
        let runner = AgentRunner(client: client, tools: [], context: context, host: host)
        let limit = await client.contextLimit(model: conversation.model, task: conversation.mode == .work ? .work : .chat)
        guard let (s, ids) = try await runner.summarize(conversation, limit: limit) else { Terminal.note(L("縮めるほどの会話がありません。", "Nothing to shorten yet.")); return }
        conversation.apply(.compacted(summary: s, ids: ids))
        save()
        Terminal.note(L("会話を要約しました：", "Summarized:") + "\n" + s)
    }
}

/// Ctrl-C：生成中なら止める。入力を待っているときは終わる
enum Interrupt {
    nonisolated(unsafe) static var onInterrupt: (() -> Void)?
    nonisolated(unsafe) static var source: DispatchSourceSignal?
    static func install() {
        signal(SIGINT, SIG_IGN)
        // 入力を待つ間も受けられるよう、メインでない列で受ける
        let s = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        s.setEventHandler {
            if let f = onInterrupt { f() } else { Terminal.out("\n"); exit(130) }
        }
        s.resume()
        source = s
    }
}
