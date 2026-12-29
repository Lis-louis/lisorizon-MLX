import AgentCore
import AppKit
import ProtectionCore
import ServerCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, protection, models, memory, chat, library, agent, skills, schedules, web, api, cli
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: L("一般", "General")
        case .protection: L("保護", "Protection")
        case .models: L("モデル", "Models")
        case .memory: L("メモリ", "Memory")
        case .chat: L("会話", "Chat")
        case .library: L("資料", "Library")
        case .agent: L("エージェント", "Agent")
        case .skills: L("スキル", "Skills")
        case .schedules: L("定期実行", "Schedules")
        case .web: "Web"
        case .api: "API"
        case .cli: "CLI"
        }
    }
    var icon: String {
        switch self {
        case .general: "gearshape"
        case .protection: "shield.lefthalf.filled"
        case .models: "cube.transparent"
        case .memory: "memorychip"
        case .chat: "bubble.left.and.text.bubble.right"
        case .library: "books.vertical"
        case .agent: "wrench.and.screwdriver"
        case .skills: "book.pages"
        case .schedules: "alarm"
        case .web: "globe"
        case .api: "point.3.connected.trianglepath.dotted"
        case .cli: "terminal"
        }
    }
    /// 「おすすめに戻す」で戻す設定のまとまり
    var section: String? { self == .schedules || self == .library ? nil : rawValue }
}

struct SettingsView: View {
    @Bindable var state: AppState
    var body: some View {
        TabView(selection: $state.settingsTab) {
            ForEach(SettingsTab.allCases) { tab in
                page(tab).tabItem { Label(tab.title, systemImage: tab.icon) }.tag(tab)
            }
        }
        .frame(width: 760, height: 600)
        .tint(Look.accent)
    }

    private func page(_ tab: SettingsTab) -> some View {
        VStack(spacing: 0) {
            Form {
                switch tab {
                case .general: GeneralPane(state: state)
                case .protection: ProtectionPane(state: state)
                case .models: ModelsPane(state: state)
                case .memory: MemoryPane(state: state)
                case .chat: ChatPane(state: state)
                case .library: LibraryPane(state: state)
                case .agent: AgentPane(state: state)
                case .skills: SkillsPane(state: state)
                case .schedules: SchedulesPane(state: state)
                case .web: WebPane(state: state)
                case .api: APIPane(state: state)
                case .cli: CLIPane(state: state)
                }
            }.formStyle(.grouped)
            if let s = tab.section {
                HStack {
                    Text(L("初めの設定はおすすめの値です。", "The first settings are the recommended values.")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("おすすめに戻す", "Restore recommended")) { state.config.reset(s) }
                }.padding(.horizontal, 20).padding(.vertical, 10)
            }
        }
    }
}


struct GeneralPane: View {
    @Bindable var state: AppState
    var body: some View {
        Section(L("言葉", "Language")) {
            LanguagePicker(state: state)
            note(L("すぐに変わります。macOS が出す部分（「編集」などのメニューや、ファイルを選ぶ窓）は、次にアプリを開いたときに変わります。",
                   "Changes right away. Parts shown by macOS, such as the Edit menu and file dialogs, change the next time you open the app."))
        }
        Section(L("動かし方", "Running")) {
            Toggle(L("窓を閉じてもメニューバーで動き続ける", "Keep running in the menu bar after closing the window"), isOn: $state.config.general.keepRunning)
            Toggle(L("ログインしたら、窓を出さずに API を始める", "At login, start the API without opening a window"), isOn: $state.config.general.openAtLogin)
            note(L("次のログインから効きます。アプリを別の場所に動かしたら、一度このアプリを開いてください。", "Takes effect from the next login. If you move the app, open it once."))
        }
        Section(L("アップデート", "Updates")) {
            Toggle(state.canUpdateInApp ? L("新しい版を自動で受け取る", "Download new versions automatically") : L("新しい版が出たら知らせる", "Notify me when a new version is available"),
                   isOn: $state.config.general.checkUpdates)
            HStack {
                Text(L("いまの版：\(AppState.version)", "Current version: \(AppState.version)")).foregroundStyle(.secondary)
                Spacer()
                if state.checkingUpdate { ProgressView().controlSize(.small) }
                if let u = state.update { Button(L("\(u.version) を入手…", "Get \(u.version)…")) { state.openRelease(u) } }
                if case .ready(let v) = state.updateStage { Button(L("\(v) に更新する", "Update to \(v)")) { state.updater?.proceed() } }
                Button(L("今すぐ確かめる", "Check Now")) { Task { await state.checkForUpdates(manual: true) } }.disabled(state.checkingUpdate)
            }
            note(state.canUpdateInApp
                ? L("1 日に 1 回 GitHub に問い合わせ、新しい版があれば裏で受け取って知らせます。「更新する」を押すと入れ替えて開き直します（AI が作業をしている間は、終わるまで待ちます）。押さなくても、次にアプリを終了したときに入れ替わります。送るのはアプリの名前と版だけです。",
                    "Once a day, the app checks GitHub, downloads any new version in the background and tells you. Click Update to install it and reopen the app (if the AI is working, it waits until that finishes). Otherwise it is installed the next time you quit the app. Only the app's name and version are sent.")
                : L("1 日に 1 回、GitHub に最新の版を問い合わせます。送るのはアプリの名前と版だけです。自動では入れ替えません。知らせを押すとダウンロードのページが開くので、そこから入れてください。",
                   "Once a day, the app asks GitHub for the latest version. It sends only the app's name and version. Nothing is installed automatically: click the notice to open the download page."))
        }
        Section(L("設定のファイル", "Settings file")) {
            LabeledContent(L("場所", "Location")) { Text(Paths.config.path).font(.caption.monospaced()).textSelection(.enabled) }
            note(L("アプリと CLI（lisorizon）は同じ設定を使います。どちらで変えても、もう一方に効きます。", "The app and the CLI (lisorizon) share these settings. A change in one applies to the other."))
            Button(L("Finder で見る", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Paths.config]) }
        }
    }
}

struct ProtectionPane: View {
    @Bindable var state: AppState
    var body: some View {
        Section(L("保護の強さ", "Protection level")) {
            Picker(L("強さ", "Level"), selection: $state.config.protection.level) { ForEach(ProtectionLevel.allCases, id: \.self) { Text($0.title).tag($0) } }
                .pickerStyle(.radioGroup)
            let s = state.config.protection.level.settings
            LabeledContent(L("遅くし始める", "Starts slowing"), value: "\(Int(s.startC))℃")
            LabeledContent(L("一番遅くする", "Slowest at"), value: "\(Int(s.slowestC))℃")
            LabeledContent(L("止める", "Pauses at"), value: "\(Int(s.haltC))℃")
            LabeledContent(L("スワップで止める", "Pauses at swap"), value: String(format: "%.0f GB", s.swapHaltGB))
            LabeledContent(L("電池で止める", "Pauses on battery below"), value: "\(s.batteryFloorPercent)%")
            note(L("最低限の保護は切れません。長い会話やエージェントの作業でも、熱やスワップが増えれば速さを落とし、止めます。", "Basic protection can't be turned off. Even during long chats and agent work, the AI slows down or pauses when heat or swap rises."))
        }
    }
}

struct ModelsPane: View {
    @Bindable var state: AppState
    var body: some View {
        Section(L("モデル", "Models")) {
            Picker(L("モデルに使うメモリ", "Memory for models"), selection: $state.config.models.memoryPercent) {
                ForEach(Array(stride(from: AppConfig.Models.memoryRange.lowerBound, through: AppConfig.Models.memoryRange.upperBound, by: 5)), id: \.self) { p in
                    Text(String(format: L("%d%%（%.0f GB）", "%d%% (%.0f GB)"), p, state.memoryGB * Double(p) / 100)).tag(p)
                }
            }
            note(L("読み込むモデルと会話の記憶の合計の上限です。この中でも、ほかのアプリが使っていて空きが足りないときは読み込みません。", "The upper limit for loaded models and conversation memory. Even within it, a model isn't loaded when other apps leave too little free memory."))
            Picker(L("使っていないモデルを降ろす", "Unload unused models after"), selection: $state.config.models.unloadAfterMinutes) {
                ForEach([5, 10, 15, 30, 60, 120], id: \.self) { m in Text(L("\(m) 分後", "\(m) min")).tag(m) }
                if ![5, 10, 15, 30, 60, 120].contains(state.config.models.unloadAfterMinutes) {
                    Text(L("\(state.config.models.unloadAfterMinutes) 分後", "\(state.config.models.unloadAfterMinutes) min")).tag(state.config.models.unloadAfterMinutes)
                }
            }
            note(L("Mac のメモリが足りなくなりそうなときや、スワップへ書き出し始めたときは、時間を待たずにすぐ降ろします。次に送ると読み込み直します。", "When your Mac runs low on memory or starts writing to swap, models are unloaded right away. They load again when you send the next message."))
            LabeledContent(L("モデルのフォルダ", "Model folder")) {
                HStack {
                    Text(state.folder.path).font(.caption).lineLimit(1).truncationMode(.head)
                    Button(L("選ぶ…", "Choose…")) { if let u = chooseFolder(L("モデルのフォルダを選んでください", "Choose the model folder")) { state.config.models.folder = u.path } }
                }
            }
        }
    }
}

struct ChatPane: View {
    @Bindable var state: AppState
    var body: some View {
        Section(L("会話の長さの上限", "Conversation length limit")) {
            Picker(L("決め方", "Mode"), selection: $state.config.chat.contextMode) {
                Text(L("自動：メモリとモデルから決める（おすすめ）", "Automatic: from memory and the model (recommended)")).tag(ContextMode.auto)
                Text(L("自分で決める", "Set it myself")).tag(ContextMode.manual)
            }.pickerStyle(.radioGroup)
            if state.config.chat.contextMode == .manual {
                Picker(L("上限（字句）", "Limit (tokens)"), selection: $state.config.chat.contextTokens) {
                    ForEach([4096, 8192, 16384, 24576, 32768, 49152, 65536, 98304, 131072], id: \.self) { Text("\($0 / 1024)k").tag($0) }
                }
                Toggle(L("作業モードやほかのアプリからの頼みでは、メモリの上限まで大きくする", "Grow to the memory limit for work mode and API requests"), isOn: $state.config.chat.growForWork)
            }
            if let l = state.limits, let m = state.chatModel {
                LabeledContent(L("いまの上限（\(m)）", "Current limit (\(m))"), value: L("ふつう \(l.chat / 1024)k ・作業 \(l.work / 1024)k", "chat \(l.chat / 1024)k · work \(l.work / 1024)k"))
            }
            note(L("自動では、ふつうの会話は 32k まで、作業はメモリの許すかぎり大きくします。メモリの上限を超える値は使いません。",
                   "Automatic uses up to 32k for chats and as much as memory allows for work. Values over the memory limit are never used."))
            Toggle(L("上限に近づいたら、それまでの会話を要約して縮める", "Summarize earlier messages near the limit"), isOn: $state.config.chat.autoCompact)
        }
        Section(L("返事", "Replies")) {
            Picker(L("返事の長さの上限", "Reply length limit"), selection: $state.config.chat.maxOutputTokens) {
                ForEach([1024, 2048, 4096, 8192], id: \.self) { Text("\($0)").tag($0) }
            }
            LabeledContent(L("ゆらぎ（temperature）", "Temperature")) {
                HStack { Slider(value: $state.config.chat.temperature, in: 0...1.5, step: 0.1); Text(String(format: "%.1f", state.config.chat.temperature)).monospacedDigit().frame(width: 30) }
            }
        }
        Section(L("自分への指示", "Custom instructions")) {
            TextEditor(text: $state.config.chat.instructions).font(.body).frame(minHeight: 80)
            note(L("いつも AI に渡します。例：「日本語で短く答えて」「私は小学校の先生です」", "Always given to the AI. For example: \"Answer briefly\" or \"I'm a teacher.\""))
        }
        Section(L("覚えておくこと", "Memory")) {
            Toggle(L("覚えておくことを使う", "Use memory"), isOn: $state.config.chat.memory)
            note(L("AI が覚えたいときは、毎回あなたにたずねます。覚えたことは次の会話から使います。", "The AI asks you every time before saving something. Saved items are used in later chats."))
            ForEach(state.memoryItems) { m in
                HStack { Text(m.text); Spacer(); Button { state.forget(m.id) } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel(L("消す", "Delete")) }
            }
            if state.memoryItems.isEmpty { note(L("まだ何も覚えていません。", "Nothing saved yet.")) }
            else { Button(L("すべて忘れる", "Forget everything"), role: .destructive) { state.forgetAll() } }
        }.onAppear { state.reloadMemory() }
        Section(L("会話の保存", "History")) {
            Toggle(L("会話を保存する", "Save conversations"), isOn: $state.config.chat.saveHistory)
            Button(L("保存した会話を Finder で見る", "Show saved chats in Finder")) { NSWorkspace.shared.open(Paths.conversations) }
        }
    }
}

struct AgentPane: View {
    @Bindable var state: AppState
    @State private var mcpEditing: MCPServer?
    @State private var mcpNew = false
    var body: some View {
        Section(L("道具", "Tools")) {
            Toggle(L("会話で道具を使う", "Use tools in chats"), isOn: $state.config.agent.tools)
            Picker(L("許す範囲", "Approval"), selection: $state.config.agent.approval) {
                ForEach(ApprovalMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            note(L("読むだけの道具はたずねずに使います。「覚える」はいつもたずねます。", "Read-only tools run without asking. Remembering always asks."))
            DisclosureGroup(L("道具ごとのオン・オフ", "Turn tools on or off")) {
                ForEach(Toolbox.entries) { e in
                    Toggle(L(e.ja, e.en), isOn: Binding(get: { state.config.agent.enabled[e.name] ?? true }, set: { state.config.agent.enabled[e.name] = $0 ? nil : false }))
                }
            }
        }
        Section(L("ふだんの会話で使ってよいフォルダ", "Folders for everyday chats")) {
            ForEach(state.config.agent.folders, id: \.self) { f in
                HStack { Label((f as NSString).abbreviatingWithTildeInPath, systemImage: "folder"); Spacer()
                    Button { state.config.agent.folders.removeAll { $0 == f } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).accessibilityLabel(L("外す", "Remove")) }
            }
            Button(L("フォルダを足す…", "Add folder…")) {
                if let u = chooseFolder(L("AI が読んだり整理したりしてよいフォルダ", "A folder the AI may read and organize")), !state.config.agent.folders.contains(u.path) { state.config.agent.folders.append(u.path) }
            }
            note(L("AI はここに足したフォルダの中だけを読み、整理できます。作業モードでは、会話ごとに選んだ作業フォルダを使います。", "The AI can read and organize only inside these folders. Work mode uses the folder chosen for each session."))
        }
        Section(L("作業モードのコマンド", "Commands in work mode")) {
            Toggle(L("コマンドにネットを使わせる", "Let commands use the network"), isOn: $state.config.agent.commandNetwork)
            Stepper(L("時間の上限：\(state.config.agent.commandTimeout) 秒", "Time limit: \(state.config.agent.commandTimeout) s"), value: $state.config.agent.commandTimeout, in: 10...1800, step: 10)
            Stepper(L("1 回の頼みで道具を使える回数：\(state.config.agent.maxSteps)", "Tool steps per request: \(state.config.agent.maxSteps)"), value: $state.config.agent.maxSteps, in: 1...100)
            note(L("コマンドは囲い（macOS の sandbox）の中で動き、書き込めるのは作業フォルダと一時フォルダだけです。", "Commands run in a macOS sandbox and can write only to the work folder and temporary folders."))
        }
        Section(L("MCP（外の道具）", "MCP (external tools)")) {
            ForEach(state.config.agent.mcp.indices, id: \.self) { i in
                let s = state.config.agent.mcp[i]
                HStack {
                    Toggle(isOn: Binding(get: { state.config.agent.mcp[i].enabled }, set: { state.config.agent.mcp[i].enabled = $0 })) {
                        VStack(alignment: .leading) {
                            Text(s.name)
                            Text(s.httpURL ?? ([s.command] + s.args).joined(separator: " ")).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            if let p = state.mcpProblems[s.name] { Text(p).font(.caption).foregroundStyle(Look.pink).lineLimit(2) }
                        }
                    }
                    Button { mcpNew = false; mcpEditing = s } label: { Image(systemName: "pencil") }.buttonStyle(.plain).accessibilityLabel(L("直す", "Edit"))
                    Button { state.config.agent.mcp.remove(at: i) } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel(L("消す", "Delete"))
                }
            }
            Button(L("MCP を足す…", "Add MCP server…")) { mcpNew = true; mcpEditing = MCPServer(name: "") }
            note(L("MCP のプログラムは、あなたの Mac で囲いなしに動きます。信頼できるものだけを足してください。読むだけと示された道具以外は、使う前にたずねます。",
                   "MCP programs run on your Mac without a sandbox. Add only ones you trust. Tools not marked read-only ask before use."))
            note(L("住所（HTTP）でつなぐ MCP には、頼みの中身がその住所へ送られます。", "For an MCP server reached by address (HTTP), requests are sent to that address."))
        }
        .sheet(item: Binding(get: { mcpEditing.map(MCPBox.init) }, set: { mcpEditing = $0?.server })) { box in
            let old = box.server.name
            MCPEditor(server: box.server, isNew: mcpNew, taken: state.config.agent.mcp.map(\.name).filter { mcpNew || $0 != old }) { saved in
                if !mcpNew, let i = state.config.agent.mcp.firstIndex(where: { $0.name == old }) { state.config.agent.mcp[i] = saved }
                else { state.config.agent.mcp.append(saved) }
            }
        }
        HooksSection(state: state)
    }
}

/// シートに渡すため（MCPServer は名前で見分ける）
private struct MCPBox: Identifiable {
    let server: MCPServer
    var id: String { "mcp-" + server.name }
}

struct WebPane: View {
    @Bindable var state: AppState
    var body: some View {
        Section(L("Web で調べる", "Web search")) {
            Toggle(L("AI に Web で調べさせる", "Let the AI search the web"), isOn: $state.config.web.enabled)
            note(L("オンにすると、調べる言葉と開くページの住所が Mac の外（検索のサービスや Web のサイト）に送られます。AI のモデル自体はこの Mac で動いたままです。",
                   "When on, search words and page addresses are sent outside your Mac (to the search service and websites). The AI model itself still runs on this Mac."))
            Picker(L("検索に使うところ", "Search service"), selection: $state.config.web.provider) {
                Text("DuckDuckGo").tag(SearchProvider.duckduckgo)
                Text("Brave Search API").tag(SearchProvider.brave)
                Text("SearXNG").tag(SearchProvider.searxng)
            }.disabled(!state.config.web.enabled)
            if state.config.web.provider == .brave { SecureField(L("Brave Search の API キー", "Brave Search API key"), text: $state.config.web.braveKey) }
            if state.config.web.provider == .searxng { TextField(L("SearXNG の住所（例：http://192.168.1.10:8080）", "SearXNG address (e.g. http://192.168.1.10:8080)"), text: $state.config.web.searxngURL) }
            note(L("AI はこの Mac の中や家のネットワークの機械のページは開けません（API を外から動かされないため）。", "The AI can't open pages on this Mac or your local network, so it can't be used to reach the API."))
        }
    }
}

struct APIPane: View {
    @Bindable var state: AppState
    @State private var portText = ""
    @State private var keyName = ""
    @State private var keyPriority = Priority.normal
    @State private var keyManage = false

    var body: some View {
        Section(L("つなぎ方", "Connection")) {
            Toggle(L("ほかのアプリから使う", "Allow other apps"), isOn: Binding(get: { state.serverOn }, set: { on in Task { await state.toggleServer(on) } }))
            if state.serverOn { LabeledContent(L("住所", "Address")) { Text(verbatim: "http://127.0.0.1:\(state.port)/v1").font(.caption.monospaced()).textSelection(.enabled) } }
            HStack {
                Text(L("ポート", "Port"))
                TextField("8081", text: $portText).textFieldStyle(.roundedBorder).frame(width: 90).disabled(state.serverOn)
                    .onSubmit(applyPort).onChange(of: portText) { applyPort() }
                if state.serverOn { note(L("変えるときは API を止めてください。", "Turn the API off to change it.")) }
            }
            note(L("この Mac の中（127.0.0.1）だけで受けます。ほかの機械からは使えません。", "Only this Mac (127.0.0.1) can connect. Other devices can't."))
            Toggle(L("頼みに書かれた名前でモデルを読み込む", "Load models by the name in the request"), isOn: $state.config.api.autoLoad)
            note(L("オンなら、アプリが \"model\" に書いたモデルを読み込みます。メモリが足りなければ、使っていないモデルを降ろし、使い中なら空くのを待ちます。",
                   "When on, the model named in \"model\" is loaded. If memory is short, idle models are unloaded; models in use are waited for."))
        }
        .onAppear { portText = String(state.config.api.port) }
        Section(L("アプリごとの鍵", "API keys")) {
            Toggle(L("鍵のないアプリは使えないようにする", "Require an API key"), isOn: $state.config.api.requireKey).disabled(state.keys.isEmpty && !state.config.api.requireKey)
            note(L("鍵は「Authorization: Bearer <鍵>」で送ります。オフでも、鍵を送ったアプリにはその優先度が使われます。CLI は自分の鍵を使うので、オンでも使えます。",
                   "Apps send the key as \"Authorization: Bearer <key>\". Even when off, an app that sends a key gets that key's priority. The CLI uses its own key, so it works either way."))
            if state.keys.isEmpty { note(L("鍵はまだありません。", "No keys yet.")) }
            ForEach(state.keys) { k in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(k.name).lineLimit(1)
                        Text(verbatim: "lsk-…\(k.hint)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(L("優先度", "Priority"), selection: Binding(get: { k.priority }, set: { var c = k; c.priority = $0; state.updateKey(c) })) {
                        ForEach(Priority.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                    Toggle(L("管理", "Manage"), isOn: Binding(get: { k.canManage }, set: { var c = k; c.canManage = $0; state.updateKey(c) })).toggleStyle(.checkbox)
                        .help(L("モデルの読み込み・降ろす・ダウンロードを頼める", "Can load, unload and download models"))
                    KeyRulesMenu(state: state, key: k)
                    Button { state.removeKey(k) } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel(L("鍵を消す", "Delete key"))
                }
            }
            HStack(spacing: 8) {
                TextField(L("アプリの名前", "App name"), text: $keyName).textFieldStyle(.roundedBorder)
                Picker(L("優先度", "Priority"), selection: $keyPriority) { ForEach(Priority.allCases) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                Toggle(L("管理", "Manage"), isOn: $keyManage).toggleStyle(.checkbox)
                Button(L("鍵を作る", "Create key")) { state.addKey(name: keyName, priority: keyPriority, canManage: keyManage); keyName = "" }
                    .disabled(keyName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            note(L("優先度の高い頼みが先に動きます。同じ優先度なら、アプリごとにかわりばんこです。鍵のないアプリは「ふつう」、この画面の会話は「高い」です。新しい鍵は、すでに読み込んだモデルだけ使えます（「…」で変えられます）。",
                   "Higher-priority requests run first; apps with the same priority take turns. Apps without a key are Normal; chats in this app are High. New keys can use only models that are already loaded (change this with “…”)."))
            note(L("どのアプリも、同時に頼めるのは 4 件まで（全体で 16 件）です。保護で止まっているときや、保護のためにモデルを降ろした直後（5 分）は、待たせずに「あとで」（Retry-After）と返します。",
                   "Each app can have up to 4 requests at once (16 in total). While protection is pausing the AI, or for 5 minutes after models were unloaded for protection, requests get an immediate “try later” (Retry-After) instead of waiting."))
        }
        .alert(L("新しい鍵", "New API key"), isPresented: Binding(get: { state.newKey != nil }, set: { if !$0 { state.newKey = nil } })) {
            Button(L("コピーして閉じる", "Copy and close")) {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(state.newKey?.secret ?? "", forType: .string); state.newKey = nil
            }
            Button(L("閉じる", "Close"), role: .cancel) { state.newKey = nil }
        } message: {
            Text(L("「\(state.newKey?.name ?? "")」の鍵です。この画面を閉じると二度と見られません。\n\n", "The key for “\(state.newKey?.name ?? "")”. You can't see it again after closing.\n\n") + (state.newKey?.secret ?? ""))
        }
    }

    private func applyPort() {
        if let p = Int(portText), (1024...65535).contains(p) { state.config.api.port = p }
    }
}

struct CLIPane: View {
    @Bindable var state: AppState
    @State private var installed = CLIInstaller.installedPath
    @State private var message: String?
    var body: some View {
        Section(L("コマンドを入れる", "Install the command")) {
            if let p = installed { LabeledContent(L("入っている場所", "Installed at"), value: p) }
            else { note(L("まだ入っていません。", "Not installed yet.")) }
            HStack {
                Button(installed == nil ? L("lisorizon コマンドを入れる", "Install the lisorizon command") : L("入れ直す", "Reinstall")) {
                    message = CLIInstaller.install(); installed = CLIInstaller.installedPath
                    if installed != nil { state.config.cli.install = true }
                }.disabled(CLIInstaller.bundled == nil)
                if installed != nil { Button(L("外す", "Uninstall")) {
                    message = CLIInstaller.uninstall(); installed = CLIInstaller.installedPath
                    if installed == nil { state.config.cli.install = false }   // 次に開いたときに、また入れない
                } }
            }
            if let message { note(message) }
            if CLIInstaller.bundled == nil { note(L("このアプリには CLI が入っていません（開発中のビルド）。", "This build doesn't include the CLI.")) }
            note(L("/usr/local/bin にリンクを置きます。Mac のパスワードを聞かれることがあります。", "Places a link in /usr/local/bin. Your Mac may ask for your password."))
        }
        Section(L("使い方", "Usage")) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(CLIInstaller.examples, id: \.0) { cmd, what in
                    HStack(alignment: .firstTextBaseline) {
                        Text(cmd).font(.caption.monospaced()).textSelection(.enabled).frame(width: 260, alignment: .leading)
                        Text(what).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section(L("CLI の設定", "CLI settings")) {
            Toggle(L("アプリが動いていなければ、窓を出さずに起こす", "Start the app without a window if it isn't running"), isOn: $state.config.cli.launchApp)
            Toggle(L("考えた過程を端末に出す", "Show thinking in the terminal"), isOn: $state.config.cli.showThinking)
            Toggle(L("頼みに合うモデルがほかにあれば、送る前に聞く", "Suggest a better-suited model before sending"), isOn: $state.config.cli.suggestModel)
            note(L("CLI はアプリの API を通して AI を使うので、保護・メモリの上限・順番待ちがそのまま効きます。", "The CLI uses the AI through the app's API, so protection, memory limits and queueing all still apply."))
        }
    }
}

enum CLIInstaller {
    static let target = "/usr/local/bin/lisorizon"
    static var bundled: String? {
        let p = Bundle.main.bundleURL.appending(path: "Contents/MacOS/lisorizon").path
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }
    static var installedPath: String? {
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: target) else { return nil }
        return dest == bundled ? target : nil
    }
    /// /usr/local/bin に書くのにパスワードが要るか
    static var needsPassword: Bool { !FileManager.default.isWritableFile(atPath: "/usr/local/bin") }
    /// 自動で入れてよいか：まだ何も無い、または lisorizon-MLX の古い場所を指すリンクだけがある（ほかのものは上書きしない）
    static var canAutoInstall: Bool {
        guard bundled != nil, installedPath == nil else { return false }
        if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: target) { return dest.hasSuffix("/Contents/MacOS/lisorizon") }
        return !FileManager.default.fileExists(atPath: target)
    }
    static func install() -> String {
        guard let src = bundled else { return L("CLI が見つかりません。", "The CLI was not found.") }
        let fm = FileManager.default
        if fm.isWritableFile(atPath: "/usr/local/bin") {
            try? fm.removeItem(atPath: target)
            do { try fm.createSymbolicLink(atPath: target, withDestinationPath: src); return L("入れました。端末で lisorizon と打ってください。", "Installed. Type lisorizon in Terminal.") }
            catch { return "\(error.localizedDescription)" }
        }
        let script = "do shell script \"mkdir -p /usr/local/bin && ln -sf '\(src.replacingOccurrences(of: "'", with: ""))' \(target)\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        return err == nil ? L("入れました。端末で lisorizon と打ってください。", "Installed. Type lisorizon in Terminal.") : L("入れられませんでした。", "Could not install.")
    }
    static func uninstall() -> String {
        if (try? FileManager.default.removeItem(atPath: target)) != nil { return L("外しました。", "Removed.") }
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"rm -f \(target)\" with administrator privileges")?.executeAndReturnError(&err)
        return err == nil ? L("外しました。", "Removed.") : L("外せませんでした。", "Could not remove.")
    }
    static let examples: [(String, String)] = [
        ("lisorizon", L("端末で会話する", "Chat in the terminal")),
        ("lisorizon \"質問\"", L("1 回だけ聞く", "Ask once")),
        ("lisorizon agent", L("いまのフォルダで作業する", "Work in the current folder")),
        ("lisorizon exec --work \"…\"", L("作業を 1 回だけ頼む", "Run one task")),
        ("lisorizon models", L("モデルの一覧", "List models")),
        ("lisorizon status", L("保護とモデルの様子", "Protection and model status")),
        ("lisorizon config set chat.temperature 0.5", L("設定を変える", "Change a setting")),
        ("lisorizon help", L("すべての使い方", "All commands")),
    ]
}

extension Priority {
    var title: String { switch self { case .low: L("低い", "Low"); case .normal: L("ふつう", "Normal"); case .high: L("高い", "High") } }
}

/// 鍵ごとの決まり（自動の読み込み・使えるモデル・返事の長さ）
private struct KeyRulesMenu: View {
    @Bindable var state: AppState
    let key: APIKey
    var body: some View {
        Menu {
            Picker(L("モデルの自動の読み込み", "Auto-load models"), selection: Binding(get: { key.autoLoad.map { $0 ? 1 : 0 } ?? -1 }, set: { v in
                var c = key; c.autoLoad = v < 0 ? nil : v == 1; state.updateKey(c)
            })) {
                Text(L("しない（読み込み済みのモデルだけ）", "Off (loaded models only)")).tag(0)
                Text(L("する", "On")).tag(1)
                Text(L("API の設定に従う", "Follow the API setting")).tag(-1)
            }.pickerStyle(.inline)
            Divider()
            Section(L("使えるモデル", "Models it can use")) {
                Toggle(L("すべて", "All"), isOn: Binding(get: { key.models == nil }, set: { on in
                    var c = key; c.models = on ? nil : (state.loaded.map(\.name)); state.updateKey(c)
                }))
                ForEach(state.models) { m in
                    Toggle(m.name, isOn: Binding(get: { key.models?.contains(m.name) ?? true }, set: { on in
                        var c = key
                        var list = c.models ?? state.models.map(\.name)
                        if on { if !list.contains(m.name) { list.append(m.name) } } else { list.removeAll { $0 == m.name } }
                        c.models = list.count == state.models.count && Set(list) == Set(state.models.map(\.name)) ? nil : list
                        state.updateKey(c)
                    }))
                }
            }
            Divider()
            Picker(L("返事の長さの上限", "Reply length limit"), selection: Binding(get: { key.maxTokens ?? 0 }, set: { v in
                var c = key; c.maxTokens = v == 0 ? nil : v; state.updateKey(c)
            })) {
                Text(L("なし", "None")).tag(0)
                ForEach([512, 1024, 2048, 4096, 8192], id: \.self) { Text(L("\($0) 字句", "\($0) tokens")).tag($0) }
                if let m = key.maxTokens, ![512, 1024, 2048, 4096, 8192].contains(m) { Text(L("\(m) 字句", "\(m) tokens")).tag(m) }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L("このアプリの決まり", "Rules for this app")).accessibilityLabel(L("このアプリの決まり", "Rules for this app"))
    }
}
