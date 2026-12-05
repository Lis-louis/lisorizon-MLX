import AgentCore
import AppKit
import LisorizonEngine
import ServerCore
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @Bindable var state: AppState
    @Binding var licenses: Bool
    @State private var draft = ""
    @State private var showModels = false
    @State private var renaming: ConversationHeader?
    @State private var newTitle = ""
    @State private var dropping = false
    @FocusState private var writing: Bool
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 290)
            Rectangle().fill(Look.border).frame(width: 1)
            chat
        }
        .background { SkyBackground() }
        .foregroundStyle(Look.text)
        .tint(Look.accent)
        .sheet(isPresented: $showModels) { ModelsSheet(state: state) }
        .alert(L("お知らせ", "Notice"), isPresented: Binding(get: { state.error != nil }, set: { if !$0 { state.error = nil } })) {
            Button("OK") { state.error = nil }
        } message: { Text(state.error ?? "") }
        .alert(L("会話の名前", "Rename conversation"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L("名前", "Name"), text: $newTitle)
            Button(L("変える", "Rename")) { if let r = renaming { state.rename(r.id, newTitle) }; renaming = nil }
            Button(L("やめる", "Cancel"), role: .cancel) { renaming = nil }
        }
        .onAppear { if state.models.isEmpty { showModels = true } }
    }

    // MARK: 左の欄

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 保護の表示は売りの中心なので、いつも見える所に置く
            ProtectionView(state: state, compact: true)
            HStack(spacing: 6) {
                Button { state.newConversation(.chat); writing = true } label: { Label(L("新しい会話", "New chat"), systemImage: "bubble.left.and.text.bubble.right") }
                    .buttonStyle(PillButton(strong: true)).help("⌘N")
                Button { if let u = chooseFolder() { state.newConversation(.work, workspace: u); writing = true } } label: { Label(L("作業", "Work"), systemImage: "hammer") }
                    .buttonStyle(PillButton()).help(L("フォルダを選んで、ファイルとコマンドを使う作業を始める（⇧⌘N）", "Pick a folder and work with its files and commands (⇧⌘N)"))
            }.disabled(state.generating)
            TextField(L("会話を探す", "Search chats"), text: $state.query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(state.conversations) { row($0) }
                    if state.conversations.isEmpty {
                        Text(state.query.isEmpty ? L("保存した会話はまだありません。", "No saved chats yet.") : L("見つかりませんでした。", "No matches."))
                            .font(.caption).foregroundStyle(Look.soft).padding(.top, 6)
                    }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Button { showModels = true } label: { Label(L("モデル", "Models"), systemImage: "cube.transparent") }.buttonStyle(PillButton())
                Button { openSettings() } label: { Label(L("設定", "Settings"), systemImage: "gearshape") }.buttonStyle(PillButton()).help("⌘,")
                Spacer()
                Circle().fill(state.serverOn ? Look.green : Look.soft.opacity(0.4)).frame(width: 7, height: 7)
                    .help(state.serverOn ? "API: http://127.0.0.1:\(state.port)/v1" : L("API は止まっています", "API is off"))
            }
            Button(L("ライセンス", "Licenses")) { licenses = true }.buttonStyle(.plain).font(.caption).foregroundStyle(Look.soft)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 10)
    }

    private func row(_ h: ConversationHeader) -> some View {
        let selected = h.id == state.current.id
        return Button { state.open(h.id) } label: {
            HStack(spacing: 7) {
                Image(systemName: h.mode == .work ? "hammer" : "bubble.left").font(.caption).foregroundStyle(Look.soft).frame(width: 14)
                Text(h.title.isEmpty ? L("（無題）", "(Untitled)") : h.title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Look.accent.opacity(0.18) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state.generating && !selected)
        .contextMenu {
            Button(L("名前を変える…", "Rename…")) { newTitle = h.title; renaming = h }
            Button(L("消す", "Delete"), role: .destructive) { state.delete(h.id) }
        }
    }

    // MARK: 会話

    private var chat: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Look.border).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if state.current.messages.isEmpty { welcome }
                        if let s = state.current.summary, !s.isEmpty { SummaryCard(summary: s) }
                        ForEach(state.current.messages.filter { !$0.compacted }) { MessageView(message: $0).id($0.id) }
                        if state.generating { StatusLine(state: state).id("status") }
                    }.padding(.horizontal, 18).padding(.vertical, 12)
                }
                .onChange(of: state.current.messages.last?.text) { scrollDown(proxy) }
                .onChange(of: state.current.messages.count) { scrollDown(proxy) }
            }
            if let a = state.approval { ApprovalCard(pending: a) { state.answer($0) }.padding(.horizontal, 14).padding(.top, 8) }
            composer
        }
        .defaultFocus($writing, true)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in state.attach([url]) } } }
            }
            return true
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 14).strokeBorder(Look.accent, style: StrokeStyle(lineWidth: 2, dash: [6])).padding(8).allowsHitTesting(false) } }
    }

    private func scrollDown(_ proxy: ScrollViewProxy) {
        if state.generating { proxy.scrollTo("status", anchor: .bottom) }
        else if let id = state.current.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.current.title.isEmpty ? (state.current.mode == .work ? L("新しい作業", "New work session") : L("新しい会話", "New chat")) : state.current.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded)).lineLimit(1)
                if state.current.mode == .work {
                    Button {
                        if let u = chooseFolder() { state.setWorkspace(u) }
                    } label: {
                        Label(state.current.workspace.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? L("作業フォルダを選ぶ…", "Choose a work folder…"), systemImage: "folder")
                            .font(.caption).lineLimit(1).truncationMode(.head)
                    }.buttonStyle(.plain).foregroundStyle(Look.accentText).disabled(state.generating)
                        .help(L("作業フォルダ。AI はこの中のファイルとコマンドだけを使えます", "The work folder. The AI can only use files and commands inside it."))
                }
            }
            Spacer()
            modelPicker
            let toolsOn = state.current.tools ?? state.config.agent.tools
            Toggle(isOn: Binding(get: { toolsOn }, set: { state.current.tools = $0 })) { Image(systemName: "wrench.and.screwdriver") }
                .toggleStyle(.button).help(L("道具を使う（ファイル・計算・カレンダーなど）", "Use tools (files, calculator, calendar…)")).disabled(state.generating)
            Menu {
                Picker(L("許す範囲", "Approval"), selection: Binding(get: { state.current.approval ?? state.config.agent.approval }, set: { state.current.approval = $0 })) {
                    ForEach(ApprovalMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if state.current.mode == .work {
                    Divider()
                    Button(L("変更を点検してもらう", "Review changes")) { state.review() }.disabled(state.generating || state.current.workspace == nil)
                }
                Divider()
                Button(L("会話を今すぐ要約して縮める", "Summarize and shorten now")) { state.compactNow() }
                    .disabled(state.generating || state.current.messages.filter { !$0.compacted }.count <= 2)
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().help(L("この会話の設定", "Options for this conversation"))
            ContextMeter(state: state)
        }.padding(.horizontal, 18).padding(.vertical, 10)
    }

    @ViewBuilder private var modelPicker: some View {
        let ready = state.loaded.filter { !$0.loading }
        if ready.isEmpty {
            Button(state.loadingName != nil ? L("読み込み中…", "Loading…") : L("モデルを選ぶ…", "Choose a model…")) { showModels = true }.buttonStyle(PillButton(strong: state.loadingName == nil))
        } else {
            Picker(L("モデル", "Model"), selection: Binding(get: { state.chatModel ?? "" }, set: { state.chatModel = $0 })) {
                ForEach(ready, id: \.name) { m in Text(m.name + (m.vision ? " 🖼" : "")).tag(m.name) }
            }.labelsHidden().frame(maxWidth: 220).disabled(state.generating)
        }
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            Image(systemName: state.current.mode == .work ? "hammer" : "sparkles").font(.system(size: 34)).foregroundStyle(Look.accentText)
            Text(state.chatModel == nil ? L("「モデル」からモデルを選んでください", "Choose a model under Models")
                 : state.current.mode == .work ? L("作業の内容を書いてください", "Describe the task") : L("話しかけてみましょう", "Say something"))
                .font(.system(size: 18, weight: .semibold, design: .rounded))
            Text(state.current.mode == .work
                 ? L("AI は作業フォルダの中でファイルを読み書きし、コマンドを動かせます。書き換えやコマンドの前にはたずねます。", "The AI can read and write files and run commands in the work folder. It asks before changing files or running commands.")
                 : L("熱くなったら、AI が自分でゆっくりになります。ファイルを落として添えることもできます。", "The AI slows itself down when your Mac gets warm. Drop files here to attach them."))
                .font(.callout).foregroundStyle(Look.soft).multilineTextAlignment(.center).frame(maxWidth: 460)
        }.frame(maxWidth: .infinity).padding(.top, 110)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(state.attachments) { a in
                            HStack(spacing: 4) {
                                Image(systemName: a.kind == .image ? "photo" : "doc.text")
                                Text(a.name).lineLimit(1)
                                Button { state.attachments.removeAll { $0.id == a.id } } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                                    .accessibilityLabel(L("外す", "Remove"))
                            }.font(.caption).padding(.horizontal, 8).padding(.vertical, 4).background(Capsule().fill(Look.inset))
                        }
                    }
                }
            }
            HStack(alignment: .center, spacing: 10) {
                Button { pickFiles() } label: { Image(systemName: "paperclip") }.buttonStyle(.plain).foregroundStyle(Look.accentText)
                    .help(L("ファイルを添える（文・PDF・画像）", "Attach files (text, PDF, images)")).accessibilityLabel(L("ファイルを添える", "Attach files"))
                TextField(state.current.mode == .work ? L("してほしい作業", "What should be done?") : L("メッセージ", "Message"), text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...8).focused($writing).onSubmit(submit)
                if state.generating { Button(L("止める", "Stop")) { state.stop() }.buttonStyle(PillButton()).keyboardShortcut(".", modifiers: .command) }
                else { Button(L("送る", "Send"), action: submit).buttonStyle(PillButton(strong: true)).disabled(state.chatModel == nil || (draft.isEmpty && state.attachments.isEmpty)) }
            }
        }.glowCard().padding(14)
    }

    private func submit() {
        guard state.chatModel != nil, !state.generating else { return }
        state.send(draft); draft = ""
    }
    private func pickFiles() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseFiles = true; p.canChooseDirectories = false
        if p.runModal() == .OK { state.attach(p.urls) }
    }
}

extension ApprovalMode {
    var title: String {
        switch self {
        case .ask: L("毎回たずねる（おすすめ）", "Always ask (recommended)")
        case .autoEdit: L("ファイルの書き換えは自動", "Auto-edit files")
        case .fullAuto: L("すべて自動（囲いの中）", "Full auto (inside the sandbox)")
        }
    }
}

/// 会話の長さ：最後の入力の字句数と上限
struct ContextMeter: View {
    @Bindable var state: AppState
    var body: some View {
        let task: TaskKind = state.current.mode == .work ? .work : .chat
        let limit = state.usage?.limit ?? (task == .work ? state.limits?.work : state.limits?.chat)
        if let limit {
            let used = state.usage?.prompt ?? 0
            let ratio = min(1, Double(used) / Double(max(limit, 1)))
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(fmt(used)) / \(fmt(limit))").font(.caption.monospacedDigit()).foregroundStyle(Look.soft)
                Capsule().fill(Look.inset).frame(width: 70, height: 4).overlay(alignment: .leading) {
                    Capsule().fill(ratio > 0.8 ? Look.amber : Look.accent).frame(width: 70 * ratio)
                }
                if let s = state.speed { Text(String(format: L("%.1f 字句/秒", "%.1f tok/s"), s)).font(.caption2.monospacedDigit()).foregroundStyle(Look.soft) }
            }
            .help(L("会話の長さ（字句数）と上限。上限に近づくと、それまでの会話を要約して縮めます。", "Conversation length (tokens) and limit. Near the limit, earlier messages are summarized."))
            .accessibilityElement(children: .combine)
        }
    }
    private func fmt(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
}

struct StatusLine: View {
    @Bindable var state: AppState
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.caption).foregroundStyle(Look.soft).lineLimit(1).truncationMode(.middle)
            if state.decision.isHalted {
                Text(L("・保護のため一時停止中。落ち着いたら続けます", "· Paused for protection; will continue once it settles")).font(.caption).foregroundStyle(Look.pink)
            }
            Spacer()
        }
    }
    private var text: String {
        switch state.status {
        case .thinking: L("考えています…", "Thinking…")
        case .runningTool(let s): s
        case .waitingApproval: L("許可を待っています", "Waiting for your approval")
        case .compacting: L("会話を要約して縮めています…", "Summarizing earlier messages…")
        case .idle: L("準備しています…", "Getting ready…")
        }
    }
}

struct SummaryCard: View {
    let summary: String
    var body: some View {
        DisclosureGroup {
            Text(summary).font(.callout).foregroundStyle(Look.soft).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(L("ここより前の会話は要約しました", "Earlier messages were summarized"), systemImage: "text.append").font(.caption).foregroundStyle(Look.soft)
        }.padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Look.inset))
    }
}

struct MessageView: View {
    let message: StoredMessage
    var body: some View {
        switch message.role {
        case "user": bubble(mine: true)
        case "tool": ToolCard(message: message)
        default:
            if !(message.text.isEmpty && message.thinking.isEmpty && !message.toolCalls.isEmpty) { bubble(mine: false) }
        }
    }
    private func bubble(mine: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            Text(mine ? L("あなた", "You") : "AI").font(.caption.bold()).foregroundStyle(mine ? Color.white.opacity(0.85) : Look.soft)
            if !message.thinking.isEmpty {
                DisclosureGroup(L("考えた過程", "Thinking")) { Text(message.thinking).font(.callout).foregroundStyle(Look.soft).textSelection(.enabled) }
            }
            if !message.attachments.isEmpty {
                HStack { ForEach(message.attachments) { a in Label(a.name, systemImage: a.kind == .image ? "photo" : "doc.text").font(.caption).lineLimit(1) } }
            }
            if message.text.isEmpty && !mine { Text("…") }
            else if !message.text.isEmpty { Text(Self.markdown(message.text)).textSelection(.enabled) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .foregroundStyle(mine ? Color.white : Look.text)
        .background { shape.fill(mine ? Look.accent : Look.surface) }
        .overlay { shape.strokeBorder(Look.border).allowsHitTesting(false) }
        .frame(maxWidth: 620, alignment: mine ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// 道具を使った記録
struct ToolCard: View {
    let message: StoredMessage
    @State private var open = false
    var body: some View {
        let use = message.toolUse
        let (icon, color): (String, Color) = switch use?.status {
        case .done: ("checkmark.circle", Look.green)
        case .denied: ("hand.raised", Look.amber)
        default: ("exclamationmark.triangle", Look.pink)
        }
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 6) {
                if let d = use?.diff, !d.isEmpty { DiffText(diff: d) }
                ScrollView { Text(message.text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 220)
            }.padding(.top, 4)
        } label: {
            Label(use?.summary ?? message.toolName ?? "tool", systemImage: icon).font(.caption).foregroundStyle(color).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Look.inset))
        .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DiffText: View {
    let diff: String
    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(diff.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line).font(.caption.monospaced())
                        .foregroundStyle(line.hasPrefix("+") && !line.hasPrefix("+++") ? Look.green : line.hasPrefix("-") && !line.hasPrefix("---") ? Look.pink : Look.text)
                }
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 240).padding(6).background(RoundedRectangle(cornerRadius: 8).fill(Look.surface))
    }
}

/// 道具を使う前の許可
struct ApprovalCard: View {
    let pending: PendingApproval
    let answer: (ApprovalDecision) -> Void
    var body: some View {
        let r = pending.request
        VStack(alignment: .leading, spacing: 8) {
            Label(L("許可が必要です", "Approval needed"), systemImage: "hand.raised.fill").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(Look.amber)
            Text(r.summary).textSelection(.enabled)
            Text(r.risk.explain).font(.caption).foregroundStyle(Look.soft)
            if let d = r.detail, !d.isEmpty {
                if d.hasPrefix("--- ") { DiffText(diff: d) }
                else { ScrollView { Text(d).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 160).padding(6).background(RoundedRectangle(cornerRadius: 8).fill(Look.surface)) }
            }
            HStack {
                Button(L("断る", "Deny")) { answer(.deny) }.buttonStyle(PillButton()).keyboardShortcut(.cancelAction)
                Spacer()
                if r.risk != .memory { Button(L("この会話では許す", "Allow for this chat")) { answer(.allowForConversation) }.buttonStyle(PillButton()) }
                Button(L("許す", "Allow")) { answer(.allow) }.buttonStyle(PillButton(strong: true)).keyboardShortcut(.defaultAction)
            }
        }.glowCard(Look.amber.opacity(0.6))
    }
}

extension ToolRisk {
    var explain: String {
        switch self {
        case .read: L("ファイルを読みます。", "Reads files.")
        case .write: L("ファイルや予定などを変えます。", "Changes files or other data.")
        case .execute: L("コマンドを動かします。書き込みは作業フォルダの中だけです。", "Runs a command. It can write only inside the work folder.")
        case .network: L("Mac の外のネットを使います。", "Uses the internet.")
        case .personal: L("クリップボードやカレンダーなど、あなたの情報を読みます。", "Reads your personal data, such as the clipboard or calendar.")
        case .memory: L("これからの会話のために覚えます。設定の「会話」でいつでも消せます。", "Saves this for future chats. You can delete it any time in Settings → Chat.")
        }
    }
}

/// モデルの管理（読み込む・降ろす・ダウンロード）
struct ModelsSheet: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var repo = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("モデル", "Models")).font(.system(size: 17, weight: .semibold, design: .rounded)).padding([.horizontal, .top], 20).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(state.models) { row($0) }
                        if state.models.isEmpty { Text(L("モデルがありません。下でダウンロードするか、フォルダを選んでください。", "No models yet. Download one below or choose a folder.")).font(.callout).foregroundStyle(Look.soft) }
                        Divider()
                        Picker(L("モデルに使うメモリ", "Memory for models"), selection: $state.config.models.memoryPercent) {
                            ForEach(Array(stride(from: AppConfig.Models.memoryRange.lowerBound, through: AppConfig.Models.memoryRange.upperBound, by: 5)), id: \.self) { p in
                                Text(String(format: L("%d%%（%.0f GB）", "%d%% (%.0f GB)"), p, state.memoryGB * Double(p) / 100)).tag(p)
                            }
                        }.help(L("読み込むモデルの合計の上限。大きくするとスワップが増えやすくなります。", "The total limit for loaded models. Higher values make swap more likely."))
                        HStack {
                            Text(state.folder.path).font(.caption).foregroundStyle(Look.soft).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Button(L("フォルダを選ぶ…", "Choose folder…")) { if let u = chooseFolder(L("モデルのフォルダを選んでください", "Choose the model folder")) { state.config.models.folder = u.path } }.buttonStyle(PillButton())
                        }
                    }.glowCard()
                    VStack(alignment: .leading, spacing: 10) {
                        Label(L("Hugging Face からダウンロード", "Download from Hugging Face"), systemImage: "arrow.down.circle").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(Look.accentText)
                        if let p = state.download {
                            ProgressView(value: p) { Text("\(state.downloadName ?? "") \(Int(p * 100))%").font(.caption) }
                            Button(L("中止", "Cancel")) { state.cancelDownload() }.buttonStyle(PillButton())
                        } else {
                            HStack {
                                TextField(L("作者/モデル名（例：mlx-community/Qwen3-4B-4bit）", "author/model-name (e.g. mlx-community/Qwen3-4B-4bit)"), text: $repo).textFieldStyle(.roundedBorder)
                                Button(L("始める", "Start")) { state.startDownload(repo); repo = "" }.buttonStyle(PillButton(strong: true)).disabled(!AppState.validRepo(repo))
                            }
                        }
                        Text(L("利用条件はモデルごとに違います。道具を使うには、道具呼び出しに対応したモデル（Qwen3・gpt-oss・Gemma など）を選んでください。",
                               "Each model has its own license. To use tools, choose a model that supports tool calling (Qwen3, gpt-oss, Gemma and others)."))
                            .font(.caption).foregroundStyle(Look.soft).fixedSize(horizontal: false, vertical: true)
                    }.glowCard()
                }.padding(.horizontal, 20).padding(.bottom, 12)
            }
            HStack { Spacer(); Button(L("閉じる", "Done")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(PillButton(strong: true)) }.padding(20)
        }
        .frame(width: 600, height: 620)
        .background(Look.canvas).foregroundStyle(Look.text).tint(Look.accent)
    }

    private func row(_ m: ModelInfo) -> some View {
        let s = state.state(of: m), loading = s?.loading == true || state.loadingName == m.name
        return HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(m.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle).help(m.name)
                HStack(spacing: 6) {
                    Text(String(format: "%.1f GB", m.gb))
                    if loading { Text(L("読み込み中…", "Loading…")).foregroundStyle(Look.amber) }
                    else if let s { Text(s.busy ? L("使用中", "In use") : L("読み込み済み", "Loaded")).foregroundStyle(Look.green); if s.vision { Image(systemName: "photo").accessibilityLabel(L("画像も読む", "Reads images")) } }
                }.font(.caption).foregroundStyle(Look.soft)
            }
            Spacer()
            Menu {
                Picker(L("読み込み方", "Load as"), selection: Binding(get: { state.visionModes[m.name] ?? .auto }, set: { state.visionModes[m.name] = $0 })) {
                    ForEach(VisionMode.allCases) { Text($0.title).tag($0) }
                }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("モデルの設定", "Model options"))
                .help(L("画像を読む形で読み込むか（次に読み込むときから）", "Whether to load with image support (from the next load)"))
            if loading { ProgressView().controlSize(.small) }
            else if s != nil { Button(L("降ろす", "Unload")) { Task { await state.unload(m) } }.buttonStyle(PillButton(strong: true)) }
            else {
                Button(L("使う", "Use")) { Task { await state.load(m) } }.buttonStyle(PillButton()).disabled(state.loadingName != nil || !state.fits(m))
                    .help(state.fits(m) ? "" : L("モデルに使うメモリの上限より大きいです", "Larger than the memory limit for models"))
            }
        }
    }
}
