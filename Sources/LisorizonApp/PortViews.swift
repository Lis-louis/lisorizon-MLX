import AgentCore
import AppKit
import ServerCore
import SwiftUI
import UniformTypeIdentifiers

// Windows 版 0.1.10 から移した機能の画面の部品

// MARK: 返事の Markdown（表・コード・見出し）

struct MarkdownText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .text(let s):
                    Text(MessageView.markdown(Self.bullets(s))).textSelection(.enabled).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                case .heading(let level, let s):
                    Text(MessageView.markdown(s)).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                        .textSelection(.enabled).padding(.top, 4)
                case .code(let lang, let code): CodeBlock(language: lang, code: code)
                case .table(let rows): TableBlock(rows: rows)
                case .rule: Divider()
                }
            }
        }
    }

    /// 「- 」「* 」の箇条書きを「• 」にする（字下げは残す）
    static func bullets(_ s: String) -> String {
        s.components(separatedBy: "\n").map { line in
            let indent = line.prefix { $0 == " " }
            let rest = line.dropFirst(indent.count)
            if rest.hasPrefix("- ") || rest.hasPrefix("* ") { return indent + "• " + rest.dropFirst(2) }
            return line
        }.joined(separator: "\n")
    }
}

struct CodeBlock: View {
    let language: String
    let code: String
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Label(copied ? L("コピーしました", "Copied") : L("コピー", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption)
                }.buttonStyle(.borderless)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.primary.opacity(0.05))
            ScrollView(.horizontal) {
                Text(code.isEmpty ? " " : code).font(.callout.monospaced()).textSelection(.enabled).fixedSize().padding(10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.45)))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

struct TableBlock: View {
    let rows: [[String]]
    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MessageView.markdown(cell)).font(r == 0 ? .callout.weight(.semibold) : .callout).textSelection(.enabled)
                                .frame(maxWidth: 320, alignment: .leading)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                        }
                    }
                    .background(r == 0 ? Color.primary.opacity(0.06) : r % 2 == 0 ? Color.primary.opacity(0.025) : .clear)
                    if r == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

// MARK: 計画（update_plan）

struct PlanList: View {
    let text: String
    var compact = false
    var body: some View {
        let rows = UpdatePlanTool.parse(text)
        VStack(alignment: .leading, spacing: 4) {
            if !compact {
                Label(L("計画", "Plan") + "（\(rows.filter { $0.mark == "x" }.count)/\(rows.count)）", systemImage: "checklist")
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: r.mark == "x" ? "checkmark.square.fill" : r.mark == ">" ? "arrow.right.square" : "square")
                        .foregroundStyle(r.mark == "x" ? Color.secondary : r.mark == ">" ? Look.accentText : Color.secondary)
                    Text(r.step).font(r.mark == ">" ? .callout.weight(.semibold) : .callout)
                        .foregroundStyle(r.mark == "x" ? Color.secondary : Color.primary)
                        .strikethrough(r.mark == "x", color: .secondary)
                }
            }
        }
    }
}

/// 入力欄の上に出す、いまの計画（作業中だけ）
struct PlanBar: View {
    @Bindable var state: AppState
    var body: some View {
        if state.generating, let t = state.current.messages.last(where: { $0.toolName == "update_plan" && $0.toolUse?.status == .done })?.text,
           !UpdatePlanTool.parse(t).isEmpty {
            PlanList(text: t)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Look.surface).shadow(color: .black.opacity(0.05), radius: 8, y: 2))
        }
    }
}

// MARK: 「/名前」でスキルを選ぶ

struct SkillSuggestions: View {
    let skills: [Skill]
    let draft: String
    let pick: (Skill) -> Void
    var body: some View {
        let list = matches
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(list) { k in
                    Button { pick(k) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "book.pages").foregroundStyle(Look.accent)
                            Text("/" + k.name).font(.callout.monospaced().weight(.medium))
                            Text(k.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.surface).shadow(color: .black.opacity(0.08), radius: 8, y: 2))
        }
    }
    private var matches: [Skill] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let q = draft.dropFirst().lowercased()
        return Array(skills.filter { q.isEmpty || $0.name.lowercased().hasPrefix(q) || $0.name.lowercased().contains(q) }.prefix(6))
    }
}

// MARK: 自分の発言の操作（作り直す・直して送り直す・ファイルを戻す）

struct MessageActions {
    var enabled: Bool
    var hasFiles: (UUID) -> Bool
    /// text が nil なら同じ頼みでもう一度
    var resend: (UUID, String?, Bool) -> Void
    var restore: (UUID) -> Void
}

struct UserMessageTools: View {
    let message: StoredMessage
    let actions: MessageActions
    @Binding var editing: Bool
    @Binding var draft: String
    @State private var askFiles: String??
    @State private var askRestore = false

    var body: some View {
        HStack(spacing: 2) {
            button(L("直して送り直す", "Edit and resend"), "pencil") { draft = message.text; editing = true }
            button(L("作り直す", "Regenerate"), "arrow.clockwise") { go(nil) }
            if actions.hasFiles(message.id) {
                button(L("この頼みより前の状態にファイルを戻す", "Restore files to before this request"), "arrow.uturn.backward.circle") { askRestore = true }
            }
        }
        .disabled(!actions.enabled)
        .confirmationDialog(L("ファイルの変更も戻しますか？", "Also undo the file changes?"),
                            isPresented: Binding(get: { askFiles != nil }, set: { if !$0 { askFiles = nil } })) {
            Button(L("ファイルの変更も戻す", "Also undo file changes")) { if let t = askFiles { actions.resend(message.id, t, true) }; askFiles = nil }
            Button(L("ファイルはそのまま", "Keep files")) { if let t = askFiles { actions.resend(message.id, t, false) }; askFiles = nil }
            Button(L("やめる", "Cancel"), role: .cancel) { askFiles = nil }
        } message: {
            Text(L("この頼みから後で AI が道具で変えたファイルを、この頼みの前の状態に戻せます。コマンドで変わったものは戻せません。",
                   "Files the AI changed with its tools from this request on can be put back as they were before it. Changes made by commands cannot be undone."))
        }
        .confirmationDialog(L("ファイルを戻しますか？", "Restore files?"), isPresented: $askRestore) {
            Button(L("戻す", "Restore")) { actions.restore(message.id) }
            Button(L("やめる", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("この頼みから後で AI が道具で変えたファイルを、この頼みの前の状態に戻します。会話はそのまま残ります。コマンドで変わったものは戻せません。",
                   "Files the AI changed with its tools from this request on are put back as they were before it. The conversation stays. Changes made by commands cannot be undone."))
        }
    }

    /// text が nil なら作り直す。ファイルの控えがあれば、戻すかをたずねる
    func go(_ text: String?) {
        if actions.hasFiles(message.id) { askFiles = .some(text) } else { actions.resend(message.id, text, false) }
    }

    private func button(_ help: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.caption).frame(width: 22, height: 20) }
            .buttonStyle(.borderless).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
    }
}

// MARK: プロジェクト

struct ProjectEditor: View {
    @Bindable var state: AppState
    @State var project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField(L("名前", "Name"), text: $project.name)
                Section(L("このプロジェクトの会話で、いつも AI に渡す指示", "Instructions the AI always gets in this project")) {
                    TextEditor(text: $project.instructions).font(.body).frame(minHeight: 110)
                }
                Section {
                    ForEach(project.files, id: \.self) { f in
                        HStack {
                            Label((f as NSString).lastPathComponent, systemImage: "doc.text").help(f)
                            Spacer()
                            Button { project.files.removeAll { $0 == f } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).accessibilityLabel(L("外す", "Remove"))
                        }
                    }
                    Button(L("資料を足す…", "Add files…")) {
                        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseDirectories = false
                        if p.runModal() == .OK { for u in p.urls where !project.files.contains(u.path) { project.files.append(u.path) } }
                    }
                } header: {
                    Text(L("資料", "Files"))
                } footer: {
                    Text(L("資料（文・PDF）。中身をこのプロジェクトの会話で AI に渡します。", "Reference files (text, PDF). Their text is given to the AI in this project’s chats."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker(L("モデル", "Model"), selection: Binding(get: { project.model ?? "" }, set: { project.model = $0.isEmpty ? nil : $0 })) {
                    Text(L("指定しない", "Don’t specify")).tag("")
                    ForEach(state.models.filter { $0.kind == .chat }) { Text($0.name).tag($0.name) }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button(L("消す（会話は残ります）", "Delete (chats are kept)"), role: .destructive) { confirmDelete = true }
                Spacer()
                Button(L("やめる", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("保存", "Save")) { state.updateProject(project); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }.padding(16)
        }
        .frame(width: 520, height: 560)
        .tint(Look.accent)
        .confirmationDialog(L("このプロジェクトを消しますか？", "Delete this project?"), isPresented: $confirmDelete) {
            Button(L("消す", "Delete"), role: .destructive) { state.deleteProject(project.id); dismiss() }
        } message: { Text(L("会話は消えず、プロジェクトの外に出ます。", "Its chats are kept, outside any project.")) }
    }
}

// MARK: 設定：スキル

struct SkillsPane: View {
    @Bindable var state: AppState
    @State private var creating = false
    @State private var name = ""
    @State private var desc = ""
    @State private var body_ = ""
    @State private var confirm: String?

    var body: some View {
        Section {
            if state.skills.isEmpty { Text(L("スキルはまだありません。", "No skills yet.")).foregroundStyle(.secondary) }
            ForEach(state.skills) { k in
                HStack(alignment: .top) {
                    Toggle(isOn: Binding(get: { state.config.agent.skills[k.name] ?? true }, set: { state.setSkill(k.name, on: $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("/" + k.name).font(.body.monospaced())
                                if k.source == .workspace { Text(L("作業フォルダ", "Work folder")).font(.caption2).padding(.horizontal, 5).background(Capsule().fill(.quaternary)) }
                                if k.hasScripts { Image(systemName: "terminal").font(.caption).foregroundStyle(.secondary).help(L("スクリプトがあります（作業モードで動かせます）", "Has scripts (runnable in work mode)")) }
                            }
                            Text(k.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([k.dir.appending(path: "SKILL.md")]) } label: { Image(systemName: "folder") }
                        .buttonStyle(.plain).help(L("Finder で見る", "Show in Finder"))
                    if k.source == .user {
                        Button { confirm = k.name } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel(L("消す", "Delete"))
                    }
                }
            }
            HStack {
                Button(L("入れる…", "Add…")) {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = true
                    p.allowedContentTypes = [.zip, .folder, UTType(filenameExtension: "md") ?? .plainText, UTType(filenameExtension: "skill") ?? .data]
                    p.message = L("スキル（.zip か SKILL.md）か、スキルのフォルダ（SKILL.md があるところ）", "A skill (.zip or SKILL.md), or a skill folder (with SKILL.md)")
                    if p.runModal() == .OK, let u = p.url { state.importSkill(u) }
                }
                Button(L("新しく作る…", "Create…")) { creating = true }
                Spacer()
                Button(L("探し直す", "Refresh")) { state.refreshSkills() }
            }
        } header: {
            Text(L("スキル", "Skills"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                note(L("スキルは AI への手順書（SKILL.md）です。Claude のスキルと同じ形なので、そのまま入れられます。AI は頼みに合うスキルを自分で読みます。入力欄で「/名前」と打つと、はっきり呼べます。",
                       "Skills are step-by-step guides for the AI (SKILL.md), in the same format as Claude skills. The AI reads a matching skill by itself, or type “/name” in the message box to call one directly."))
                note(L("作業モードでは、作業フォルダの .lisorizon/skills と .claude/skills にあるスキルも使います。スキルの中身は AI への指示になるので、信頼できるものだけを入れてください。",
                       "In work mode, skills in the work folder’s .lisorizon/skills and .claude/skills are used too. A skill’s text becomes instructions for the AI, so add only skills you trust."))
                if !state.config.agent.tools {
                    note(L("いまは「会話で道具を使う」がオフなので、AI は自分でスキルを読みません。「/名前」では使えます。", "Tools are off, so the AI won’t read skills by itself. “/name” still works."))
                }
                note(L("置き場所：", "Location: ") + (Paths.skills.path as NSString).abbreviatingWithTildeInPath)
            }
        }
        .onAppear { state.refreshSkills() }
        .sheet(isPresented: $creating) {
            VStack(spacing: 0) {
                Form {
                    TextField(L("名前（英数字・-・_）", "Name (letters, digits, - and _)"), text: $name)
                    TextField(L("説明（いつ使うか。AI はこれを見て選びます）", "Description (when to use it; the AI picks by this)"), text: $desc)
                    Section(L("手順", "Steps")) { TextEditor(text: $body_).font(.body.monospaced()).frame(minHeight: 200) }
                }.formStyle(.grouped)
                HStack {
                    Spacer()
                    Button(L("やめる", "Cancel")) { creating = false }.keyboardShortcut(.cancelAction)
                    Button(L("作る", "Create")) {
                        if state.createSkill(name: name, description: desc, body: body_) { creating = false; name = ""; desc = ""; body_ = "" }
                    }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!Skill.validName(name.trimmingCharacters(in: .whitespaces)))
                }.padding(16)
            }
            .frame(width: 520, height: 480).tint(Look.accent)
        }
        .confirmationDialog(L("スキル「\(confirm ?? "")」を消しますか？", "Delete the skill “\(confirm ?? "")”?"),
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button(L("消す", "Delete"), role: .destructive) { if let n = confirm { state.deleteSkill(n) }; confirm = nil }
        }
    }
}

// MARK: 設定：フック

struct HooksSection: View {
    @Bindable var state: AppState
    @State private var editing: Hook?
    @State private var isNew = false

    var body: some View {
        Section {
            ForEach(state.config.agent.hooks) { h in
                HStack {
                    Toggle(isOn: Binding(get: { h.enabled }, set: { v in update(h.id) { $0.enabled = v } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(h.event.title + (h.event == .stop || h.tools.isEmpty ? "" : "：\(h.tools)"))
                            Text(h.command).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    Button { isNew = false; editing = h } label: { Image(systemName: "pencil") }.buttonStyle(.plain).accessibilityLabel(L("直す", "Edit"))
                    Button { state.config.agent.hooks.removeAll { $0.id == h.id } } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel(L("消す", "Delete"))
                }
            }
            Button(L("フックを足す…", "Add hook…")) { isNew = true; editing = Hook(command: "") }
        } header: {
            Text(L("フック", "Hooks"))
        } footer: {
            note(L("フックは、道具を使う前・後や返事のあとに、あなたが決めたシェルのコマンド（/bin/sh）を囲いなしで動かします。何が起きたかは標準入力に JSON で渡します。道具の前のフックが終了コード 2 で終わると、その道具は使わず、標準エラーの文を AI に伝えます。",
                   "Hooks run your own shell commands (/bin/sh), outside the sandbox, before or after a tool or when a reply ends. Details arrive as JSON on standard input. If a before-tool hook exits with code 2, the tool is not used and its standard error is told to the AI."))
        }
        .sheet(item: $editing) { h in
            HookEditor(hook: h, isNew: isNew) { saved in
                if let i = state.config.agent.hooks.firstIndex(where: { $0.id == saved.id }) { state.config.agent.hooks[i] = saved }
                else { state.config.agent.hooks.append(saved) }
            }
        }
    }
    private func update(_ id: UUID, _ f: (inout Hook) -> Void) {
        if let i = state.config.agent.hooks.firstIndex(where: { $0.id == id }) { f(&state.config.agent.hooks[i]) }
    }
}

struct HookEditor: View {
    @State var hook: Hook
    let isNew: Bool
    let save: (Hook) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Picker(L("いつ", "When"), selection: $hook.event) { ForEach(HookEvent.allCases, id: \.self) { Text($0.title).tag($0) } }
                if hook.event != .stop {
                    TextField(L("道具（空ならすべて。「,」で区切る。mcp_* のように * も使える）", "Tools (empty = all; comma-separated; * works, e.g. mcp_*)"), text: $hook.tools)
                }
                Section(L("コマンド", "Command")) { TextEditor(text: $hook.command).font(.body.monospaced()).frame(minHeight: 90) }
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button(L("やめる", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("足す", "Add") : L("保存", "Save")) { save(hook); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(hook.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(16)
        }.frame(width: 520, height: 380).tint(Look.accent)
    }
}

extension HookEvent {
    var title: String {
        switch self {
        case .beforeTool: L("道具を使う前", "Before a tool")
        case .afterTool: L("道具を使った後", "After a tool")
        case .stop: L("返事が終わったとき", "When a reply ends")
        }
    }
}

// MARK: 設定：MCP（コマンドか住所）

struct MCPEditor: View {
    @State var server: MCPServer
    let isNew: Bool
    let taken: [String]
    let save: (MCPServer) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var http: Bool
    @State private var args: String
    @State private var env: String
    @State private var headers: String

    init(server: MCPServer, isNew: Bool, taken: [String], save: @escaping (MCPServer) -> Void) {
        _server = State(initialValue: server); self.isNew = isNew; self.taken = taken; self.save = save
        _http = State(initialValue: server.httpURL != nil)
        _args = State(initialValue: server.args.joined(separator: " "))
        _env = State(initialValue: server.env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n"))
        _headers = State(initialValue: server.headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField(L("名前", "Name"), text: $server.name)
                Picker(L("つなぎ方", "Connection"), selection: $http) {
                    Text(L("コマンド（この Mac で動かす）", "A command (runs on this Mac)")).tag(false)
                    Text(L("住所（HTTP）", "An address (HTTP)")).tag(true)
                }.pickerStyle(.radioGroup)
                if http {
                    TextField(L("住所", "Address"), text: Binding(get: { server.url ?? "" }, set: { server.url = $0 }), prompt: Text(verbatim: "https://example.com/mcp"))
                    Section(L("見出し（1 行に 1 つ、名前: 値。API キーなど）", "Headers (one per line, Name: value, e.g. an API key)")) {
                        TextEditor(text: $headers).font(.body.monospaced()).frame(minHeight: 70)
                    }
                } else {
                    TextField(L("コマンド（例：npx）", "Command (e.g. npx)"), text: $server.command)
                    TextField(L("引数（空白で区切る）", "Arguments (space-separated)"), text: $args)
                    Section(L("環境変数（1 行に 1 つ、KEY=値）", "Environment variables (one per line, KEY=value)")) {
                        TextEditor(text: $env).font(.body.monospaced()).frame(minHeight: 70)
                    }
                }
                if let p = problem { Text(p).font(.caption).foregroundStyle(Look.pink) }
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button(L("やめる", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("足す", "Add") : L("保存", "Save")) { save(result); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(problem != nil)
            }.padding(16)
        }.frame(width: 540, height: 460).tint(Look.accent)
    }

    private var result: MCPServer {
        var s = server
        s.name = s.name.trimmingCharacters(in: .whitespaces)
        if http {
            s.command = ""; s.args = []; s.env = [:]
            s.url = s.url?.trimmingCharacters(in: .whitespaces)
            s.headers = Self.pairs(headers, ":")
        } else {
            s.url = nil; s.headers = [:]
            s.args = args.split(separator: " ").map(String.init)
            s.env = Self.pairs(env, "=")
        }
        return s
    }

    private var problem: String? {
        let r = result
        if r.name.isEmpty { return L("名前を入れてください。", "Enter a name.") }
        if taken.contains(r.name) { return L("同じ名前があります。", "That name is taken.") }
        if http {
            let u = (r.url ?? "").lowercased()
            if !(u.hasPrefix("https://") || u.hasPrefix("http://localhost") || u.hasPrefix("http://127.0.0.1")) {
                return L("住所は https:// で始めてください。", "The address must start with https://.")
            }
        } else if r.command.trimmingCharacters(in: .whitespaces).isEmpty { return L("コマンドを入れてください。", "Enter a command.") }
        return nil
    }

    static func pairs(_ text: String, _ sep: Character) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let i = line.firstIndex(of: sep) else { continue }
            let k = line[..<i].trimmingCharacters(in: .whitespaces), v = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { out[k] = v }
        }
        return out
    }
}

// MARK: 設定：定期実行

struct SchedulesPane: View {
    @Bindable var state: AppState
    @State private var editing: Schedule?
    @State private var isNew = false

    var body: some View {
        Section {
            if state.config.schedules.isEmpty { Text(L("定期実行はまだありません。", "No schedules yet.")).foregroundStyle(.secondary) }
            ForEach(state.config.schedules) { s in
                HStack {
                    Toggle(isOn: Binding(get: { s.enabled }, set: { v in update(s.id) { $0.enabled = v } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name)
                            Text("\(s.time) · \(Self.days(s.days))" + (s.mode == .work ? " · " + L("作業", "Work") : ""))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if let n = state.scheduleNote[s.id] { Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                    }
                    Spacer()
                    Button(L("試す", "Run now")) { state.runScheduleNow(s.id) }.help(L("今すぐ動かして試す", "Run now to try it"))
                    Button { isNew = false; editing = s } label: { Image(systemName: "pencil") }.buttonStyle(.plain).accessibilityLabel(L("直す", "Edit"))
                    Button { state.config.schedules.removeAll { $0.id == s.id } } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel(L("消す", "Delete"))
                }
            }
            Button(L("定期実行を足す…", "Add schedule…")) { isNew = true; editing = Schedule(name: "", prompt: "", time: "08:00") }
        } header: {
            Text(L("定期実行", "Schedules"))
        } footer: {
            note(L("決まった時刻に、新しい会話で AI に頼みます。結果は会話の一覧に残り、通知でも知らせます。アプリが動いているあいだだけ動きます（時刻から 1 時間以内にアプリを開けば、そのときに動きます）。見ている人がいないので、許可が要る道具は使いません（許す範囲が「すべて自動」なら使います）。",
                   "At the set time, the AI gets your request in a new chat. The result is kept in your chats and shown in a notification. Schedules run only while the app is running (if you open it within an hour of the time, it runs then). No one is watching, so tools that need approval are not used (unless approval is Full auto)."))
        }
        .sheet(item: $editing) { s in
            ScheduleEditor(state: state, schedule: s, isNew: isNew) { saved in
                if let i = state.config.schedules.firstIndex(where: { $0.id == saved.id }) { state.config.schedules[i] = saved }
                else { state.config.schedules.append(saved) }
            }
        }
    }

    private func update(_ id: UUID, _ f: (inout Schedule) -> Void) {
        if let i = state.config.schedules.firstIndex(where: { $0.id == id }) { f(&state.config.schedules[i]) }
    }

    static let dayNames: [(String, String)] = [("月", "Mon"), ("火", "Tue"), ("水", "Wed"), ("木", "Thu"), ("金", "Fri"), ("土", "Sat"), ("日", "Sun")]
    static func days(_ d: [Int]) -> String {
        d.isEmpty ? L("毎日", "every day") : d.sorted().compactMap { $0 >= 0 && $0 < 7 ? L(dayNames[$0].0, dayNames[$0].1) : nil }.joined(separator: L("・", ", "))
    }
}

struct ScheduleEditor: View {
    @Bindable var state: AppState
    @State var schedule: Schedule
    let isNew: Bool
    let save: (Schedule) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField(L("名前", "Name"), text: $schedule.name)
                Section(L("AI への頼み", "Request to the AI")) { TextEditor(text: $schedule.prompt).frame(minHeight: 90) }
                TextField(L("時刻（例：07:30）", "Time (e.g. 07:30)"), text: $schedule.time)
                LabeledContent(L("曜日（選ばなければ毎日）", "Days (none selected = every day)")) {
                    HStack(spacing: 4) {
                        ForEach(0..<7, id: \.self) { d in
                            let on = schedule.days.contains(d)
                            Button(L(SchedulesPane.dayNames[d].0, SchedulesPane.dayNames[d].1)) {
                                if on { schedule.days.removeAll { $0 == d } } else { schedule.days.append(d); schedule.days.sort() }
                            }
                            .buttonStyle(.bordered).tint(on ? Look.accent : .secondary).controlSize(.small)
                        }
                    }
                }
                Picker(L("モード", "Mode"), selection: $schedule.mode) {
                    Text(L("会話", "Chat")).tag(ConversationMode.chat)
                    Text(L("作業", "Work")).tag(ConversationMode.work)
                }
                if schedule.mode == .work {
                    LabeledContent(L("作業フォルダ", "Work folder")) {
                        HStack {
                            Text(schedule.workspace.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? L("決まっていません", "Not set")).foregroundStyle(.secondary).lineLimit(1)
                            Button(L("選ぶ…", "Choose…")) { if let u = chooseFolder() { schedule.workspace = u.path } }
                        }
                    }
                }
                Picker(L("プロジェクト", "Project"), selection: $schedule.project) {
                    Text(L("プロジェクトなし", "No project")).tag(UUID?.none)
                    ForEach(state.config.projects) { Text($0.name).tag(Optional($0.id)) }
                }
            }.formStyle(.grouped)
            HStack {
                if !ok { Text(L("名前・頼み・時刻を入れてください。", "Enter a name, a request and a time.")).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(L("やめる", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("足す", "Add") : L("保存", "Save")) {
                    schedule.name = schedule.name.trimmingCharacters(in: .whitespaces)
                    schedule.time = schedule.time.trimmingCharacters(in: .whitespaces)
                    save(schedule); dismiss()
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!ok)
            }.padding(16)
        }.frame(width: 540, height: 600).tint(Look.accent)
    }

    private var ok: Bool {
        !schedule.name.trimmingCharacters(in: .whitespaces).isEmpty && !schedule.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && schedule.at != nil && (schedule.mode == .chat || schedule.workspace != nil)
    }
}

func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
