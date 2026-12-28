import Foundation
import ServerCore

// MARK: モデルとのやりとり

/// モデルに渡す頼み（OpenAI の形）
public struct CompletionBody: Sendable {
    public var model: String?
    public var messages: [JSON]
    public var tools: [JSON]
    public var temperature: Double
    public var maxTokens: Int
    public var task: TaskKind
    public init(model: String?, messages: [JSON], tools: [JSON] = [], temperature: Double = 0.7, maxTokens: Int = 4096, task: TaskKind = .chat) {
        self.model = model; self.messages = messages; self.tools = tools; self.temperature = temperature; self.maxTokens = maxTokens; self.task = task
    }

    /// /v1/chat/completions に送る本文
    public func json(stream: Bool) -> JSON {
        var o: [String: JSON] = ["messages": .array(messages), "temperature": .double(temperature), "max_tokens": .int(maxTokens),
                                 "stream": .bool(stream), "lisorizon_task": .string(task.rawValue)]
        if let model { o["model"] = .string(model) }
        if !tools.isEmpty { o["tools"] = .array(tools) }
        if stream { o["stream_options"] = .object(["include_usage": .bool(true)]) }
        return .object(o)
    }
}

public enum ModelEvent: Sendable, Equatable {
    case text(String)
    case reasoning(String)
    case toolCalls([FunctionCall])
    /// 終わり。どのモデルが答えたか・入力の字句数・速さ
    case finished(model: String, reason: String, promptTokens: Int, tokensPerSecond: Double)
}

/// モデルに頼むところ。アプリの中では直接、CLI では API を通す
public protocol ModelClient: Sendable {
    func complete(_ body: CompletionBody) -> AsyncThrowingStream<ModelEvent, Error>
    /// このモデルとこの種類の頼みの、入力の長さの上限
    func contextLimit(model: String?, task: TaskKind) async -> Int
}

// MARK: 道具

public enum ToolRisk: String, Sendable {
    /// 読むだけ（許したフォルダの中）
    case read
    /// 書き換える
    case write
    /// コマンドを動かす
    case execute
    /// Mac の外のネットを使う（設定でオンにしたときだけ出す）
    case network
    /// クリップボード・カレンダーなど、個人の情報を読む
    case personal
    /// 覚えておく
    case memory
}

public struct ToolSpec: Sendable {
    public var name: String
    public var description: String
    /// 引数の形（JSON Schema）
    public var parameters: JSON
    public var risk: ToolRisk
    public init(name: String, description: String, parameters: JSON, risk: ToolRisk) {
        self.name = name; self.description = description; self.parameters = parameters; self.risk = risk
    }
    /// モデルに渡す形
    public var json: JSON {
        .object(["type": .string("function"), "function": .object(["name": .string(name), "description": .string(description), "parameters": parameters])])
    }
}

/// 道具を使うときに分かっていること
public struct ToolContext: Sendable {
    public var mode: ConversationMode
    /// 作業モードの作業フォルダ
    public var workspace: URL?
    /// ふだんの会話で使ってよいフォルダ
    public var folders: [URL]
    public var config: AppConfig
    public var memory: MemoryStore?
    /// 使えるスキル
    public var skills: [Skill] = []
    /// ファイルを変える前の控え（あれば）
    public var checkpoint: Checkpoints.Recorder?
    /// 会話の入っているプロジェクト
    public var project: Project?
    public init(mode: ConversationMode, workspace: URL?, folders: [URL], config: AppConfig, memory: MemoryStore?,
                skills: [Skill] = [], checkpoint: Checkpoints.Recorder? = nil, project: Project? = nil) {
        self.mode = mode; self.workspace = workspace; self.folders = folders; self.config = config; self.memory = memory
        self.skills = skills; self.checkpoint = checkpoint; self.project = project
    }
    /// 読み書きしてよい場所
    public var roots: [URL] { mode == .work ? (workspace.map { [$0] } ?? []) : folders }
}

public struct ToolOutput: Sendable {
    public var text: String
    public var diff: String?
    /// 会話に見せる画像のファイル
    public var images: [String]?
    public init(_ text: String, diff: String? = nil, images: [String]? = nil) { self.text = text; self.diff = diff; self.images = images }
}

public struct ToolError: Error, Sendable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public protocol AgentTool: Sendable {
    var spec: ToolSpec { get }
    /// 許可をたずねるときに見せる説明
    func summary(_ args: JSON) -> String
    /// 書き換える前に見せる差分など（あれば）
    func preview(_ args: JSON, _ ctx: ToolContext) async -> String?
    func run(_ args: JSON, _ ctx: ToolContext) async throws -> ToolOutput
}
extension AgentTool {
    public func preview(_ args: JSON, _ ctx: ToolContext) async -> String? { nil }
}

// MARK: 許可

public struct ApprovalRequest: Sendable {
    public var tool: String
    public var risk: ToolRisk
    public var summary: String
    public var detail: String?
}

public enum ApprovalDecision: Sendable, Equatable {
    case allow
    /// この会話のあいだは、この道具をたずねずに使う
    case allowForConversation
    case deny
}

public enum ApprovalPolicy {
    /// 使う前にたずねるか
    public static func needsApproval(_ risk: ToolRisk, mode: ApprovalMode) -> Bool {
        switch risk {
        case .read, .network: false   // ネットは設定でオンにしたことを許しとみなす
        case .memory: true            // 覚えることは、いつもたずねる
        case .personal: mode != .fullAuto
        case .write: mode == .ask
        case .execute: mode != .fullAuto
        }
    }
}

// MARK: 進み具合

public enum AgentStatus: Sendable, Equatable {
    case thinking
    case runningTool(String)
    case waitingApproval
    case compacting
    case idle
}

/// 会話への変更。エージェントと画面の両方が Conversation.apply で同じように当てる
public enum AgentEvent: Sendable {
    case append(StoredMessage)
    /// 最後の発言に足す
    case delta(text: String, thinking: String)
    /// 最後の発言の道具の呼び出しを決める
    case toolCalls([FunctionCall])
    /// 古い発言を要約に置きかえた
    case compacted(summary: String, ids: [UUID])
    case model(String)
    /// 最後の発言を消す（長すぎて送れなかった空の返事）
    case dropLast
    case status(AgentStatus)
    case usage(promptTokens: Int, limit: Int, tokensPerSecond: Double)
}

extension Conversation {
    public mutating func apply(_ e: AgentEvent) {
        switch e {
        case .append(let m):
            messages.append(m)
            if title.isEmpty, m.role == "user" { title = Conversation.title(from: m.text.isEmpty ? (m.attachments.first?.name ?? "") : m.text) }
            updated = Date()
        case .delta(let t, let th):
            guard !messages.isEmpty else { return }
            messages[messages.count - 1].text += t
            messages[messages.count - 1].thinking += th
        case .toolCalls(let c):
            guard !messages.isEmpty else { return }
            messages[messages.count - 1].toolCalls = c
        case .compacted(let s, let ids):
            summary = s
            let set = Set(ids)
            for i in messages.indices where set.contains(messages[i].id) { messages[i].compacted = true }
        case .model(let m): model = m
        case .dropLast: if !messages.isEmpty { messages.removeLast() }
        case .status, .usage: break
        }
    }
}

/// エージェントを動かす側（画面・CLI）
public protocol AgentHost: Sendable {
    func approve(_ request: ApprovalRequest) async -> ApprovalDecision
    func handle(_ event: AgentEvent) async
}

// MARK: エージェント

/// 会話を進める。モデルが道具を呼べば使い、結果を渡してまた頼む
public final class AgentRunner: @unchecked Sendable {
    public let client: any ModelClient
    public let tools: [any AgentTool]
    public let context: ToolContext
    public let host: any AgentHost
    /// 道具ごとに「この会話では許す」（同じ会話の次の頼みに引き継げる）
    public var allowed: Set<String> = []
    /// 字句の数の見積もり（バイト数あたり）。返事の usage で合わせる
    private var tokensPerByte = 1.0 / 3.0
    /// 道具の結果の長さの上限（文字）
    public static let maxToolOutput = 24_000

    public init(client: any ModelClient, tools: [any AgentTool], context: ToolContext, host: any AgentHost) {
        self.client = client; self.tools = tools; self.context = context; self.host = host
    }

    private var config: AppConfig { context.config }
    private var task: TaskKind { context.mode == .work ? .work : .chat }

    /// 発言を足して、答え終わるまで進める。変えた会話を返す
    public func send(_ message: StoredMessage, in start: Conversation) async throws -> Conversation {
        var c = start
        func emit(_ e: AgentEvent) async { c.apply(e); await host.handle(e) }
        await emit(.append(message))
        defer { Task { [host] in await host.handle(.status(.idle)) } }
        let useTools = (c.tools ?? config.agent.tools) && !tools.isEmpty
        let approval = c.approval ?? config.agent.approval
        var retried = false
        // 小さいモデルが道具を使わずに止まったとき、続けるよう促す（会話には残さない。最大 2 回）
        var nudge: String? = nil, nudged = 0, usedTools = false
        for step in 0..<config.agent.maxSteps {
            try Task.checkCancellation()
            let limit = await client.contextLimit(model: c.model, task: task)
            if config.chat.autoCompact, estimate(c, useTools: useTools) > Int(Double(limit) * 0.8),
               let (summary, ids) = try await summarize(c, limit: limit) {
                await emit(.compacted(summary: summary, ids: ids))
            }
            await emit(.status(.thinking))
            await emit(.append(StoredMessage(role: "assistant", text: "")))
            var calls: [FunctionCall] = []
            do {
                var messages = prompt(c)
                if let n = nudge { messages.append(.object(["role": .string("user"), "content": .string(n)])); nudge = nil }
                let body = CompletionBody(model: c.model, messages: messages, tools: useTools ? tools.map(\.spec.json) : [],
                                          temperature: config.chat.temperature, maxTokens: config.chat.maxOutputTokens, task: task)
                for try await e in client.complete(body) {
                    switch e {
                    case .text(let t): await emit(.delta(text: t, thinking: ""))
                    case .reasoning(let t): await emit(.delta(text: "", thinking: t))
                    case .toolCalls(let tc): calls += tc
                    case .finished(let model, _, let promptTokens, let speed):
                        if c.model != model { await emit(.model(model)) }
                        let bytes = promptBytes(c, useTools: useTools)
                        if promptTokens > 0, bytes > 0 { tokensPerByte = Double(promptTokens) / Double(bytes) }
                        await emit(.usage(promptTokens: promptTokens, limit: limit, tokensPerSecond: speed))
                    }
                }
                // 止められたとき、流れはエラーを出さずに終わることがある
                try Task.checkCancellation()
            } catch let e as APIError where e.code == APIError.contextLengthExceeded && !retried {
                // 長すぎた：空の返事を消し、縮めてからもう一度
                await emit(.dropLast)
                retried = true
                if let (summary, ids) = try await summarize(c, limit: limit, force: true) { await emit(.compacted(summary: summary, ids: ids)) }
                continue
            }
            let text = c.messages.last.flatMap { $0.role == "assistant" ? $0.text : nil } ?? ""
            // 道具を呼ばずに、文の中に呼び出しを書いてしまった
            if calls.isEmpty, useTools { calls = TextCalls.salvage(text, tools: tools.map(\.spec)) }
            if !calls.isEmpty { await emit(.toolCalls(calls)) }
            if calls.isEmpty {
                if useTools, nudged < 2, step + 1 < config.agent.maxSteps, let n = nudgeFor(c, text: text, usedTools: usedTools) {
                    nudged += 1; nudge = n
                    continue
                }
                await runStopHooks(c); return c
            }
            usedTools = true
            for call in calls {
                try Task.checkCancellation()
                let result = await use(call, approval: approval, conversation: c.id.uuidString)
                await emit(.append(result))
            }
            if step == config.agent.maxSteps - 1 {
                await emit(.append(StoredMessage(role: "assistant", text: Self.say("道具を使える回数の上限に達したので、ここで止めました。", "Stopped: reached the limit on tool steps."))))
            }
        }
        return c
    }

    /// 道具を使わずに止まったが、まだ終わっていなさそうなとき、続けさせる一言
    func nudgeFor(_ c: Conversation, text: String, usedTools: Bool) -> String? {
        let has = { (n: String) in self.tools.contains { $0.spec.name == n } }
        let work = c.mode == .work
        let namesTool = tools.contains { text.contains($0.spec.name) }
        if work, text.contains("```"), has("write_file"), !usedTools {
            return "(from the app) You only showed code; nothing was saved. Do not paste code into the reply. Call write_file now to save it into the work folder, then run it with run_command if it can be checked, and keep going until the task is finished."
        }
        if namesTool {
            return "(from the app) You described a tool call in text, but no tool ran. Call the tool now using the tool-calling format, not text or JSON in the reply, and keep going until the task is finished."
        }
        if work, !usedTools, has("write_file"), Self.looksUnfinished(text) {
            return "(from the app) Don't stop to announce a plan. Do the work now with the tools, step by step, until the task is finished."
        }
        return nil
    }

    /// 「これからやります」で終わっていて、まだ何もしていなさそうな返事
    static func looksUnfinished(_ text: String) -> Bool {
        let tail = String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(80))
        return ["始めます", "作成します", "書き込みます", "進めます", "実行します", "作ります", "立てます", "Let me", "I will", "I'll", "Next,"].contains { tail.contains($0) }
    }

    /// 返事が終わったときのフック
    private func runStopHooks(_ c: Conversation) async {
        let hooks = config.agent.hooks
        guard hooks.contains(where: { $0.matches(.stop, tool: "") }) else { return }
        let last = c.messages.last { $0.role == "assistant" }?.text
        let p = Hooks.payload(.stop, tool: "", args: .null, result: last, conversation: c.id.uuidString, workspace: context.workspace)
        _ = await Hooks.run(hooks, .stop, tool: "", payload: p, cwd: context.workspace)
    }

    /// 道具を 1 回使い、結果の発言を返す
    private func use(_ original: FunctionCall, approval: ApprovalMode, conversation: String) async -> StoredMessage {
        // 小さいモデルはスキルの名前を道具の名前として呼ぶことがある：use_skill として扱う
        var call = original
        if !tools.contains(where: { $0.spec.name == call.name }), tools.contains(where: { $0.spec.name == "use_skill" }),
           context.skills.contains(where: { $0.name == call.name }) {
            call = FunctionCall(id: call.id, name: "use_skill", arguments: JSON.object(["name": .string(call.name)]).text)
        }
        func reply(_ text: String, _ use: ToolUse) -> StoredMessage {
            StoredMessage(role: "tool", text: Self.clip(text), toolCallID: call.id, toolName: call.name, toolUse: use)
        }
        guard let tool = tools.first(where: { $0.spec.name == call.name }) else {
            return reply("Error: there is no tool named \(call.name).", ToolUse(status: .failed, summary: call.name))
        }
        let args = JSON(text: call.arguments) ?? .object([:])
        let summary = tool.summary(args)
        let hooks = config.agent.hooks, cwd = context.workspace
        if hooks.contains(where: { $0.matches(.beforeTool, tool: call.name) }) {
            let p = Hooks.payload(.beforeTool, tool: call.name, args: args, result: nil, conversation: conversation, workspace: cwd)
            if let why = await Hooks.run(hooks, .beforeTool, tool: call.name, payload: p, cwd: cwd).blocked {
                return reply("NOT DONE: a hook set by the user blocked this action: \(why)", ToolUse(status: .denied, summary: summary))
            }
        }
        if ApprovalPolicy.needsApproval(tool.spec.risk, mode: approval), !allowed.contains(call.name) {
            await host.handle(.status(.waitingApproval))
            let detail = await tool.preview(args, context)
            switch await host.approve(ApprovalRequest(tool: call.name, risk: tool.spec.risk, summary: summary, detail: detail)) {
            case .deny: return reply("NOT DONE: the user declined this action, so nothing was changed. Tell the user it was not done. Do not try it again unless the user asks.", ToolUse(status: .denied, summary: summary))
            case .allowForConversation: allowed.insert(call.name)
            case .allow: break
            }
        }
        await host.handle(.status(.runningTool(summary)))
        var text: String, record: ToolUse
        do {
            let out = try await tool.run(args, context)
            text = out.text.isEmpty ? "(done)" : out.text; record = ToolUse(status: .done, summary: summary, diff: out.diff, images: out.images)
        } catch is CancellationError {
            return reply("Cancelled.", ToolUse(status: .failed, summary: summary))
        } catch {
            text = "Error: \(error)"; record = ToolUse(status: .failed, summary: summary)
        }
        if hooks.contains(where: { $0.matches(.afterTool, tool: call.name) }) {
            let p = Hooks.payload(.afterTool, tool: call.name, args: args, result: text, conversation: conversation, workspace: cwd)
            for f in await Hooks.run(hooks, .afterTool, tool: call.name, payload: p, cwd: cwd).feedback { text += "\n\n[Hook] \(f)" }
        }
        return reply(text, record)
    }

    static func clip(_ s: String) -> String {
        guard s.count > maxToolOutput else { return s }
        let half = maxToolOutput / 2
        return String(s.prefix(half)) + "\n…(\(s.count - maxToolOutput) characters omitted)…\n" + String(s.suffix(half))
    }

    // MARK: 入力を作る

    /// モデルに渡す発言（はじめの指示・要約・縮めていない発言）
    public func prompt(_ c: Conversation) -> [JSON] {
        var out: [JSON] = [.object(["role": .string("system"), "content": .string(system(c))])]
        for m in c.messages where !m.compacted {
            switch m.role {
            case "user": out.append(Self.userJSON(m))
            case "assistant":
                // 返事の途中で止めた空の発言は渡さない
                if m.text.isEmpty && m.toolCalls.isEmpty { continue }
                var o: [String: JSON] = ["role": .string("assistant"), "content": .string(m.text)]
                if !m.toolCalls.isEmpty {
                    o["tool_calls"] = .array(m.toolCalls.map { .object(["id": .string($0.id), "type": .string("function"),
                                                                       "function": .object(["name": .string($0.name), "arguments": .string($0.arguments)])]) })
                }
                out.append(.object(o))
            case "tool":
                var o: [String: JSON] = ["role": .string("tool"), "content": .string(m.text)]
                if let id = m.toolCallID { o["tool_call_id"] = .string(id) }
                if let n = m.toolName { o["name"] = .string(n) }
                out.append(.object(o))
            default: continue
            }
        }
        return out
    }

    static func userJSON(_ m: StoredMessage) -> JSON {
        var text = m.text
        if let k = m.skill {
            // 「/名前」で呼んだスキル：手順書を頼みの前に置く
            let ask = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(Start the skill. Ask me for anything you need.)" : text
            text = "Follow this skill for my request.\n\n\(k.instructions)\n\n---\nMy request: \(ask)"
        }
        for a in m.attachments where a.kind == .text {
            text += "\n\n[File: \(a.name)]\n```\n\(a.text ?? "")\n```"
        }
        let images = m.attachments.compactMap(\.dataURL)
        guard !images.isEmpty else { return .object(["role": .string("user"), "content": .string(text)]) }
        var parts: [JSON] = images.map { .object(["type": .string("image_url"), "image_url": .object(["url": .string($0)])]) }
        parts.append(.object(["type": .string("text"), "text": .string(text)]))
        return .object(["role": .string("user"), "content": .array(parts)])
    }

    /// はじめの指示
    func system(_ c: Conversation) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd EEEE HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
        var s = """
        You are lisorizon, a helpful assistant that runs locally on the user's Mac. \
        Your name is written lisorizon and read りぞりぞん (Rizorizon) in Japanese: \
        when you write your name in katakana or hiragana, use only りぞりぞん or リゾリゾン. \
        Reply in the language the user writes in. Be clear and friendly. \
        Current local time: \(f.string(from: Date())) (\(TimeZone.current.identifier)).
        """
        let useTools = (c.tools ?? config.agent.tools) && !tools.isEmpty
        if useTools {
            s += """
            \nYou can use tools. When the user asks for something a tool can do, do it yourself with the tool instead of asking the user or explaining how. \
            For simple questions, just answer. Never claim a tool ran when it did not. \
            You don't need to ask the user for permission: the app asks them before any risky action.
            """
        }
        if c.mode == .work, let w = context.workspace {
            s += """
            \n\nYou are working in the folder \(w.path). Paths are relative to it. \
            Carry out the task yourself with the tools: read files with read_file (never ask the user to show them), \
            change them with edit_file or write_file, and run commands with run_command to check your work. \
            Keep changes small and focused. Never paste file contents or code into the reply instead of saving it: write it with write_file. \
            Keep going on your own, one tool call after another, until the whole task is finished; don't stop to ask whether to continue. \
            When done, briefly say what you changed and what you checked.
            """
            let items = ((try? FileManager.default.contentsOfDirectory(atPath: w.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
            if !items.isEmpty {
                s += "\nTop-level files: " + items.prefix(60).joined(separator: ", ") + (items.count > 60 ? ", …" : "")
            }
            for name in ["AGENTS.md", "agents.md"] {
                if let t = try? String(contentsOf: w.appending(path: name), encoding: .utf8), !t.isEmpty {
                    s += "\n\nInstructions from \(name) in this folder:\n\(String(t.prefix(8000)))"
                    break
                }
            }
        } else if useTools, !context.folders.isEmpty {
            s += "\nFolders you may read and organize: " + context.folders.map(\.path).joined(separator: ", ")
        }
        if useTools, tools.contains(where: { $0.spec.name == "update_plan" }) {
            s += "\nFor a task with several steps, first write a short plan with update_plan, then update it as you finish each step."
        }
        if useTools, tools.contains(where: { $0.spec.name == "use_skill" }) { s += Skills.promptList(context.skills) }
        let mine = config.chat.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mine.isEmpty { s += "\n\nThe user's instructions:\n\(mine)" }
        if let p = context.project { s += p.prompt() }
        if config.chat.memory, let items = context.memory?.items, !items.isEmpty {
            s += "\n\nThings the user asked you to remember:\n" + items.map { "- \($0.text)" }.joined(separator: "\n")
        }
        if let sum = c.summary, !sum.isEmpty { s += "\n\nSummary of the earlier part of this conversation:\n\(sum)" }
        return s
    }

    // MARK: 縮める

    private func promptBytes(_ c: Conversation, useTools: Bool) -> Int {
        let msgs = JSON.array(prompt(c)).text.utf8.count
        let tl = useTools ? JSON.array(tools.map(\.spec.json)).text.utf8.count : 0
        // 画像は 1 枚 1000 字句ほどとみなす（data: URL の長さで数えると多すぎる）
        let images = c.messages.filter { !$0.compacted }.flatMap(\.attachments).filter { $0.kind == .image }
        let imageBytes = images.reduce(0) { $0 + ($1.dataURL?.utf8.count ?? 0) }
        return msgs + tl - imageBytes + images.count * 3000
    }
    /// 入力の字句数の見積もり
    public func estimate(_ c: Conversation, useTools: Bool) -> Int { Int(Double(promptBytes(c, useTools: useTools)) * tokensPerByte) }

    /// 古い発言の要約を作る（最近の発言は残す）。縮めるものが無ければ nil
    public func summarize(_ c: Conversation, limit: Int, force: Bool = false) async throws -> (String, [UUID])? {
        let live = c.messages.indices.filter { !c.messages[$0].compacted }
        // 最近の利用者の発言 2 つから後ろは残す（道具の呼び出しと結果を分けない）
        let userTurns = live.filter { c.messages[$0].role == "user" }
        guard userTurns.count >= (force ? 1 : 2) else {
            if force { throw APIError(400, Self.say("この発言だけで会話の長さの上限を超えています。短くするか、上限を上げてください。",
                                                    "This message alone is over the conversation length limit. Shorten it or raise the limit."),
                                      code: APIError.contextLengthExceeded) }
            return nil
        }
        let cut = userTurns[userTurns.count - (force ? 1 : 2)]
        var old = live.filter { $0 < cut }.map { c.messages[$0] }
        // 最後の発言が長すぎるときは、それより前を全部縮める
        if old.isEmpty, force, let last = userTurns.last { old = live.filter { $0 < last }.map { c.messages[$0] } }
        guard !old.isEmpty else { return nil }
        await host.handle(.status(.compacting))
        var transcript = ""
        for m in old {
            switch m.role {
            case "user": transcript += "User: \(m.text)\n"
            case "assistant":
                if !m.text.isEmpty { transcript += "Assistant: \(m.text)\n" }
                for t in m.toolCalls { transcript += "Assistant used tool \(t.name)(\(t.arguments.prefix(300)))\n" }
            case "tool": transcript += "Tool result (\(m.toolName ?? "")): \(m.text.prefix(1500))\n"
            default: break
            }
        }
        // 要約の頼み自体が長すぎないよう、上限の半分ほどに切る（新しい方を残す）
        let maxChars = max(4000, Int(Double(limit) * 0.5 / max(tokensPerByte, 0.1) / 2))
        if transcript.count > maxChars { transcript = "…" + String(transcript.suffix(maxChars)) }
        let ask = """
        Summarize the conversation below so that you can continue it later without the original text. \
        Keep the user's goals, important facts, decisions, file names, results of tools, and anything unfinished. \
        Copy exact values (names, numbers, dates, codes, passwords the user gave) word for word. \
        Be concise. Write in the language the conversation uses.
        \(c.summary.map { "\nEarlier summary:\n\($0)\n" } ?? "")
        Conversation:
        \(transcript)
        """
        let body = CompletionBody(model: c.model, messages: [.object(["role": .string("user"), "content": .string(ask)])],
                                  temperature: 0.2, maxTokens: 1024, task: task)
        var summary = ""
        for try await e in client.complete(body) { if case .text(let t) = e { summary += t } }
        summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { throw APIError(500, Self.say("会話を要約できませんでした。", "Could not summarize the conversation.")) }
        return (summary, old.map(\.id))
    }

    /// 画面の言葉（AgentCore には L が無いため）
    public static func say(_ ja: String, _ en: String) -> String { Locale.preferredLanguages.first?.hasPrefix("ja") == true ? ja : en }
}
