import AgentCore
import Foundation
import ServerCore

/// 引数の読み取り
struct Options {
    var command = ""
    var rest: [String] = []
    var model: String?
    var profile: String?
    var approval: ApprovalMode?
    var tools: Bool?
    var work = false
    var json = false
    var dir: String?
    var resume: String?

    static func parse(_ args: [String]) throws -> Options {
        var o = Options(), i = 0
        func value(_ flag: String) throws -> String {
            i += 1
            guard i < args.count else { throw CLIError(L("\(flag) のあとに値がいります。", "\(flag) needs a value."), code: 2) }
            return args[i]
        }
        var words: [String] = []
        while i < args.count {
            let a = args[i]
            switch a {
            case "-m", "--model": o.model = try value(a)
            case "-p", "--profile": o.profile = try value(a)
            case "--approval", "-a":
                let v = try value(a)
                guard let m = ApprovalMode(rawValue: v) else { throw CLIError(L("--approval は ask・auto-edit・full-auto のどれかです。", "--approval must be ask, auto-edit or full-auto."), code: 2) }
                o.approval = m
            case "--full-auto": o.approval = .fullAuto
            case "--no-tools": o.tools = false
            case "--tools": o.tools = true
            case "-w", "--work": o.work = true
            case "--json": o.json = true
            case "-C", "--cd": o.dir = try value(a)
            case "-r", "--resume": o.resume = try value(a)
            case "--": words += args[(i + 1)...]; i = args.count; continue
            default: words.append(a)
            }
            i += 1
        }
        let commands = ["chat", "agent", "exec", "resume", "history", "models", "status", "serve", "config", "memory", "help", "version"]
        if let first = words.first, commands.contains(first) { o.command = first; o.rest = Array(words.dropFirst()) }
        else if words.first == "--help" || words.first == "-h" { o.command = "help" }
        else if words.first == "--version" || words.first == "-v" { o.command = "version" }
        else if words.isEmpty { o.command = "chat" }
        else { o.command = "exec"; o.rest = words }
        return o
    }
}

@main struct CLI {
    static func main() async {
        // print と端末への直接の書き出しの順番をそろえる
        setvbuf(stdout, nil, _IOLBF, 0)
        Interrupt.install()
        if let c = ConfigFile.load() { CLILanguage.shared.code = c.cli.language }
        do {
            let o = try Options.parse(Array(CommandLine.arguments.dropFirst()))
            try await run(o)
            exit(0)
        } catch let e as CLIError {
            Terminal.err(Terminal.red(L("エラー：", "error: ")) + e.description); exit(e.code)
        } catch let e as APIError {
            Terminal.err(Terminal.red(L("エラー：", "error: ")) + e.message); exit(1)
        } catch let e as ConfigError {
            Terminal.err(Terminal.red(L("エラー：", "error: ")) + e.description); exit(2)
        } catch {
            Terminal.err(Terminal.red(L("エラー：", "error: ")) + "\(error.localizedDescription)"); exit(1)
        }
    }

    /// 設定に、プロファイルと引数を重ねる
    static func config(_ o: Options) throws -> AppConfig {
        var c = ConfigFile.load() ?? AppConfig()
        if let name = o.profile {
            guard let p = c.profiles[name] else { throw CLIError(L("プロファイル「\(name)」がありません。", "No profile named \(name)."), code: 2) }
            if let t = p.temperature { c.chat.temperature = t }
            if let a = p.approval { c.agent.approval = a }
            if let i = p.instructions { c.chat.instructions = i }
            if let t = p.tools { c.agent.tools = t }
            if let m = p.model { c.chat.model = m }
        }
        if let a = o.approval { c.agent.approval = a }
        if let t = o.tools { c.agent.tools = t }
        return c.normalized
    }

    static func run(_ o: Options) async throws {
        switch o.command {
        case "help": outln(help)
        case "version": outln("lisorizon \(version)")
        case "chat": try await chat(o, mode: o.work ? .work : .chat)
        case "agent": try await chat(o, mode: .work)
        case "exec": try await exec(o)
        case "resume": try await resume(o)
        case "history": history(o.rest.joined(separator: " "))
        case "models": try await models(o)
        case "status": try await status(o)
        case "serve": try await serve()
        case "config": try configCommand(o)
        case "memory": try memoryCommand(o)
        default: throw CLIError(help, code: 2)
        }
    }

    static var version: String {
        // アプリの中にあれば、アプリの版
        // /usr/local/bin のリンクから動かしても、本物の場所を見る（arguments[0] は名前だけのことがある）
        let me = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        let plist = me.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Info.plist")
        return (NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String) ?? "dev"
    }

    static func workspace(_ o: Options) throws -> String {
        let path = o.dir.map { ($0 as NSString).expandingTildeInPath } ?? FileManager.default.currentDirectoryPath
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { throw CLIError(L("フォルダがありません：\(path)", "No such folder: \(path)"), code: 2) }
        // 家のフォルダ全体や / を作業フォルダにしない
        guard ![FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path, "/"].contains(url.path) else {
            throw CLIError(L("家のフォルダ全体や / は作業フォルダにできません。プロジェクトのフォルダに移ってから使ってください。",
                             "Your whole home folder or / can't be the work folder. cd into a project folder first."), code: 2)
        }
        return url.path
    }

    // MARK: 会話

    static func chat(_ o: Options, mode: ConversationMode, resume existing: Conversation? = nil) async throws {
        let cfg = try config(o)
        let client = try await Connection.connect(cfg, launch: cfg.cli.launchApp)
        var conv = existing ?? Conversation(mode: mode)
        if existing == nil, mode == .work { conv.workspace = try workspace(o) }
        let profileModel = o.profile.flatMap { cfg.profiles[$0]?.model }
        conv.model = try await Connection.model(client, wanted: o.model ?? (existing == nil ? profileModel : conv.model))
        if o.tools != nil { conv.tools = o.tools }
        if o.approval != nil { conv.approval = o.approval }
        let session = Session(config: cfg, client: client, conversation: conv, interactive: true)
        let first = o.rest.isEmpty ? nil : o.rest.joined(separator: " ")
        // 端末でなければ（パイプなど）、ふつうに 1 行ずつ読む
        guard Terminal.color, Terminal.interactive else {
            banner(session)
            return try await plainLoop(o, session, first: first)
        }
        let actions = Screen.start(view(session))
        defer { Screen.stop() }
        banner(session)
        try await screenLoop(o, session, actions, first: first)
    }

    static func view(_ s: Session) -> Screen.View {
        Screen.View(work: s.conversation.mode == .work, approval: (s.conversation.approval ?? s.config.agent.approval).rawValue)
    }

    /// 入力欄をいつも下に出しておく会話
    static func screenLoop(_ o: Options, _ s: Session, _ actions: AsyncStream<Screen.Action>, first: String?) async throws {
        var first = first
        var it = actions.makeAsyncIterator()
        while true {
            Screen.setView(view(s))
            let action: Screen.Action
            if let t = first ?? Screen.popQueued() { first = nil; action = .submit(t) }
            else if let a = await it.next() { action = a }
            else { return }
            switch action {
            case .quit: return
            case .toggle:
                toggleMode(o, s)
                // 切り替えられなかったときも、表示を本当のモードに戻す
                Screen.setView(view(s))
            case .submit(let text):
                Screen.echo(text)
                // 「/名前」はスキル（同じ名前のコマンドより先）
                if text.hasPrefix("/"), Skills.invoked(text, s.context.skills) == nil {
                    do { if try await slash(text, s) { return } }
                    catch let e as CLIError { Terminal.err(Terminal.red(L("エラー：", "error: ")) + e.description) }
                    catch let e as APIError { Terminal.err(Terminal.red(L("エラー：", "error: ")) + e.message) }
                    catch { Terminal.err(Terminal.red(L("エラー：", "error: ")) + error.localizedDescription) }
                } else {
                    let t0 = Date()
                    if await send(s, StoredMessage(role: "user", text: text)) == false { Screen.done(since: t0) }
                }
            }
        }
    }

    /// 端末でないとき：「♪」を出して 1 行ずつ読む
    static func plainLoop(_ o: Options, _ s: Session, first: String?) async throws {
        if let first { await send(s, StoredMessage(role: "user", text: first)) }
        while true {
            Terminal.out(s.conversation.mode == .work ? "work ♪  " : "♪  ")
            guard let line = readLine() else { return }
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            if text.hasPrefix("/"), Skills.invoked(text, s.context.skills) == nil {
                if try await slash(text, s) { return }
            } else {
                await send(s, StoredMessage(role: "user", text: text))
            }
        }
    }

    /// 送って答えを待つ。止めたら true
    @discardableResult
    static func send(_ s: Session, _ m: StoredMessage) async -> Bool {
        await suggestModel(s, m)
        do { return try await s.send(m) }
        catch let e as APIError { Terminal.err(Terminal.red(L("エラー：", "error: ")) + e.message) }
        catch { Terminal.err(Terminal.red(L("エラー：", "error: ")) + error.localizedDescription) }
        return false
    }

    /// 頼みに合うモデルがほかにあれば、送る前に切り替えるか選んでもらう
    static func suggestModel(_ s: Session, _ m: StoredMessage) async {
        guard s.config.cli.suggestModel, !s.suggestOff, Screen.active, m.role == "user" else { return }
        let work = s.conversation.mode == .work
        let hasImage = m.attachments.contains { $0.kind == .image }
        guard let need = ModelSuggest.need(m.text, work: work, hasImage: hasImage),
              let st = try? await s.client.get("/api/v1/status"), case .array(let list)? = st["models"] else { return }
        let models = list.compactMap(ModelSuggest.Installed.init(status:))
        let current = s.conversation.model ?? ""
        guard let (pick, why) = ModelSuggest.suggest(need, work: work, current: current, models: models), !s.declinedModels.contains(pick) else { return }
        Terminal.out(Terminal.sky("◆") + "  " + Terminal.bold(Terminal.gold(L("この頼みには \(pick) のほうがよいと思います", "\(pick) would suit this request better"))) + "\n   "
            + Terminal.gray(why) + "\n   " + Terminal.gray(L("いま：\(current) · 切り替えますか？", "now: \(current) · switch?")) + "\n")
        switch await Screen.choose([L("はい、\(pick) に切り替えて送る", "Yes, switch to \(pick) and send"),
                                    L("いいえ、\(current) のまま送る", "No, send with \(current)"),
                                    L("この会話ではもう聞かない", "Don't ask again in this conversation")]) {
        case 0?:
            s.conversation.model = pick
            Terminal.note(L("モデル：", "model: ") + pick)
        case 2?: s.suggestOff = true
        default: s.declinedModels.insert(pick)
        }
        Terminal.out("\n")
    }

    /// shift+tab：会話モードと作業モードを入れかえる
    static func toggleMode(_ o: Options, _ s: Session) {
        if s.conversation.mode == .work {
            s.conversation.mode = .chat
            return
        }
        if s.conversation.workspace == nil {
            do { s.conversation.workspace = try workspace(o) }
            catch let e as CLIError { Terminal.note(e.description); return }
            catch { Terminal.note(error.localizedDescription); return }
        }
        s.conversation.mode = .work
        Terminal.note(L("作業フォルダ：", "work folder: ") + ((s.conversation.workspace ?? "") as NSString).abbreviatingWithTildeInPath)
    }

    /// ドット絵の鈴（上下 2 マスを 1 文字にする）。. = 空き、A = 青、W = 光、L = 薄い青
    static let bell = [".....AA.....", "...AAAAAA...", "..AAAAAAAA..", "..AAWAAAAA..", "..AAAAAAAA..", ".AAAAAAAAAA.", "AAAAAAAAAAAA", ".....LL....."]

    static func bellLines() -> [String] {
        func rgb(_ c: Character) -> (Int, Int, Int)? {
            switch c {
            case "A": (77, 159, 255)
            case "W": (255, 255, 255)
            case "L": (185, 218, 255)
            default: nil
            }
        }
        return (0..<4).map { r in
            let top = Array(bell[r * 2]), bot = Array(bell[r * 2 + 1])
            var line = ""
            for i in 0..<top.count {
                let t = rgb(top[i]), b = rgb(bot[i])
                guard Terminal.color else {
                    line += t == nil ? (b == nil ? " " : "▄") : (b == nil ? "▀" : "█")
                    continue
                }
                switch (t, b) {
                case (nil, nil): line += " "
                case (let t?, nil): line += "\u{1B}[38;2;\(t.0);\(t.1);\(t.2)m▀\u{1B}[0m"
                case (nil, let b?): line += "\u{1B}[38;2;\(b.0);\(b.1);\(b.2)m▄\u{1B}[0m"
                case (let t?, let b?) where t == b: line += "\u{1B}[38;2;\(t.0);\(t.1);\(t.2)m█\u{1B}[0m"
                case (let t?, let b?): line += "\u{1B}[38;2;\(t.0);\(t.1);\(t.2);48;2;\(b.0);\(b.1);\(b.2)m▀\u{1B}[0m"
                }
            }
            return line
        }
    }

    /// 起動の画面：左にドット絵の鈴、右に名前と読み・モデルとモード・フォルダ（Windows 版と同じ）
    static func banner(_ s: Session) {
        let c = s.conversation
        let mode = c.mode == .work ? L("作業モード", "work mode") : L("会話モード", "chat mode")
        let folder = c.workspace ?? FileManager.default.currentDirectoryPath
        let info = [
            "",
            Terminal.bold(Terminal.gold("lisorizon")) + " " + Terminal.gray("v\(version)") + "  " + Terminal.pink("りぞりぞん"),
            Terminal.sky(c.model ?? "?") + Terminal.gray(" · ") + Terminal.gold(mode),
            Terminal.gray((folder as NSString).abbreviatingWithTildeInPath),
        ]
        Terminal.err("")
        for (b, i) in zip(bellLines(), info) { Terminal.err("  " + b + "   " + i) }
        Terminal.err("")
    }

    /// スラッシュコマンド。終わるなら true
    static func slash(_ text: String, _ s: Session) async throws -> Bool {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        switch parts[0] {
        case "/quit", "/exit", "/q": return true
        case "/help": outln(alignHelp(slashHelp))
        case "/new":
            s.conversation = Conversation(mode: s.conversation.mode, model: s.conversation.model, workspace: s.conversation.workspace)
            s.allowed = []
            Terminal.note(L("新しい会話にしました。", "Started a new conversation."))
        case "/model":
            if arg.isEmpty { Terminal.note(s.conversation.model ?? "?") } else { s.conversation.model = arg; Terminal.note(L("モデル：", "model: ") + arg) }
        case "/models": try await listModels(s.client, json: false)
        case "/approval":
            guard let m = ApprovalMode(rawValue: arg) else { Terminal.note("ask | auto-edit | full-auto"); break }
            s.conversation.approval = m; Terminal.note(L("許す範囲：", "approval: ") + m.rawValue)
        case "/lang":
            guard ["ja", "en", "auto"].contains(arg) else {
                Terminal.note(L("/lang ja（日本語）・/lang en（英語）・/lang auto（Mac に合わせる）", "/lang ja (Japanese) · /lang en (English) · /lang auto (follow the Mac)"))
                break
            }
            CLILanguage.shared.code = arg
            s.config.cli.language = arg
            var c = ConfigFile.load() ?? AppConfig()
            c.cli.language = arg
            do { try ConfigFile.save(c) } catch { Terminal.err(error.localizedDescription) }
            Terminal.note(arg == "ja" ? "日本語にしました。" : arg == "en" ? "Switched to English." : L("Mac の言語に合わせます。", "Following the Mac language."))
        case "/suggest":
            guard ["on", "off"].contains(arg) else { Terminal.note(L("/suggest on（モデルをすすめる）・/suggest off（すすめない）", "/suggest on · /suggest off")); break }
            s.config.cli.suggestModel = arg == "on"
            s.suggestOff = false
            var c = ConfigFile.load() ?? AppConfig()
            c.cli.suggestModel = arg == "on"
            do { try ConfigFile.save(c) } catch { Terminal.err(error.localizedDescription) }
            Terminal.note(arg == "on" ? L("頼みに合うモデルをすすめます。", "Will suggest a better-suited model.") : L("モデルをすすめるのをやめました。", "Stopped suggesting models."))
        case "/tools":
            s.conversation.tools = arg != "off"
            Terminal.note(L("道具：", "tools: ") + (arg == "off" ? "off" : "on"))
        case "/compact": try await s.compact()
        case "/review":
            guard s.conversation.mode == .work, let w = s.conversation.workspace else { Terminal.note(L("/review は作業モード（lisorizon agent）で使えます。", "/review works in work mode (lisorizon agent).")); break }
            await send(s, await Review.message(workspace: URL(fileURLWithPath: w), focus: arg))
        case "/status": try await status(Options())
        case "/history": history(arg)
        case "/resume":
            guard let c = ConversationStore().find(arg) else { Terminal.note(L("見つかりません。/history で一覧を見てください。", "Not found. See /history.")); break }
            s.conversation = c; s.allowed = []
            Terminal.note(L("再開：", "resumed: ") + c.title)
        case "/skills":
            let list = s.context.skills
            if list.isEmpty { Terminal.note(L("スキルはまだありません。アプリの設定の「スキル」で足せます。", "No skills yet. Add them in the app's Settings → Skills.")) }
            for k in list { Terminal.err(Terminal.accent("/" + k.name) + "  " + Terminal.gray(k.description)) }
        case "/export":
            guard !s.conversation.messages.isEmpty else { Terminal.note(L("まだ会話がありません。", "Nothing to export yet.")); break }
            let name = arg.isEmpty ? String((s.conversation.title.isEmpty ? "conversation" : s.conversation.title).map { "/:\\".contains($0) ? "-" : $0 }.prefix(80)) + ".md" : arg
            let url = URL(fileURLWithPath: (name as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            try Data(s.conversation.markdown().utf8).write(to: url, options: .atomic)
            Terminal.note(L("書き出しました：", "Exported: ") + url.path)
        case "/memory": try memoryCommand(Options(rest: arg.isEmpty ? [] : arg.split(separator: " ").map(String.init)))
        case "/attach":
            let url = URL(fileURLWithPath: (arg as NSString).expandingTildeInPath)
            let a = try Attachments.load(url)
            let q = Screen.active ? await Screen.ask(L("この添付について聞くこと（Enter で送る）", "What to ask about it (Enter to send)"))
                : Terminal.ask(L("この添付について聞くこと：", "What to ask about it:"))
            guard let q, !q.isEmpty else { break }
            await send(s, StoredMessage(role: "user", text: q, attachments: [a]))
        default: Terminal.note(L("知らないコマンドです。/help を見てください。", "Unknown command. See /help."))
        }
        return false
    }

    /// 1 回だけ頼む（標準入力からも読める）
    static func exec(_ o: Options) async throws {
        let cfg = try config(o)
        var prompt = o.rest.joined(separator: " ")
        if prompt == "-" || (prompt.isEmpty && !Terminal.interactive) {
            prompt = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        } else if !Terminal.interactive {
            // パイプで渡された文は、頼みに添える
            let piped = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            if !piped.isEmpty { prompt += "\n\n```\n\(piped)\n```" }
        }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CLIError(L("頼むことを書いてください。", "Write what to ask."), code: 2) }
        let client = try await Connection.connect(cfg, launch: cfg.cli.launchApp)
        var conv = Conversation(mode: o.work ? .work : .chat)
        if o.work { conv.workspace = try workspace(o) }
        conv.model = try await Connection.model(client, wanted: o.model ?? o.profile.flatMap { cfg.profiles[$0]?.model })
        if o.tools != nil { conv.tools = o.tools }
        let session = Session(config: cfg, client: client, conversation: conv, interactive: Terminal.hasTTY, quiet: o.json)
        try await session.send(StoredMessage(role: "user", text: prompt))
        let answer = session.conversation.messages.last { $0.role == "assistant" && !$0.text.isEmpty }?.text ?? ""
        if o.json {
            let uses: [JSON] = session.conversation.messages.compactMap { m in
                m.toolUse.map { .object(["tool": .string(m.toolName ?? ""), "summary": .string($0.summary), "status": .string($0.status.rawValue)]) }
            }
            outln(JSON.object(["conversation": .string(session.conversation.id.uuidString), "model": .string(session.conversation.model ?? ""),
                               "text": .string(answer), "tools": .array(uses)]).text)
        } else if Terminal.color { Terminal.out("\n") }
        else if !answer.hasSuffix("\n") { Terminal.out("\n") }
    }

    static func resume(_ o: Options) async throws {
        let store = ConversationStore()
        guard let id = o.rest.first else { history(""); Terminal.note(L("lisorizon resume <番号の頭> で再開します。", "Run lisorizon resume <id prefix> to resume.")); return }
        guard let c = store.find(id) else { throw CLIError(L("会話が見つからないか、ひとつに決まりません：\(id)", "No single conversation matches: \(id)"), code: 2) }
        for m in c.messages.filter({ !$0.compacted && $0.role != "tool" }).suffix(6) where !m.text.isEmpty {
            Terminal.err((m.role == "user" ? Terminal.accent("♪ ") : Terminal.accent("❀ ")) + String(m.text.prefix(500)))
        }
        try await chat(o, mode: c.mode, resume: c)
    }

    static func history(_ query: String) {
        let list = ConversationStore().list(query: query)
        if list.isEmpty { Terminal.note(L("保存した会話はありません。", "No saved conversations.")); return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        for h in list.prefix(50) {
            outln("\(h.id.uuidString.prefix(8).lowercased())  \(f.string(from: h.updated))  \(h.mode == .work ? "work" : "chat")  \(h.title)")
        }
    }

    // MARK: モデル・様子

    static func models(_ o: Options) async throws {
        let cfg = try config(o)
        let client = try await Connection.connect(cfg, launch: cfg.cli.launchApp)
        let sub = o.rest.first ?? "list"
        let name = o.rest.dropFirst().first
        switch sub {
        case "list", "ls": try await listModels(client, json: o.json)
        case "load":
            guard let name else { throw CLIError("lisorizon models load <name>", code: 2) }
            Terminal.note(L("読み込んでいます…", "Loading…"))
            _ = try await client.post("/api/v1/models/load", .object(["model": .string(name)]))
            Terminal.note(L("読み込みました：", "Loaded: ") + name)
        case "unload":
            _ = try await client.post("/api/v1/models/unload", name.map { .object(["model": .string($0)]) } ?? .object([:]))
            Terminal.note(L("降ろしました。", "Unloaded."))
        case "pull", "download":
            guard let name else { throw CLIError("lisorizon models pull <author/name>", code: 2) }
            _ = try await client.post("/api/v1/models/pull", .object(["model": .string(name)]))
            while true {
                try await Task.sleep(for: .seconds(1))
                let d = try await client.get("/api/v1/status")["download"]
                if let e = d?["error"]?.string { throw CLIError(e) }
                if case .double(let p)? = d?["progress"] { Terminal.out("\r" + L("ダウンロード中 ", "Downloading ") + "\(Int(p * 100))%   ") }
                if d?["done"] == .bool(true) || d == .null { Terminal.out("\n"); break }
            }
            Terminal.note(L("できました。lisorizon models load で読み込めます。", "Done. Load it with lisorizon models load."))
        default: throw CLIError("lisorizon models [list|load <name>|unload [name]|pull <author/name>]", code: 2)
        }
    }

    static func listModels(_ client: APIClient, json: Bool) async throws {
        let s = try await client.get("/api/v1/status")
        if json { outln(s.text); return }
        guard case .array(let models)? = s["models"], !models.isEmpty else {
            Terminal.note(L("モデルがありません。lisorizon models pull mlx-community/Qwen3-4B-4bit などで取れます。", "No models. Try lisorizon models pull mlx-community/Qwen3-4B-4bit."))
            return
        }
        for m in models {
            let state = m["state"]?.string ?? ""
            let mark = state == "not_loaded" ? "  " : Terminal.green("● ")
            var size = ""
            switch m["size_gb"] {
            case .double(let g)?: size = String(format: "%5.1f GB", g)
            case .int(let g)?: size = String(format: "%5.1f GB", Double(g))
            default: break
            }
            var ctx = ""
            if case .int(let c)? = m["context"]?["chat"], case .int(let w)? = m["context"]?["work"] { ctx = Terminal.dim("  ctx \(c / 1024)k/\(w / 1024)k") }
            let fits = m["fits"] == .bool(false) ? Terminal.yellow(L("  大きすぎ", "  too large")) : ""
            outln("\(mark)\(m["id"]?.string ?? "")  \(Terminal.dim(size))\(ctx)\(fits)")
        }
    }

    static func status(_ o: Options) async throws {
        let cfg = try config(o)
        let client = try await Connection.connect(cfg, launch: false)
        let s = try await client.get("/api/v1/status")
        if o.json { outln(s.text); return }
        let p = s["protection"]
        let state = p?["state"]?.string ?? "?"
        let label = state == "paused" ? Terminal.red(L("停止中", "paused")) : state == "slowed" ? Terminal.yellow(L("速さを落としています", "slowed")) : Terminal.green(L("全速", "full speed"))
        var line = L("保護：", "Protection: ") + label
        if case .double(let sp)? = p?["speed"] { line += " (\(Int(sp * 100))%)" }
        if case .double(let c)? = p?["chip_c"] { line += L("  チップ ", "  chip ") + "\(Int(c))℃" }
        if case .double(let w)? = p?["swap_gb"] { line += L("  スワップ ", "  swap ") + String(format: "%.1f GB", w) }
        outln(line)
        if case .array(let r)? = p?["reasons"], !r.isEmpty { outln(Terminal.dim("  " + r.compactMap(\.string).joined(separator: ", "))) }
        if case .array(let models)? = s["models"] {
            let loaded = models.filter { $0["state"]?.string != "not_loaded" }
            outln(L("読み込み済み：", "Loaded: ") + (loaded.isEmpty ? "-" : loaded.compactMap { $0["id"]?.string }.joined(separator: ", ")))
        }
        if case .int(let w)? = s["waiting"], w > 0 { outln(L("順番待ち：", "Waiting: ") + "\(w)") }
        outln("API: \(client.base)/v1  (lisorizon-MLX \(s["version"]?.string ?? "?"))")
    }

    static func serve() async throws {
        let cfg = ConfigFile.load() ?? AppConfig()
        let client = try await Connection.connect(cfg, launch: true)
        outln(L("API が動いています：", "API is running: ") + "\(client.base)/v1")
    }

    // MARK: 設定

    static func configCommand(_ o: Options) throws {
        var c = ConfigFile.load() ?? AppConfig()
        switch o.rest.first ?? "list" {
        case "list", "show": outln(try ConfigFile.get(c, "").pretty)
        case "path": outln(Paths.config.path)
        case "get":
            guard o.rest.count == 2 else { throw CLIError("lisorizon config get <key>", code: 2) }
            let v = try ConfigFile.get(c, o.rest[1])
            outln(v.string ?? v.pretty)
        case "set":
            guard o.rest.count >= 3 else { throw CLIError("lisorizon config set <key> <value>", code: 2) }
            c = try ConfigFile.set(c, o.rest[1], o.rest[2...].joined(separator: " "))
            try ConfigFile.save(c)
            let v = try ConfigFile.get(c, o.rest[1])
            Terminal.note("\(o.rest[1]) = \(v.string ?? v.text)")
        case "reset":
            let sections = o.rest.count > 1 ? [o.rest[1]] : AppConfig.sections
            for s in sections {
                guard AppConfig.sections.contains(s) else { throw CLIError(L("項目のまとまりは：", "Sections: ") + AppConfig.sections.joined(separator: ", "), code: 2) }
                c.reset(s)
            }
            try ConfigFile.save(c)
            Terminal.note(L("おすすめの設定に戻しました：", "Restored recommended settings: ") + sections.joined(separator: ", "))
        case "edit":
            if ConfigFile.load() == nil { try ConfigFile.save(c) }
            let editor = ProcessInfo.processInfo.environment["EDITOR"] ?? "vi"
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-c", "\(editor) \"$0\"", Paths.config.path]
            try p.run(); p.waitUntilExit()
            guard ConfigFile.load() != nil else { throw CLIError(L("設定のファイルが読めません。書き方を確かめてください。", "The settings file can't be read. Check its syntax.")) }
        default: throw CLIError("lisorizon config [list|get <key>|set <key> <value>|reset [section]|path|edit]", code: 2)
        }
    }

    static func memoryCommand(_ o: Options) throws {
        let m = MemoryStore()
        switch o.rest.first ?? "list" {
        case "list":
            let items = m.items
            if items.isEmpty { Terminal.note(L("覚えていることはありません。", "Nothing saved.")) }
            for i in items { outln("\(i.id.uuidString.prefix(8).lowercased())  \(i.text)") }
        case "add":
            try m.add(o.rest.dropFirst().joined(separator: " "))
        case "forget", "rm":
            guard let p = o.rest.dropFirst().first?.lowercased(), let i = m.items.first(where: { $0.id.uuidString.lowercased().hasPrefix(p) }) else { throw CLIError("lisorizon memory forget <id>", code: 2) }
            try m.remove(i.id)
        case "clear": try m.removeAll()
        default: throw CLIError("lisorizon memory [list|add <text>|forget <id>|clear]", code: 2)
        }
    }

    // MARK: 説明

    static var help: String {
        L("""
        lisorizon — Mac を守りながら、この Mac で AI を使う（lisorizon-MLX の CLI）

        使い方:
          lisorizon                        端末で会話する
          lisorizon "質問"                  1 回だけ聞く（exec と同じ）
          lisorizon agent                  いまのフォルダで作業する（ファイル・コマンド）
          lisorizon exec [--work] "頼み"    1 回だけ頼む。"-" で標準入力から読む
          lisorizon resume [id]            保存した会話を再開する（id なしで一覧）
          lisorizon history [言葉]          保存した会話の一覧
          lisorizon models [list|load 名前|unload [名前]|pull 作者/名前]
          lisorizon status                 保護とモデルの様子
          lisorizon serve                  アプリの API を始める（動いていなければ窓なしで起こす）
          lisorizon config [list|get|set|reset|path|edit]
          lisorizon memory [list|add|forget|clear]

        オプション:
          -m, --model 名前                  使うモデル
          -p, --profile 名前                設定のプロファイル（config の profiles）
          -a, --approval ask|auto-edit|full-auto   許す範囲（--full-auto も同じ）
          -w, --work                       作業モード（exec・chat で）
          -C, --cd フォルダ                  作業フォルダ（初めはいまのフォルダ）
          --no-tools                       道具を使わない
          --json                           結果を JSON で出す（exec・models・status）

        AI はアプリ（lisorizon-MLX）の API を通して動くので、Mac の保護・メモリの上限・順番待ちがそのまま効きます。
        設定はアプリと同じファイル（\(Paths.config.path)）です。
        """, """
        lisorizon — run AI on this Mac while protecting it (the lisorizon-MLX CLI)

        Usage:
          lisorizon                        chat in the terminal
          lisorizon "question"             ask once (same as exec)
          lisorizon agent                  work in the current folder (files and commands)
          lisorizon exec [--work] "task"   run one request; "-" reads standard input
          lisorizon resume [id]            resume a saved conversation (lists them without an id)
          lisorizon history [words]        list saved conversations
          lisorizon models [list|load NAME|unload [NAME]|pull AUTHOR/NAME]
          lisorizon status                 protection and model status
          lisorizon serve                  start the app's API (starts the app without a window if needed)
          lisorizon config [list|get|set|reset|path|edit]
          lisorizon memory [list|add|forget|clear]

        Options:
          -m, --model NAME                 model to use
          -p, --profile NAME               settings profile (profiles in the config)
          -a, --approval ask|auto-edit|full-auto   what runs without asking (also --full-auto)
          -w, --work                       work mode (for exec and chat)
          -C, --cd DIR                     work folder (default: the current folder)
          --no-tools                       don't use tools
          --json                           print JSON (exec, models, status)

        The AI runs through the app's API, so Mac protection, memory limits and queueing all apply.
        Settings are shared with the app (\(Paths.config.path)).
        """)
    }

    /// 「コマンド  説明」の説明の頭を、表示の幅でそろえる（全角は 2 マス）
    static func alignHelp(_ text: String) -> String {
        text.components(separatedBy: "\n").map { l in
            guard let r = l.range(of: "  ") else { return l }
            let cmd = String(l[..<r.lowerBound])
            return cmd + String(repeating: " ", count: max(20 - Terminal.cols(cmd), 1)) + l[r.upperBound...].trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }

    static var slashHelp: String {
        L("""
        /new              新しい会話にする
        /model [名前]      モデルを見る・変える
        /models           モデルの一覧
        /approval モード   許す範囲（ask・auto-edit・full-auto）
        /tools on|off     道具を使う・使わない
        /lang ja|en|auto  日本語・英語・Mac に合わせる
        /suggest on|off   頼みに合うモデルをすすめる・すすめない
        /attach ファイル    ファイルを添えて聞く
        /review [注目点]   変更を点検してもらう（作業モード）
        /compact          会話を要約して縮める
        /history [言葉]    保存した会話の一覧
        /resume id        会話を再開する
        /skills           スキルの一覧（「/名前 頼み」で使う）
        /export [ファイル]  会話を Markdown で書き出す
        /memory           覚えていること
        /status           保護とモデルの様子
        /quit             終わる（Ctrl-D でも）
        """, """
        /new              start a new conversation
        /model [NAME]     show or change the model
        /models           list models
        /approval MODE    what runs without asking (ask, auto-edit, full-auto)
        /tools on|off     use tools or not
        /lang ja|en|auto  Japanese, English, or follow the Mac
        /suggest on|off   suggest a better-suited model, or not
        /attach FILE      ask about a file
        /review [FOCUS]   review the changes (work mode)
        /compact          summarize and shorten the conversation
        /history [WORDS]  list saved conversations
        /resume ID        resume a conversation
        /skills           list skills (use one with “/name request”)
        /export [FILE]    export the conversation as Markdown
        /memory           saved memory
        /status           protection and model status
        /quit             quit (or Ctrl-D)
        """)
    }
}

extension JSON {
    /// 読みやすい JSON の文
    var pretty: String {
        guard let d = try? JSONSerialization.data(withJSONObject: any, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]) else { return text }
        return String(decoding: d, as: UTF8.self)
    }
}
