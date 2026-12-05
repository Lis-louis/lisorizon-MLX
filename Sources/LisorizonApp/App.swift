import AppKit
import SwiftUI
import LisorizonEngine
import ProtectionCore

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    var state: AppState?
    func applicationDidFinishLaunching(_ n: Notification) {
        let hidden = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["hidden"] as? String == "YES"
        // ログイン時など（-hidden YES）：窓を出さず、メニューバーだけで動く
        if hidden { NSApp.setActivationPolicy(.accessory) } else { NSApp.setActivationPolicy(.regular); NSApp.activate() }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            // 窓を閉じても動き続けるときは、Dock から消える
            MainActor.assumeIsolated {
                guard let w = closing, w.canBecomeMain else { return }
                if self.keepsRunning, !NSApp.windows.contains(where: { $0 !== w && $0.canBecomeMain && $0.isVisible }) { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
    var keepsRunning: Bool { state.map { $0.keepRunning || $0.hidden } ?? false }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { !keepsRunning }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        Task { await state.shutdown(); a.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main struct LisorizonApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var state = AppState()
    private static let hidden = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["hidden"] as? String == "YES"
    @State private var splash = Splash.logo != nil && !Self.hidden
    @State private var licenses = false
    init() {
        // 窓を閉じたまま終わった（窓を出さない起動など）ときの状態を macOS が戻すと、開いても窓が出ない。保存した状態は使わない
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }
    var body: some Scene {
        Window("lisorizon-MLX", id: "main") {
            ZStack {
                MainView(state: state, licenses: $licenses).accessibilityHidden(splash).disabled(splash)
                if splash, let logo = Splash.logo {
                    Splash(logo: logo) { withAnimation(.easeOut(duration: 0.45)) { splash = false } }.transition(.opacity).zIndex(1)
                }
            }
            .onAppear { delegate.state = state; NSApp.setActivationPolicy(.regular) }
            .frame(minWidth: 860, minHeight: 600)
            .sheet(isPresented: $licenses) { LicensesView() }
        }
        .windowStyle(.hiddenTitleBar)
        // 前に窓を閉じたまま終わっても、開いたときは窓を出す（窓を出さない起動のときだけ出さない）
        .defaultLaunchBehavior(Self.hidden ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commands { CommandGroup(after: .appInfo) { Button(L("ライセンス…", "Licenses…")) { licenses = true } } }
        MenuBarExtra(isInserted: Binding(get: { state.keepRunning || state.hidden }, set: { _ in })) {
            MenuContent(state: state).onAppear { delegate.state = state }
        } label: { Image(systemName: state.decision.isHalted ? "pause.circle" : "sparkles") }
    }
}

/// メニューバーの中身（窓を閉じても動き続けるとき）
struct MenuContent: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let d = state.decision
        Text(d.isHalted ? L("保護のため停止中", "Paused for protection") : d.duty < 0.999 ? L("速さ \(Int(d.duty * 100))%", "Speed \(Int(d.duty * 100))%") : L("全速", "Full speed"))
        Text(state.serverOn ? "API: http://127.0.0.1:\(state.port)/v1" : L("API は止まっています", "API is off"))
        let ready = state.loaded.filter { !$0.loading }
        Text(ready.isEmpty ? L("読み込んだモデルはありません", "No models loaded") : ready.map(\.name).joined(separator: ", "))
        Divider()
        Button(L("lisorizon-MLX を開く", "Open lisorizon-MLX")) { NSApp.setActivationPolicy(.regular); openWindow(id: "main"); NSApp.activate() }
        Button(L("モデルをすべて降ろす", "Unload all models")) { Task { await state.unloadAll() } }.disabled(state.loaded.isEmpty)
        Divider()
        Button(L("終了", "Quit")) { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct MainView: View {
    @Bindable var state: AppState
    @Binding var licenses: Bool
    @State private var draft = ""
    @State private var repo = ""
    @State private var asking = false
    @State private var settings = false
    @FocusState private var writing: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 300)
            Rectangle().fill(Look.border).frame(width: 1)
            chat
        }
        .background { SkyBackground() }
        .foregroundStyle(Look.text)
        .tint(Look.accent)
        .sheet(isPresented: $asking) { downloadSheet }
        .sheet(isPresented: $settings) { APISettingsView(state: state) }
        .alert(L("お知らせ", "Notice"), isPresented: Binding(get: { state.error != nil }, set: { if !$0 { state.error = nil } })) {
            Button("OK") { state.error = nil }
        } message: { Text(state.error ?? "") }
    }

    private func heading(_ t: String, _ icon: String) -> some View {
        Label(t, systemImage: icon).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(Look.accentText)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 保護の表示は売りの中心なので、いつも見える所に置く
            ProtectionView(state: state)
            ScrollView {
                VStack(spacing: 12) { models; download; api }.padding(.bottom, 4)
            }.scrollIndicators(.automatic)
            Button(L("ライセンス", "Licenses")) { licenses = true }.buttonStyle(.plain).font(.caption).foregroundStyle(Look.soft)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 10)
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(L("モデル", "Models"), "cube.transparent")
            ForEach(state.models) { m in modelRow(m) }
            if state.models.isEmpty { Text(L("モデルがありません。下でダウンロードするか、フォルダを選んでください。", "No models yet. Download one below or choose a folder.")).font(.callout).foregroundStyle(Look.soft) }
            Picker(L("モデルに使うメモリ", "Memory for models"), selection: $state.memoryPercent) {
                ForEach(Array(stride(from: AppState.memoryRange.lowerBound, through: AppState.memoryRange.upperBound, by: 5)), id: \.self) { p in
                    Text(String(format: L("%d%%（%.0f GB）", "%d%% (%.0f GB)"), p, state.memoryGB * Double(p) / 100)).tag(p)
                }
            }.font(.caption).help(L("読み込むモデルの合計の上限。大きくするとスワップが増えやすくなります。", "The total limit for loaded models. Higher values make swap more likely."))
            Button(L("フォルダを選ぶ…", "Choose folder…")) { choose() }.buttonStyle(PillButton())
        }.glowCard()
    }
    private func modelRow(_ m: ModelInfo) -> some View {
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
                Picker(L("読み込み方", "Load as"), selection: Binding(get: { state.visionModes[m.name] ?? .auto }, set: { state.visionModes[m.name] = $0 == .auto ? nil : $0 })) {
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
    private var download: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(L("ダウンロード", "Download"), "arrow.down.circle")
            if let p = state.download {
                ProgressView(value: p) { Text("\(Int(p * 100))%").font(.caption) }
                Button(L("中止", "Cancel")) { state.cancelDownload() }.buttonStyle(PillButton())
            } else { Button(L("モデルをダウンロード…", "Download a model…")) { asking = true }.buttonStyle(PillButton()) }
        }.glowCard()
    }
    private var api: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("API", "point.3.connected.trianglepath.dotted")
            Toggle(L("ほかのアプリから使う", "Allow other apps"), isOn: Binding(get: { state.serverOn }, set: { on in Task { await state.toggleServer(on) } })).toggleStyle(.switch).controlSize(.small)
            if state.serverOn {
                Text(verbatim: "http://127.0.0.1:\(state.port)/v1").font(.caption.monospaced()).foregroundStyle(Look.soft).textSelection(.enabled)
                if state.waiting > 0 { Text(L("順番待ち：\(state.waiting)", "Waiting: \(state.waiting)")).font(.caption).foregroundStyle(Look.soft) }
            }
            Button(L("API の設定…", "API settings…")) { settings = true }.buttonStyle(PillButton())
        }.glowCard()
    }

    private var downloadSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(L("Hugging Face からダウンロード", "Download from Hugging Face"), "arrow.down.circle")
            TextField(L("作者/モデル名", "author/model-name"), text: $repo).textFieldStyle(.roundedBorder)
            Text(L("利用条件はモデルごとに違います。", "Each model has its own license.")).font(.caption).foregroundStyle(Look.soft)
            HStack {
                Spacer()
                Button(L("やめる", "Cancel"), role: .cancel) { asking = false }.keyboardShortcut(.cancelAction).buttonStyle(PillButton())
                Button(L("始める", "Start")) { asking = false; state.startDownload(repo) }.keyboardShortcut(.defaultAction).disabled(repo.isEmpty).buttonStyle(PillButton(strong: true))
            }
        }.padding(20).frame(width: 420).background(Look.canvas).foregroundStyle(Look.text)
    }

    private var chat: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "lisorizon-MLX").font(.system(size: 15, weight: .semibold, design: .rounded))
                let ready = state.loaded.filter { !$0.loading }
                if ready.count > 1 {
                    Picker(L("会話のモデル", "Chat model"), selection: Binding(get: { state.chatModel ?? "" }, set: { state.chatModel = $0 })) {
                        ForEach(ready, id: \.name) { Text($0.name).tag($0.name) }
                    }.labelsHidden().fixedSize().disabled(state.generating)
                } else if let m = state.chatModel { Text(m).font(.caption).foregroundStyle(Look.soft).lineLimit(1) }
                Spacer()
                if let s = state.speed { Text(String(format: L("%.1f 字句/秒", "%.1f tok/s"), s)).font(.caption.monospacedDigit()).foregroundStyle(Look.soft) }
                Button { state.clear() } label: { Image(systemName: "trash") }.buttonStyle(PillButton()).disabled(state.generating || state.messages.isEmpty)
                    .accessibilityLabel(L("会話を消す", "Clear chat")).help(L("会話を消す", "Clear chat"))
            }.padding(.horizontal, 18).padding(.vertical, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if state.messages.isEmpty { welcome }
                        ForEach(state.messages) { bubble($0).id($0.id) }
                    }.padding(.horizontal, 18).padding(.vertical, 8)
                }
                .onChange(of: state.messages.last?.text) { if let id = state.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
            }
            HStack(alignment: .center, spacing: 10) {
                TextField(L("メッセージ", "Message"), text: $draft, axis: .vertical).textFieldStyle(.plain).lineLimit(1...6).focused($writing).onSubmit(submit)
                if state.generating { Button(L("止める", "Stop")) { state.stop() }.buttonStyle(PillButton()) }
                else { Button(L("送る", "Send"), action: submit).buttonStyle(PillButton(strong: true)).disabled(state.chatModel == nil || draft.isEmpty) }
            }.glowCard().padding(14)
        }.defaultFocus($writing, true)
    }
    private var welcome: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 34)).foregroundStyle(Look.accentText)
            Text(state.chatModel == nil ? L("左からモデルを選んでください", "Choose a model on the left") : L("話しかけてみましょう", "Say something"))
                .font(.system(size: 18, weight: .semibold, design: .rounded))
            Text(L("熱くなったら、AI が自分でゆっくりになります。", "The AI slows itself down when your Mac gets warm.")).font(.callout).foregroundStyle(Look.soft)
        }.frame(maxWidth: .infinity).padding(.top, 120)
    }
    private func bubble(_ m: Message) -> some View {
        let mine = m.role == "user", shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            Text(mine ? L("あなた", "You") : "AI").font(.caption.bold()).foregroundStyle(mine ? Color.white.opacity(0.85) : Look.soft)
            if !m.thinking.isEmpty { DisclosureGroup(L("考えた過程", "Thinking")) { Text(m.thinking).font(.callout).foregroundStyle(Look.soft).textSelection(.enabled) } }
            Text(m.text.isEmpty && !mine ? "…" : m.text).textSelection(.enabled)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .foregroundStyle(mine ? Color.white : Look.text)
        .background { shape.fill(mine ? Look.accent : Look.surface) }
        .overlay { shape.strokeBorder(Look.border).allowsHitTesting(false) }
        .frame(maxWidth: 560, alignment: mine ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
    private func submit() { guard state.chatModel != nil, !state.generating else { return }; state.send(draft); draft = "" }
    private func choose() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
        if p.runModal() == .OK, let u = p.url { state.folder = u }
    }
}

struct ProtectionView: View {
    @Bindable var state: AppState
    var body: some View {
        let d = state.decision
        let color = d.isHalted ? Look.pink : d.duty < 0.999 ? Look.amber : Look.green
        VStack(alignment: .leading, spacing: 9) {
            Text(L("Mac の保護", "Mac protection")).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(Look.accentText)
            Label {
                Text(d.isHalted ? L("停止中", "Paused") : d.duty < 0.999 ? L("速さを \(Int(d.duty * 100))% に落としています", "Slowed to \(Int(d.duty * 100))%") : L("全速", "Full speed"))
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
            } icon: { Image(systemName: d.isHalted ? "pause.circle.fill" : "shield.lefthalf.filled").foregroundStyle(color) }
            Capsule().fill(Look.inset).frame(height: 6).overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(color).frame(width: g.size.width * max(0, min(1, d.duty))) }
            }.accessibilityHidden(true)
            ForEach(d.reasons, id: \.self) { Text($0.text).font(.caption).foregroundStyle(Look.pink) }
            HStack {
                value(L("チップ", "Chip"), state.reading.chipC.map { String(format: "%.0f℃", $0) } ?? L("読めません", "Unavailable"))
                Spacer()
                value(L("スワップ", "Swap"), state.reading.swapGB.map { String(format: "%.1f GB", $0) } ?? "–")
                Spacer()
            }
            Picker(L("強さ", "Level"), selection: $state.preset) { ForEach(AppState.Preset.allCases) { Text($0.title).tag($0) } }
            Text(L("最低限の保護は切れません。", "Basic protection can't be turned off.")).font(.caption).foregroundStyle(Look.soft)
        }.glowCard(color.opacity(0.55))
    }
    private func value(_ name: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.caption).foregroundStyle(Look.soft)
            Text(v).font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
        }
    }
}
