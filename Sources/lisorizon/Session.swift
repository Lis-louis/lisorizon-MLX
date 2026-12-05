import AgentCore
import Foundation
import ServerCore

/// 端末でのエージェントの知らせ方と、許可のたずね方
final class CLIHost: AgentHost, @unchecked Sendable {
    let showThinking: Bool
    /// たずねられないとき（端末が無い）にどうするか
    let interactive: Bool
    let quiet: Bool
    private let lock = NSLock()
    private var thinking = false
    private var wroteText = false
    private var toldNoTTY = false

    init(showThinking: Bool, interactive: Bool, quiet: Bool = false) {
        self.showThinking = showThinking; self.interactive = interactive; self.quiet = quiet
    }

    func approve(_ r: ApprovalRequest) async -> ApprovalDecision {
        guard interactive else {
            let first = lock.withLock { defer { toldNoTTY = true }; return !toldNoTTY }
            if first { Terminal.note(L("（端末が無いので、許可のいる操作は断ります。--approval で許す範囲を広げられます）", "(no terminal: actions that need approval are denied; see --approval)")) }
            return .deny
        }
        endLine()
        Terminal.err(Terminal.yellow("? ") + Terminal.bold(r.summary))
        if let d = r.detail, !d.isEmpty {
            let lines = d.components(separatedBy: "\n")
            let shown = lines.prefix(60).joined(separator: "\n")
            Terminal.err(d.hasPrefix("--- ") ? Terminal.diff(shown) : Terminal.dim(shown))
            if lines.count > 60 { Terminal.err(Terminal.dim("… (\(lines.count - 60) more lines)")) }
        }
        let options = r.risk == .memory ? L("[y] 許す  [n] 断る", "[y] allow  [n] deny") : L("[y] 許す  [a] この会話では許す  [n] 断る", "[y] allow  [a] allow for this session  [n] deny")
        while true {
            guard let a = Terminal.ask(Terminal.dim(options) + " ")?.trimmingCharacters(in: .whitespaces).lowercased() else { return .deny }
            switch a {
            case "y", "yes", "はい": return .allow
            case "a", "always": if r.risk != .memory { return .allowForConversation }
            case "n", "no", "", "いいえ": return .deny
            default: break
            }
        }
    }

    func handle(_ e: AgentEvent) async {
        guard !quiet else { return }
        lock.withLock {
            switch e {
            case .delta(let text, let th):
                if !th.isEmpty, showThinking {
                    if !thinking { Terminal.out(Terminal.dim("[" + L("考え中", "thinking") + "] ")); thinking = true }
                    Terminal.out(Terminal.dim(th))
                }
                if !text.isEmpty {
                    if thinking { Terminal.out("\n"); thinking = false }
                    Terminal.out(text); wroteText = true
                }
            case .append(let m) where m.role == "tool":
                endLineLocked()
                let mark = m.toolUse?.status == .done ? Terminal.green("•") : m.toolUse?.status == .denied ? Terminal.yellow("✗") : Terminal.red("!")
                Terminal.err("\(mark) \(m.toolUse?.summary ?? m.toolName ?? "")")
                if let d = m.toolUse?.diff, !d.isEmpty, m.toolUse?.status == .done {
                    let lines = d.components(separatedBy: "\n")
                    Terminal.err(Terminal.diff(lines.prefix(30).joined(separator: "\n")) + (lines.count > 30 ? Terminal.dim("\n… (\(lines.count - 30) more lines)") : ""))
                }
                if m.toolUse?.status == .failed { Terminal.err(Terminal.dim(String(m.text.prefix(300)))) }
            case .status(.compacting):
                endLineLocked(); Terminal.note(L("（会話を要約して縮めています…）", "(summarizing earlier messages…)"))
            default: break
            }
        }
    }

    func endLine() { lock.withLock { endLineLocked() } }
    private func endLineLocked() {
        if thinking || wroteText { Terminal.out("\n"); thinking = false; wroteText = false }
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
    private var current: Task<Conversation, Error>?

    init(config: AppConfig, client: APIClient, conversation: Conversation, interactive: Bool, quiet: Bool = false) {
        self.config = config; self.client = client; self.conversation = conversation
        host = CLIHost(showThinking: config.cli.showThinking, interactive: interactive, quiet: quiet)
    }

    var context: ToolContext {
        ToolContext(mode: conversation.mode, workspace: conversation.workspace.map { URL(fileURLWithPath: $0) },
                    folders: config.agent.folders.map { URL(fileURLWithPath: $0) }, config: config, memory: config.chat.memory ? memory : nil)
    }

    /// 1 つの発言を送って、答え終わるまで待つ。Ctrl-C で止める
    func send(_ message: StoredMessage) async throws {
        let ctx = context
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
        defer { Interrupt.onInterrupt = nil; current = nil; watch.cancel(); allowed = runner.allowed; host.endLine() }
        do {
            conversation = try await task.value
            save()
        } catch is CancellationError {
            Terminal.note(L("（止めました）", "(stopped)"))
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
