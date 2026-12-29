import AgentCore
import AppKit
import LisorizonEngine
import ServerCore
import SwiftUI
import UniformTypeIdentifiers

/// 本画面。Mac のふつうの作り（左の欄・上の帯・会話）に、藤色と夜空の差し色を少しだけ入れる
struct MainView: View {
    @Bindable var state: AppState
    @Binding var licenses: Bool
    @State private var draft = ""
    @State private var showModels = false
    @State private var renaming: ConversationHeader?
    @State private var newTitle = ""
    @State private var dropping = false
    @State private var editingProject: Project?
    @FocusState private var writing: Bool

    var body: some View {
        NavigationSplitView {
            Sidebar(state: state, showModels: $showModels, licenses: $licenses, renaming: $renaming, newTitle: $newTitle, editingProject: $editingProject, writing: $writing)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            switch state.page { case .create: CreateView(state: state); case .train: TrainView(state: state); case .chat: chat }
        }
        .tint(Look.accent)
        .sheet(isPresented: $showModels) { ModelsSheet(state: state) }
        .sheet(item: $editingProject) { ProjectEditor(state: state, project: $0) }
        .alert(L("お知らせ", "Notice"), isPresented: Binding(get: { state.error != nil }, set: { if !$0 { state.error = nil } })) {
            Button("OK") { state.error = nil }
        } message: { Text(state.error ?? "") }
        .alert(L("会話の名前", "Rename conversation"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L("名前", "Name"), text: $newTitle)
            Button(L("変える", "Rename")) { if let r = renaming { state.rename(r.id, newTitle) }; renaming = nil }
            Button(L("やめる", "Cancel"), role: .cancel) { renaming = nil }
        }
    }

    // MARK: 会話

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if let s = state.current.summary, !s.isEmpty { SummaryCard(summary: s) }
                    ForEach(state.current.messages.filter { !$0.compacted }) { MessageView(message: $0, actions: actions).id($0.id) }
                    if state.generating { StatusLine(state: state).id("status") }
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, 28).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .overlay { if state.current.messages.isEmpty { welcome } }
            .onChange(of: state.current.messages.last?.text) { scrollDown(proxy) }
            .onChange(of: state.current.messages.count) { scrollDown(proxy) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if let a = state.approval { ApprovalCard(pending: a) { state.answer($0) } }
                PlanBar(state: state)
                SkillSuggestions(skills: state.toolContext(state.current).skills, draft: draft) { draft = "/\($0.name) "; writing = true }
                composer
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 20).padding(.bottom, 16).padding(.top, 6)
            .frame(maxWidth: .infinity)
        }
        .background(Look.canvas)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .defaultFocus($writing, true)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in state.attach([url]) } } }
            }
            return true
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Look.accent.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(10).allowsHitTesting(false)
            }
        }
    }

    private var actions: MessageActions {
        MessageActions(enabled: !state.generating, hasFiles: { state.hasCheckpoints(from: $0) },
                       resend: { state.rewind($0, text: $1, restore: $2) }, restore: { state.restoreFiles($0) })
    }

    private var title: String {
        state.current.title.isEmpty ? (state.current.mode == .work ? L("新しい作業", "New Work Session") : L("新しい会話", "New Chat")) : state.current.title
    }
    private var subtitle: String {
        let project = state.project(state.current.project).map { "▸ " + $0.name }
        guard state.current.mode == .work else { return project ?? "" }
        let w = state.current.workspace.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? L("作業フォルダが決まっていません", "No work folder")
        return [project, w].compactMap { $0 }.joined(separator: "  ")
    }

    private func scrollDown(_ proxy: ScrollViewProxy) {
        if state.generating { proxy.scrollTo("status", anchor: .bottom) }
        else if let id = state.current.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
    }

    // MARK: 上の帯

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) { modelMenu }
        ToolbarItemGroup(placement: .primaryAction) {
            ContextMeter(state: state)
            let toolsOn = state.current.tools ?? state.config.agent.tools
            Toggle(isOn: Binding(get: { toolsOn }, set: { state.current.tools = $0 })) {
                Label(L("道具", "Tools"), systemImage: "wrench.and.screwdriver")
            }
            .help(L("道具を使う（ファイル・計算・カレンダーなど）", "Use tools (files, calculator, calendar…)")).disabled(state.generating)
            Menu {
                Picker(L("許す範囲", "Approval"), selection: Binding(get: { state.current.approval ?? state.config.agent.approval }, set: { state.current.approval = $0 })) {
                    ForEach(ApprovalMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if state.current.mode == .work {
                    Divider()
                    Button(L("作業フォルダを変える…", "Change Work Folder…")) { if let u = chooseFolder() { state.setWorkspace(u) } }.disabled(state.generating)
                    Button(L("変更を点検してもらう", "Review Changes")) { state.review() }.disabled(state.generating || state.current.workspace == nil)
                }
                Divider()
                Button(L("会話を今すぐ要約して縮める", "Summarize and Shorten Now")) { state.compactNow() }
                    .disabled(state.generating || state.current.messages.filter { !$0.compacted }.count <= 2)
                Divider()
                Menu(L("プロジェクトに入れる", "Move to Project")) {
                    Picker(L("プロジェクト", "Project"), selection: Binding(get: { state.current.project }, set: { state.move(state.current.id, to: $0) })) {
                        Text(L("プロジェクトなし", "No project")).tag(UUID?.none)
                        ForEach(state.config.projects) { Text($0.name).tag(Optional($0.id)) }
                    }.pickerStyle(.inline)
                }.disabled(state.generating || state.config.projects.isEmpty)
                Menu(L("会話を書き出す", "Export Conversation")) {
                    Button(L("Markdown で書き出す…", "Export as Markdown…")) { state.exportMarkdown() }
                    Button(L("Markdown をコピー", "Copy as Markdown")) { state.copyMarkdown() }
                }.disabled(state.current.messages.isEmpty)
            } label: { Label(L("この会話の設定", "Options"), systemImage: "ellipsis.circle") }
            .help(L("この会話の設定", "Options for this conversation"))
        }
    }

    /// モデルを選ぶ。読み込んだものだけを並べ、管理は別の窓で行う
    private var modelMenu: some View {
        let ready = state.chatReady
        let name = state.loadingName.map { L("\($0) を読み込み中…", "Loading \($0)…") } ?? state.chatModel ?? L("モデルを選ぶ", "Choose a Model")
        return Menu {
            if !ready.isEmpty {
                Picker(L("モデル", "Model"), selection: Binding(get: { state.chatModel ?? "" }, set: { state.chatModel = $0 })) {
                    ForEach(ready, id: \.name) { m in
                        if m.vision { Label(m.name, systemImage: "photo") } else { Text(m.name) }
                    }
                }.pickerStyle(.inline)
                Divider()
            }
            Button(L("モデルを管理…", "Manage Models…")) { showModels = true }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "sparkle").foregroundStyle(Look.accent)
                Text(name).lineLimit(1)
            }
        }
        .menuIndicator(.visible)
        .fixedSize()
        .disabled(state.generating)
        .help(L("会話で使うモデル", "The model for this chat"))
    }

    // MARK: 何もないとき

    private var welcome: some View {
        VStack(spacing: 14) {
            StarField(count: 26).frame(width: 300, height: 90).overlay {
                if let logo = Splash.logo {
                    Image(nsImage: logo).renderingMode(.template).resizable().scaledToFit().frame(width: 210)
                        .foregroundStyle(LinearGradient(colors: [Look.accent, Look.lilac], startPoint: .leading, endPoint: .trailing))
                        .opacity(0.9)
                }
            }
            .accessibilityHidden(true)
            Text(state.chatModel == nil ? L("モデルを選ぶと始められます", "Choose a model to begin")
                 : state.current.mode == .work ? L("このフォルダで、何をしましょう？", "What should we do in this folder?") : L("何でも話しかけてください", "How can I help?"))
                .font(.title2.weight(.semibold))
            Text(state.current.mode == .work
                 ? L("ファイルを読み書きし、コマンドで確かめます。変える前にはたずねます。", "I can read and edit files and run commands. I'll ask before changing anything.")
                 : L("Mac が熱くなったら、自分でゆっくりになります。", "I slow down by myself when your Mac gets warm."))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if state.chatModel == nil {
                Button(L("モデルを選ぶ…", "Choose a Model…")) { showModels = true }.buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
            }
        }
        .frame(maxWidth: 440).padding(.bottom, 80)
    }

    // MARK: 入力欄

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let canSend = state.chatModel != nil && !(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.attachments.isEmpty)
        return VStack(alignment: .leading, spacing: 8) {
            if !state.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(state.attachments) { a in
                            HStack(spacing: 5) {
                                Image(systemName: a.kind == .image ? "photo" : "doc.text").foregroundStyle(.secondary)
                                Text(a.name).lineLimit(1)
                                Button { state.attachments.removeAll { $0.id == a.id } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                    .buttonStyle(.plain).accessibilityLabel(L("外す", "Remove"))
                            }
                            .font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(.quaternary.opacity(0.6)))
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                Button { pickFiles() } label: { Image(systemName: "plus").font(.system(size: 15, weight: .medium)).frame(width: 26, height: 26) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(L("ファイルを添える（文・PDF・画像）", "Attach files (text, PDF, images)")).accessibilityLabel(L("ファイルを添える", "Attach files"))
                TextField(state.current.mode == .work ? L("してほしい作業（/ でスキル）", "Describe a task (/ for skills)") : L("メッセージ（/ でスキル）", "Message (/ for skills)"), text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.body).lineLimit(1...10).focused($writing).onSubmit(submit)
                    .padding(.vertical, 4)
                Button { dictate() } label: { Image(systemName: "mic").font(.system(size: 15, weight: .medium)).frame(width: 26, height: 26) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(L("声で入力（Mac の音声入力。Fn キーを 2 回押しても使えます）", "Voice typing (macOS Dictation; pressing Fn twice also works)"))
                    .accessibilityLabel(L("声で入力", "Voice typing"))
                if state.generating {
                    Button { state.stop() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 26)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(".", modifiers: .command)
                        .help(L("止める（⌘.）", "Stop (⌘.)")).accessibilityLabel(L("止める", "Stop"))
                } else {
                    Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 26)) }
                        .buttonStyle(.plain).foregroundStyle(canSend ? Look.accent : Color.secondary.opacity(0.4))
                        .disabled(!canSend).help(L("送る（Return）", "Send (Return)")).accessibilityLabel(L("送る", "Send"))
                }
            }
        }
        .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 8)
        .background { shape.fill(Look.surface).shadow(color: .black.opacity(0.06), radius: 10, y: 3) }
        .overlay { shape.strokeBorder(writing ? Look.accent.opacity(0.45) : Color.primary.opacity(0.1), lineWidth: writing ? 1.2 : 0.8).allowsHitTesting(false) }
        .animation(.easeOut(duration: 0.15), value: writing)
    }

    private func submit() {
        guard state.chatModel != nil, !state.generating else { return }
        guard !(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.attachments.isEmpty) else { return }
        state.send(draft); draft = ""
    }
    /// Mac の音声入力を始める（入力欄に字が入る）
    private func dictate() {
        writing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if !NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil) {
                state.error = L("音声入力を始められませんでした。システム設定の「キーボード」で音声入力をオンにしてください。",
                                "Could not start Dictation. Turn on Dictation in System Settings → Keyboard.")
            }
        }
    }
    private func pickFiles() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseFiles = true; p.canChooseDirectories = false
        if p.runModal() == .OK { state.attach(p.urls) }
    }
}

// MARK: 左の欄

private struct Sidebar: View {
    @Bindable var state: AppState
    @Binding var showModels: Bool
    @Binding var licenses: Bool
    @Binding var renaming: ConversationHeader?
    @Binding var newTitle: String
    @Binding var editingProject: Project?
    var writing: FocusState<Bool>.Binding
    @State private var protection = false
    @Environment(\.openSettings) private var openSettings

    private func place(_ p: AppState.Page, _ title: String, _ icon: String) -> some View {
        Button { state.page = p } label: { Label(title, systemImage: icon) }
            .buttonStyle(.plain).foregroundStyle(state.page == p ? AnyShapeStyle(Look.accentText) : AnyShapeStyle(.primary))
            .accessibilityAddTraits(state.page == p ? .isSelected : [])
    }

    var body: some View {
        List(selection: Binding(get: { state.page == .chat ? state.current.id : nil }, set: { if let id = $0 { state.open(id) } })) {
            Section {
                place(.create, L("画像・動画をつくる", "Create"), "photo.on.rectangle.angled")
                place(.train, L("学習", "Training"), "graduationcap")
            }
            ForEach(state.config.projects) { p in
                let rows = state.conversations.filter { $0.project == p.id }
                Section {
                    ForEach(rows) { row($0) }
                } header: {
                    HStack {
                        Label(p.name, systemImage: "folder.badge.person.crop").lineLimit(1)
                        Spacer()
                        Menu {
                            Button(L("このプロジェクトで新しい会話", "New Chat in This Project")) { state.newConversation(.chat, project: p.id); writing.wrappedValue = true }
                            Button(L("このプロジェクトで新しい作業…", "New Work Session in This Project…")) {
                                if let u = chooseFolder() { state.newConversation(.work, workspace: u, project: p.id); writing.wrappedValue = true }
                            }
                            Divider()
                            Button(L("プロジェクトを直す…", "Edit Project…")) { editingProject = p }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(L("プロジェクトの操作", "Project actions"))
                    }
                }
            }
            ForEach(groups, id: \.0) { title, rows in
                Section(title) {
                    ForEach(rows) { row($0) }
                }
            }
        }
        .listStyle(.sidebar)
        .disabled(state.generating)
        .searchable(text: $state.query, placement: .sidebar, prompt: L("会話を探す", "Search"))
        .overlay {
            if state.conversations.isEmpty {
                Text(state.query.isEmpty ? L("会話はまだありません", "No Chats Yet") : L("見つかりませんでした", "No Results"))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .toolbar {
            ToolbarItem {
                Menu {
                    Button(L("新しい会話", "New Chat")) { state.newConversation(.chat); writing.wrappedValue = true }
                    Button(L("新しい作業…", "New Work Session…")) { if let u = chooseFolder() { state.newConversation(.work, workspace: u); writing.wrappedValue = true } }
                    Divider()
                    Button(L("新しいプロジェクト…", "New Project…")) {
                        if let id = state.addProject(L("新しいプロジェクト", "New project")), let p = state.project(id) { editingProject = p }
                    }
                } label: {
                    Label(L("新しい会話", "New Chat"), systemImage: "square.and.pencil")
                } primaryAction: {
                    state.newConversation(.chat); writing.wrappedValue = true
                }
                .disabled(state.generating)
                .help(L("新しい会話（⌘N）。長押しで作業も選べます", "New chat (⌘N). Hold for a work session"))
            }
        }
    }

    private func row(_ h: ConversationHeader) -> some View {
        Label {
            Text(h.title.isEmpty ? L("（無題）", "(Untitled)") : h.title).lineLimit(1)
        } icon: {
            Image(systemName: h.mode == .work ? "folder" : "bubble.left")
        }
        .tag(h.id)
        .contextMenu {
            Button(L("名前を変える…", "Rename…")) { newTitle = h.title; renaming = h }
            if !state.config.projects.isEmpty {
                Menu(L("プロジェクトに入れる", "Move to Project")) {
                    ForEach(state.config.projects) { p in Button(p.name) { state.move(h.id, to: p.id) }.disabled(h.project == p.id) }
                    if h.project != nil { Divider(); Button(L("プロジェクトから出す", "Remove from Project")) { state.move(h.id, to: nil) } }
                }
            }
            Divider()
            Button(L("消す", "Delete"), role: .destructive) { state.delete(h.id) }
        }
    }

    /// 今日・昨日・過去 7 日間・それ以前に分ける（プロジェクトに入っていない会話）
    private var groups: [(String, [ConversationHeader])] {
        let cal = Calendar.current, now = Date()
        let today = cal.startOfDay(for: now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!, week = cal.date(byAdding: .day, value: -7, to: today)!
        var out: [(String, [ConversationHeader])] = [
            (L("今日", "Today"), []), (L("昨日", "Yesterday"), []), (L("過去 7 日間", "Previous 7 Days"), []), (L("それ以前", "Older"), []),
        ]
        let projects = Set(state.config.projects.map(\.id))
        for h in state.conversations where h.project.map({ !projects.contains($0) }) ?? true {
            let i = h.updated >= today ? 0 : h.updated >= yesterday ? 1 : h.updated >= week ? 2 : 3
            out[i].1.append(h)
        }
        return out.filter { !$0.1.isEmpty }
    }

    /// 左の欄の下：保護の様子と、モデル・設定
    private var footer: some View {
        let d = state.decision
        let color = d.isHalted ? Look.pink : d.duty < 0.999 ? Look.amber : Look.green
        return VStack(spacing: 0) {
            if let stage = state.updateStage { UpdateCard(state: state, stage: stage).padding(.horizontal, 10).padding(.bottom, 8) }
            if let u = state.update {
                Button { state.openRelease(u) } label: {
                    Label(L("新しい版 \(u.version) を入手", "Get Version \(u.version)"), systemImage: "arrow.down.circle.fill")
                        .font(.callout.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Look.accent.opacity(0.12)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Look.accentText)
                .padding(.horizontal, 10).padding(.bottom, 8)
                .help(L("ダウンロードのページを開きます", "Opens the download page"))
            }
            Divider()
            HStack(spacing: 8) {
                Button { protection.toggle() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: d.isHalted ? "pause.circle.fill" : "shield.lefthalf.filled").foregroundStyle(color)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(d.isHalted ? L("保護のため停止中", "Paused") : d.duty < 0.999 ? L("速さ \(Int(d.duty * 100))%", "Speed \(Int(d.duty * 100))%") : L("全速", "Full Speed"))
                                .font(.callout.weight(.medium))
                            Text(state.reading.chipC.map { String(format: L("チップ %.0f℃", "Chip %.0f℃"), $0) } ?? L("Mac の保護", "Mac Protection"))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $protection, arrowEdge: .top) { ProtectionView(state: state).padding(16).frame(width: 290) }
                .help(L("Mac の保護の様子", "Mac protection status"))
                Button { showModels = true } label: { Image(systemName: "shippingbox") }.buttonStyle(.borderless)
                    .help(L("モデル", "Models")).accessibilityLabel(L("モデル", "Models"))
                Button { openSettings() } label: { Image(systemName: "gearshape") }.buttonStyle(.borderless)
                    .help(L("設定（⌘,）", "Settings (⌘,)")).accessibilityLabel(L("設定", "Settings"))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

/// 飾りの星。動かさない（飾りのために Mac を働かせない）
struct StarField: View {
    var count = 40
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Canvas { c, size in
            for i in 0..<count {
                let r = 0.6 + 1.2 * pow(Star.unit(i, 3), 3)
                c.opacity = 0.25 + 0.55 * Star.unit(i, 4)
                c.fill(Path(ellipseIn: CGRect(x: Star.unit(i, 1) * size.width, y: Star.unit(i, 2) * size.height, width: r * 2, height: r * 2)),
                       with: .color(scheme == .dark ? Color.white : Look.accent.opacity(0.7)))
            }
        }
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

/// 会話の長さ：小さな丸い目盛り。詳しくは押して見る
struct ContextMeter: View {
    @Bindable var state: AppState
    @State private var open = false
    var body: some View {
        let task: TaskKind = state.current.mode == .work ? .work : .chat
        if let limit = state.usage?.limit ?? (task == .work ? state.limits?.work : state.limits?.chat) {
            let used = state.usage?.prompt ?? 0
            let ratio = min(1, Double(used) / Double(max(limit, 1)))
            Button { open.toggle() } label: {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.12), lineWidth: 2.5)
                    Circle().trim(from: 0, to: max(0.02, ratio)).stroke(ratio > 0.8 ? Look.amber : Look.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }.frame(width: 15, height: 15).padding(.horizontal, 3)
            }
            .help(L("会話の長さ \(fmt(used)) / \(fmt(limit))", "Conversation length \(fmt(used)) / \(fmt(limit))"))
            .accessibilityLabel(L("会話の長さ", "Conversation length")).accessibilityValue("\(fmt(used)) / \(fmt(limit))")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("会話の長さ", "Conversation Length")).font(.headline)
                    Gauge(value: ratio) { EmptyView() }.gaugeStyle(.linearCapacity).tint(ratio > 0.8 ? Look.amber : Look.accent)
                    Text(L("\(fmt(used)) / \(fmt(limit)) 字句", "\(fmt(used)) / \(fmt(limit)) tokens")).font(.callout.monospacedDigit())
                    if let s = state.speed { Text(String(format: L("最後の返事：%.1f 字句/秒", "Last reply: %.1f tok/s"), s)).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                    Text(L("上限に近づくと、それまでの会話を要約して縮めます。", "Near the limit, earlier messages are summarized."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(14).frame(width: 250)
            }
        }
    }
    private func fmt(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
}

struct StatusLine: View {
    @Bindable var state: AppState
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if state.decision.isHalted {
                Label(L("保護のため一時停止中", "Paused for protection"), systemImage: "pause.circle").font(.callout).foregroundStyle(Look.pink)
            }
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
            Text(summary).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        } label: {
            Label(L("ここより前の会話は要約しました", "Earlier messages were summarized"), systemImage: "text.append").font(.callout).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

/// 自分の発言は藤色の吹き出し、AI の返事は吹き出しなしの文章
struct MessageView: View {
    let message: StoredMessage
    var actions: MessageActions?
    @State private var hover = false
    @State private var editing = false
    @State private var draft = ""
    var body: some View {
        switch message.role {
        case "user": mine
        case "tool": ToolCard(message: message)
        default:
            if !(message.text.isEmpty && message.thinking.isEmpty && !message.toolCalls.isEmpty) { reply }
        }
    }

    private var mine: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty { attachments }
            if let k = message.skill {
                Label("/" + k.name, systemImage: "book.pages").font(.caption.monospaced()).foregroundStyle(Look.accentText)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Look.accent.opacity(0.1)))
                    .help(L("スキル", "Skill"))
            }
            if editing, let a = actions { editor(a) }
            else if !message.text.isEmpty {
                Text(Self.markdown(message.text)).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Look.bubble))
            }
            if let a = actions, !editing {
                UserMessageTools(message: message, actions: a, editing: $editing, draft: $draft)
                    .opacity(hover ? 1 : 0).animation(.easeOut(duration: 0.12), value: hover)
            }
        }
        .frame(maxWidth: 560, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private func editor(_ a: MessageActions) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextField("", text: $draft, axis: .vertical).textFieldStyle(.plain).lineLimit(1...12)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Look.accent.opacity(0.5)))
            HStack {
                Button(L("やめる", "Cancel")) { editing = false }
                Button(L("送る", "Send")) {
                    editing = false
                    UserMessageTools(message: message, actions: a, editing: $editing, draft: $draft).go(draft)
                }
                .buttonStyle(.borderedProminent).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.attachments.isEmpty)
            }.controlSize(.small)
        }
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !message.thinking.isEmpty {
                DisclosureGroup {
                    Text(message.thinking).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 2)
                } label: { Label(L("考えた過程", "Thinking"), systemImage: "sparkle").font(.callout).foregroundStyle(.secondary) }
            }
            if !message.attachments.isEmpty { attachments }
            if message.text.isEmpty { ProgressView().controlSize(.small) }
            else { MarkdownText(text: message.text) }
        }
    }

    private var attachments: some View {
        HStack(spacing: 6) {
            ForEach(message.attachments) { a in
                Label(a.name, systemImage: a.kind == .image ? "photo" : "doc.text").font(.caption).lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(Capsule().fill(.quaternary.opacity(0.6)))
            }
        }
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// 道具を使った記録。ふだんは小さな 1 行で、押すと中身が開く
struct ToolCard: View {
    let message: StoredMessage
    @State private var open = false
    var body: some View {
        let use = message.toolUse
        let (icon, color): (String, Color) = switch use?.status {
        case .done: ("checkmark.circle.fill", Look.green)
        case .denied: ("hand.raised.fill", Look.amber)
        default: ("exclamationmark.triangle.fill", Look.pink)
        }
        if message.toolName == "update_plan", use?.status == .done, !UpdatePlanTool.parse(message.text).isEmpty {
            PlanList(text: message.text)
                .padding(10).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.35)))
        } else {
            card(use, icon, color)
        }
    }

    private func card(_ use: ToolUse?, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: icon).foregroundStyle(color)
                    Text(use?.summary ?? message.toolName ?? "tool").lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.tertiary)
                }
                .font(.callout).foregroundStyle(.secondary).contentShape(Rectangle())
            }.buttonStyle(.plain)
            ForEach(use?.images ?? [], id: \.self) { path in
                let url = URL(fileURLWithPath: path)
                if url.pathExtension == "mp4", FileManager.default.fileExists(atPath: path) {
                    MoviePlayer(url: url).frame(maxWidth: 420, minHeight: 240, maxHeight: 420)
                        .clipShape(.rect(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel(use?.summary ?? L("つくった動画", "Created video"))
                } else if FileManager.default.fileExists(atPath: path) {
                    Thumbnail(url: url, side: 1024, fill: false).frame(maxWidth: 420, minHeight: 240, maxHeight: 420)
                        .clipShape(.rect(cornerRadius: 12, style: .continuous))
                        .contextMenu { ImageActions(url: url) }
                        .accessibilityLabel(use?.summary ?? L("つくった画像", "Created image"))
                } else {
                    Label(L("ファイルがありません", "The file is gone"), systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                }
            }
            if open {
                if let d = use?.diff, !d.isEmpty { DiffText(diff: d) }
                ScrollView { Text(message.text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                    .frame(maxHeight: 220).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
            }
        }
    }
}

struct DiffText: View {
    let diff: String
    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(diff.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    let add = line.hasPrefix("+") && !line.hasPrefix("+++"), del = line.hasPrefix("-") && !line.hasPrefix("---")
                    Text(line.isEmpty ? " " : line).font(.caption.monospaced())
                        .foregroundStyle(add ? Look.green : del ? Look.pink : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(add ? Look.green.opacity(0.1) : del ? Look.pink.opacity(0.1) : .clear)
                }
            }.textSelection(.enabled).padding(8)
        }.frame(maxHeight: 240).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

/// 道具を使う前の許可
struct ApprovalCard: View {
    let pending: PendingApproval
    let answer: (ApprovalDecision) -> Void
    var body: some View {
        let r = pending.request
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "hand.raised.fill").font(.title3).foregroundStyle(Look.amber)
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.summary).font(.body.weight(.medium)).textSelection(.enabled)
                    Text(r.risk.explain).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let d = r.detail, !d.isEmpty {
                if d.hasPrefix("--- ") { DiffText(diff: d) }
                else {
                    ScrollView { Text(d).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                        .frame(maxHeight: 160).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
                }
            }
            HStack {
                Button(L("断る", "Deny")) { answer(.deny) }.keyboardShortcut(.cancelAction)
                Spacer()
                if r.risk != .memory { Button(L("この会話では許す", "Allow for This Chat")) { answer(.allowForConversation) } }
                Button(L("許す", "Allow")) { answer(.allow) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }
        .padding(14)
        .background { shape.fill(Look.surface).shadow(color: .black.opacity(0.08), radius: 12, y: 4) }
        .overlay { shape.strokeBorder(Look.amber.opacity(0.35)).allowsHitTesting(false) }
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
        VStack(spacing: 0) {
            Form {
                Section {
                    if state.models.isEmpty {
                        Text(L("モデルがありません。下でダウンロードするか、フォルダを選んでください。", "No models yet. Download one below or choose a folder."))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(state.models) { row($0) }
                } header: {
                    Text(L("モデル", "Models"))
                } footer: {
                    Text(L("道具を使うには、道具呼び出しに対応したモデル（Qwen3・gpt-oss・Gemma など）を選んでください。", "To use tools, choose a model that supports tool calling (Qwen3, gpt-oss, Gemma and others)."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(L("Hugging Face からダウンロード", "Download from Hugging Face")) {
                    if let p = state.download {
                        HStack {
                            ProgressView(value: p) { Text(state.downloadName ?? "").font(.callout) } currentValueLabel: { Text("\(Int(p * 100))%").monospacedDigit() }
                            Button(L("中止", "Cancel")) { state.cancelDownload() }
                        }
                    } else {
                        HStack {
                            TextField(L("作者/モデル名", "author/model-name"), text: $repo, prompt: Text(verbatim: "mlx-community/Qwen3-4B-4bit")).labelsHidden()
                            Button(L("ダウンロード", "Download")) { state.startDownload(repo); repo = "" }.disabled(!AppState.validRepo(repo))
                        }
                    }
                }
                Section(L("場所とメモリ", "Location and Memory")) {
                    LabeledContent(L("フォルダ", "Folder")) {
                        HStack {
                            Text((state.folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                            Button(L("選ぶ…", "Choose…")) { if let u = chooseFolder(L("モデルのフォルダを選んでください", "Choose the model folder")) { state.config.models.folder = u.path } }
                        }
                    }
                    Picker(L("モデルに使うメモリ", "Memory for models"), selection: $state.config.models.memoryPercent) {
                        ForEach(Array(stride(from: AppConfig.Models.memoryRange.lowerBound, through: AppConfig.Models.memoryRange.upperBound, by: 5)), id: \.self) { p in
                            Text(String(format: L("%d%%（%.0f GB）", "%d%% (%.0f GB)"), p, state.memoryGB * Double(p) / 100)).tag(p)
                        }
                    }.help(L("読み込むモデルの合計の上限。大きくするとスワップが増えやすくなります。", "The total limit for loaded models. Higher values make swap more likely."))
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(L("利用条件はモデルごとに違います。", "Each model has its own license.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("完了", "Done")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.padding(16)
        }
        .frame(width: 560, height: 600)
        .tint(Look.accent)
    }

    private func row(_ m: ModelInfo) -> some View {
        let s = state.state(of: m), loading = s?.loading == true || state.loadingName == m.name
        return HStack(spacing: 10) {
            Circle().fill(loading ? Look.amber : s != nil ? Look.green : Color.secondary.opacity(0.25)).frame(width: 7, height: 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.name).lineLimit(1).truncationMode(.middle).help(m.name)
                HStack(spacing: 6) {
                    Text(String(format: "%.1f GB", m.kind.isMedia ? PoolPlanner.cost(m.gb) : m.gb))
                    if m.kind == .embedding { Text(L("埋め込み・API の /v1/embeddings", "Embedding · API /v1/embeddings")).help(L("文を意味の数の並びにするモデルです。会話には使わず、大きいモデルの隣に置けます。", "Turns text into vectors. Not used for chat; it can stay loaded next to a large model.")) }
                    if m.kind == .image { Text(L("画像をつくる・使う間だけ読み込む", "Creates images · loaded only while in use")) }
                    if m.kind == .video { Text(L("動画をつくる・使う間だけ読み込む", "Creates videos · loaded only while in use")) }
                    if state.isLarge(m) { Text(L("大きいモデル・ほかと並べない", "Large · runs alone")).help(L("Mac のメモリの 40% 以上を使うので、読み込むときはほかのモデルを降ろします。", "Uses 40% or more of your Mac's memory, so other models are unloaded when it loads.")) }
                    if loading { Text(L("読み込み中…", "Loading…")) }
                    else if let s { Text(s.busy ? L("使用中", "In use") : L("読み込み済み", "Loaded")); if s.vision { Image(systemName: "photo").accessibilityLabel(L("画像も読む", "Reads images")) } }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if m.kind.isMedia { Button(L("つくる…", "Create…")) { state.studio.mode = m.kind == .video ? .video : .image; state.page = .create; dismiss() }.disabled(!state.fits(m)) }
            else { controls(m, s, loading) }
        }
    }

    @ViewBuilder private func controls(_ m: ModelInfo, _ s: LoadedModel?, _ loading: Bool) -> some View {
        Group {
            if m.kind == .chat { Menu {
                Picker(L("読み込み方", "Load as"), selection: Binding(get: { state.visionModes[m.name] ?? .auto }, set: { state.visionModes[m.name] = $0 })) {
                    ForEach(VisionMode.allCases) { Text($0.title).tag($0) }
                }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("モデルの設定", "Model options"))
            .help(L("画像を読む形で読み込むか（次に読み込むときから）", "Whether to load with image support (from the next load)")) }
            if loading { ProgressView().controlSize(.small) }
            else if s != nil { Button(L("降ろす", "Unload")) { Task { await state.unload(m) } } }
            else {
                Button(L("使う", "Use")) { Task { await state.load(m) } }.buttonStyle(.borderedProminent)
                    .disabled(state.loadingName != nil || !state.fits(m))
                    .help(state.fits(m) ? "" : L("モデルに使うメモリの上限より大きいです", "Larger than the memory limit for models"))
            }
        }
    }
}

/// 新しい版の準備ができたことを知らせ、押したら入れ替える
struct UpdateCard: View {
    let state: AppState
    let stage: AppUpdater.Stage
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch stage {
            case .ready(let v), .found(let v):
                Text(L("\(v) の準備ができました", "Version \(v) is ready")).font(.callout.weight(.medium))
                Button(L("更新する", "Update")) { state.updater?.proceed() }.buttonStyle(.borderedProminent).controlSize(.small)
                    .help(L("入れ替えて、アプリを開き直します", "Installs it and reopens the app"))
            case .waiting(let v):
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text(L("作業が終わったら \(v) に更新します", "Updating to \(v) when the current work finishes")).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Look.accent.opacity(0.12)))
    }
}
