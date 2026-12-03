import AppKit
import SwiftUI
import ProtectionCore

final class Delegate: NSObject, NSApplicationDelegate {
    var state: AppState?
    func applicationDidFinishLaunching(_ n: Notification) { NSApp.setActivationPolicy(.regular); NSApp.activate() }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        Task { await state.shutdown(); a.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main struct LisorizonApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var state = AppState()
    var body: some Scene {
        Window("lisorizon-MLX", id: "main") {
            MainView(state: state).onAppear { delegate.state = state }.frame(minWidth: 820, minHeight: 560)
        }
    }
}

struct MainView: View {
    @Bindable var state: AppState
    @State private var draft = ""
    @State private var repo = ""
    @State private var asking = false
    @FocusState private var writing: Bool

    var body: some View {
        NavigationSplitView { sidebar.navigationSplitViewColumnWidth(min: 270, ideal: 300) } detail: { chat }
            .defaultFocus($writing, true)
            .sheet(isPresented: $asking) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("Hugging Face からダウンロード", "Download from Hugging Face")).font(.headline)
                    TextField(L("作者/モデル名", "author/model-name"), text: $repo).textFieldStyle(.roundedBorder)
                    Text(L("利用条件はモデルごとに違います。", "Each model has its own license.")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button(L("やめる", "Cancel"), role: .cancel) { asking = false }.keyboardShortcut(.cancelAction)
                        Button(L("始める", "Start")) { asking = false; state.startDownload(repo) }.keyboardShortcut(.defaultAction).disabled(repo.isEmpty)
                    }
                }.padding(20).frame(width: 420)
            }
            .alert(L("お知らせ", "Notice"), isPresented: Binding(get: { state.error != nil }, set: { if !$0 { state.error = nil } })) {
                Button("OK") { state.error = nil }
            } message: { Text(state.error ?? "") }
    }

    private var sidebar: some View {
        // 保護の表示は売りの中心なので、いつも見える所に置く
        settings.safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Mac の保護", "Mac protection")).font(.headline)
                ProtectionView(state: state)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(.background)
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private var settings: some View {
        Form {
            Section(L("モデル", "Models")) {
                ForEach(state.models) { m in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(m.name).lineLimit(1).truncationMode(.middle)
                            Text(String(format: "%.1f GB", m.gb)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if state.loaded == m { Button(L("降ろす", "Unload")) { Task { await state.unload() } } }
                        else { Button(L("使う", "Use")) { Task { await state.load(m) } }.disabled(state.loading || !state.fits(m))
                                .help(state.fits(m) ? "" : L("この Mac には大きすぎます", "Too large for this Mac")) }
                    }
                }
                if state.models.isEmpty { Text(L("モデルがありません。下でダウンロードするか、フォルダを選んでください。", "No models yet. Download one below or choose a folder.")).foregroundStyle(.secondary) }
                if state.loading { ProgressView(L("読み込み中…", "Loading…")) }
                Button(L("フォルダを選ぶ…", "Choose folder…")) { choose() }
            }
            Section(L("ダウンロード", "Download")) {
                if let p = state.download {
                    ProgressView(value: p) { Text("\(Int(p * 100))%").font(.caption) }
                    Button(L("中止", "Cancel")) { state.cancelDownload() }
                } else { Button(L("モデルをダウンロード…", "Download a model…")) { asking = true } }
            }
            Section("API") {
                Toggle(L("ほかのアプリから使う", "Allow other apps"), isOn: Binding(get: { state.serverOn }, set: { on in Task { await state.toggleServer(on) } }))
                if state.serverOn { Text(verbatim: "http://127.0.0.1:\(state.port)/v1").font(.caption.monospaced()).textSelection(.enabled) }
            }
        }.formStyle(.grouped)
    }

    private var chat: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if state.messages.isEmpty {
                            ContentUnavailableView(state.loaded == nil ? L("左からモデルを選んでください", "Choose a model on the left") : L("話しかけてみましょう", "Say something"), systemImage: "bubble.left")
                        }
                        ForEach(state.messages) { m in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(m.role == "user" ? L("あなた", "You") : "AI").font(.caption.bold()).foregroundStyle(.secondary)
                                if !m.thinking.isEmpty { DisclosureGroup(L("考えた過程", "Thinking")) { Text(m.thinking).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) } }
                                Text(m.text.isEmpty && m.role != "user" ? "…" : m.text).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading).id(m.id)
                        }
                    }.padding()
                }
                .onChange(of: state.messages.last?.text) { if let id = state.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
            }
            Divider()
            HStack(alignment: .bottom) {
                TextField(L("メッセージ", "Message"), text: $draft, axis: .vertical).lineLimit(1...6).textFieldStyle(.roundedBorder).focused($writing).onSubmit(submit)
                if state.generating { Button(L("止める", "Stop")) { state.stop() } }
                else { Button(L("送る", "Send"), action: submit).disabled(state.loaded == nil || draft.isEmpty) }
            }.padding()
        }
        .toolbar {
            if let s = state.speed { Text(String(format: L("%.1f 字句/秒", "%.1f tok/s"), s)).foregroundStyle(.secondary) }
            Button(L("会話を消す", "Clear chat"), systemImage: "trash") { state.clear() }.disabled(state.generating)
        }
    }
    private func submit() { guard state.loaded != nil, !state.generating else { return }; state.send(draft); draft = "" }
    private func choose() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
        if p.runModal() == .OK, let u = p.url { state.folder = u }
    }
}

struct ProtectionView: View {
    @Bindable var state: AppState
    var body: some View {
        let d = state.decision
        Label {
            Text(d.isHalted ? L("停止中", "Paused") : d.duty < 0.999 ? L("速さを \(Int(d.duty * 100))% に落としています", "Slowed to \(Int(d.duty * 100))%") : L("全速", "Full speed"))
        } icon: { Image(systemName: d.isHalted ? "pause.circle.fill" : "shield.lefthalf.filled").foregroundStyle(d.isHalted ? .red : d.duty < 0.999 ? .orange : .green) }
        ForEach(d.reasons, id: \.self) { Text($0.text).font(.caption) }
        LabeledContent(L("チップ", "Chip"), value: state.reading.chipC.map { String(format: "%.0f℃", $0) } ?? L("読めません", "Unavailable"))
        LabeledContent(L("スワップ", "Swap"), value: state.reading.swapGB.map { String(format: "%.1f GB", $0) } ?? "–")
        Picker(L("強さ", "Level"), selection: $state.preset) { ForEach(AppState.Preset.allCases) { Text($0.title).tag($0) } }
        Text(L("最低限の保護は切れません。", "Basic protection can't be turned off.")).font(.caption).foregroundStyle(.secondary)
    }
}
