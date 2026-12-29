import AgentCore
import AppKit
import SwiftUI
import UserNotifications
import LisorizonEngine
import ProtectionCore

@MainActor final class Delegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var state: AppState?
    func applicationDidFinishLaunching(_ n: Notification) {
        UNUserNotificationCenter.current().delegate = self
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
    /// 新しい版の通知を押したら、リリースのページを開く
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let link = response.notification.request.content.userInfo["url"] as? String, link.hasPrefix(Updates.pages), let url = URL(string: link) else { return }
        await MainActor.run { _ = NSWorkspace.shared.open(url) }
    }
    /// アプリを前に出しているときも通知を出す
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
    var keepsRunning: Bool { state.map { $0.config.general.keepRunning || $0.hidden } ?? false }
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
                    // 消える動きは Splash の中で済ませるので、ここでは動きをつけずに取り除く
                    Splash(logo: logo) { splash = false }.transition(.identity).zIndex(1)
                }
            }
            .onAppear {
                delegate.state = state; NSApp.setActivationPolicy(.regular)
                // メニューバーで動き続けているときも、窓を開くたびに起動画面を出す（起動し直さないため、ここで出す）
                if Splash.logo != nil { splash = true }
            }
            // 起動画面のあいだは上の帯を隠す
            .toolbar(splash ? .hidden : .automatic, for: .windowToolbar)
            .frame(minWidth: 820, minHeight: 560)
            .sheet(isPresented: $licenses) { LicensesView() }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1080, height: 720)
        // 前に窓を閉じたまま終わっても、開いたときは窓を出す（窓を出さない起動のときだけ出さない）
        .defaultLaunchBehavior(Self.hidden ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(L("アップデートを確かめる…", "Check for Updates…")) { Task { await state.checkForUpdates(manual: true) } }.disabled(state.checkingUpdate)
                Button(L("ライセンス…", "Licenses…")) { licenses = true }
                LanguagePicker(state: state)
            }
            CommandGroup(replacing: .newItem) {
                Button(L("新しい会話", "New Chat")) { state.newConversation(.chat) }.keyboardShortcut("n").disabled(state.generating)
                Button(L("新しい作業…", "New Work Session…")) { if let u = chooseFolder() { state.newConversation(.work, workspace: u) } }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(state.generating)
            }
        }
        Settings { SettingsView(state: state) }
        MenuBarExtra(isInserted: Binding(get: { state.config.general.keepRunning || state.hidden }, set: { _ in })) {
            MenuContent(state: state).onAppear { delegate.state = state }
        } label: { Image(systemName: state.decision.isHalted ? "pause.circle" : "sparkles").accessibilityLabel(state.decision.isHalted ? L("lisorizon（保護のため停止中）", "lisorizon (paused)") : "lisorizon") }
    }
}

@MainActor func chooseFolder(_ message: String = L("作業フォルダを選んでください", "Choose a work folder")) -> URL? {
    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.message = message
    return p.runModal() == .OK ? p.url : nil
}

/// メニューバーの中身（窓を閉じても動き続けるとき）
struct MenuContent: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let d = state.decision
        Text(d.isHalted ? L("保護のため停止中", "Paused for protection") : d.duty < 0.999 ? L("速さ \(Int(d.duty * 100))%", "Speed \(Int(d.duty * 100))%") : L("全速", "Full speed"))
        Text(state.serverOn ? "API: http://127.0.0.1:\(state.port)/v1" : L("API は止まっています", "API is off"))
        let ready = state.loaded.filter { l in !l.loading && state.models.contains { $0.name == l.name } }
        Text(ready.isEmpty ? L("読み込んだモデルはありません", "No models loaded") : ready.map(\.name).joined(separator: ", "))
        if let stage = state.updateStage {
            Divider()
            if case .waiting = stage { Text(L("作業が終わったら更新します", "Updating when the current work finishes")) }
            else { Button(L("\(stage.version) に更新する", "Update to \(stage.version)")) { state.updater?.proceed() } }
        }
        if let u = state.update {
            Divider()
            Button(L("新しい版 \(u.version) を入手…", "Get Version \(u.version)…")) { state.openRelease(u) }
        }
        Divider()
        Button(L("lisorizon-MLX を開く", "Open lisorizon-MLX")) { NSApp.setActivationPolicy(.regular); openWindow(id: "main"); NSApp.activate() }
        Toggle(L("ほかのアプリから使う（API）", "Allow other apps (API)"), isOn: Binding(get: { state.serverOn }, set: { on in Task { await state.toggleServer(on) } }))
        Button(L("モデルをすべて降ろす", "Unload all models")) { Task { await state.unloadAll() } }.disabled(state.loaded.isEmpty)
        Divider()
        Button(L("終了", "Quit")) { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

/// 保護の詳しい様子（左の欄の下から開く）
struct ProtectionView: View {
    @Bindable var state: AppState
    var body: some View {
        let d = state.decision
        let color = d.isHalted ? Look.pink : d.duty < 0.999 ? Look.amber : Look.green
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(d.isHalted ? L("保護のため停止中", "Paused for protection") : d.duty < 0.999 ? L("速さを \(Int(d.duty * 100))% に落としています", "Slowed to \(Int(d.duty * 100))%") : L("全速で動いています", "Running at full speed"))
                    .font(.headline)
            } icon: { Image(systemName: d.isHalted ? "pause.circle.fill" : "shield.lefthalf.filled").foregroundStyle(color) }
            Gauge(value: max(0, min(1, d.duty))) { EmptyView() }.gaugeStyle(.linearCapacity).tint(color).accessibilityHidden(true)
            ForEach(d.reasons, id: \.self) { Text($0.text).font(.callout).foregroundStyle(Look.pink) }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text(L("チップ", "Chip")).foregroundStyle(.secondary)
                    Text(state.reading.chipC.map { String(format: "%.0f℃", $0) } ?? L("読めません", "Unavailable")).monospacedDigit()
                }
                GridRow {
                    Text(L("スワップ", "Swap")).foregroundStyle(.secondary)
                    Text(state.reading.swapGB.map { String(format: "%.1f GB", $0) } ?? "–").monospacedDigit()
                }
            }.font(.callout)
            Divider()
            Picker(L("強さ", "Level"), selection: $state.config.protection.level) { ForEach(ProtectionLevel.allCases, id: \.self) { Text($0.title).tag($0) } }
            Text(L("熱くなると AI を遅くし、熱すぎるときは止めます。最低限の保護は切れません。", "The AI slows down when your Mac gets hot, and pauses when it's too hot. Basic protection can't be turned off."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension ProtectionLevel {
    var title: String { switch self { case .gentle: L("やさしい", "Gentle"); case .balanced: L("標準", "Balanced"); case .loosest: L("速さ優先", "Faster") } }
}
