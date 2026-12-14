import AgentCore
import MacSensors
import ProtectionCore
import SwiftUI

/// 設定の「メモリ」：使っていないプログラムを閉じてメモリを空ける
struct MemoryPane: View {
    @Bindable var state: AppState
    @State private var free = MacSensorReader.memory()?.availableGB

    var body: some View {
        Group {
            Section(L("自動で空ける", "Free memory automatically")) {
                Toggle(L("モデルを読み込むメモリが足りないとき、閉じてよい一覧のものを閉じる", "When a model needs more memory, close the items you allowed"),
                       isOn: $state.config.memory.autoReclaim)
                Toggle(L("しばらく使っていないアプリにも、終了を頼む", "Also ask apps you have not used for a while to quit"),
                       isOn: $state.config.memory.quitIdleApps).disabled(!state.config.memory.autoReclaim)
                Stepper(value: $state.config.memory.idleMinutes, in: MemoryReclaim.Settings.idleRange, step: 5) {
                    LabeledContent(L("使っていないとみなす", "Unused after"), value: L("\(state.config.memory.idleMinutes) 分", "\(state.config.memory.idleMinutes) min"))
                }.disabled(!state.config.memory.quitIdleApps)
                hint(L("OS のもの・いま前に出ているアプリ・ほかの利用者のもの・lisorizon 自身・閉じない一覧のものは、閉じません。アプリには、ふつうの終了を頼みます（保存していない書類があれば、アプリがたずねます）。閉じたときは通知でお知らせします。",
                       "lisorizon never closes system items, the app in front, other users' items, itself, or anything on the never-close list. Apps are asked to quit normally (they ask about unsaved documents). You get a notification when something is closed."))
            }
            tabs
            Section(L("いま閉じられるもの", "Can be closed now")) {
                LabeledContent(L("空いているメモリ", "Free memory"), value: free.map { String(format: "%.1f GB", $0) } ?? "-")
                if state.reclaimCandidates.isEmpty { hint(L("閉じられるものはありません。", "Nothing can be closed.")) }
                ForEach(state.reclaimCandidates) { c in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name).lineLimit(1)
                            Text(kind(c)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(String(format: "%.1f GB", c.gb)).monospacedDigit().foregroundStyle(.secondary)
                        if !c.isRegistered { Button(L("一覧に入れる", "Allow")) { state.allowClosing(c) }.help(L("閉じてよい一覧に入れる", "Add to the allowed list")) }
                        Button(L("守る", "Keep")) { state.neverClose(c) }.help(L("閉じない一覧に入れる", "Add to the never-close list"))
                        Button(L("閉じる", "Close")) { state.closeByHand(c); free = MacSensorReader.memory()?.availableGB }
                    }
                }
                HStack {
                    Button(L("登録したものを閉じる", "Close allowed items")) {
                        Task { await state.reclaimMemory(needGB: nil, onlyRegistered: true, why: L("画面から", "by hand")); free = MacSensorReader.memory()?.availableGB }
                    }.disabled(!state.reclaimCandidates.contains(where: \.isRegistered))
                    Spacer()
                    Button(L("更新", "Refresh")) { state.refreshReclaim(); free = MacSensorReader.memory()?.availableGB }
                }
            }
            Section(L("閉じてよい一覧", "Allowed to close")) {
                if state.config.memory.registered.isEmpty { hint(L("まだありません。上の一覧の「一覧に入れる」で足せます。", "Nothing yet. Use Allow in the list above.")) }
                ForEach(state.config.memory.registered) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name)
                            Text([r.appID, r.process, r.arguments, r.pidFile].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button(L("外す", "Remove")) { state.config.memory.registered.removeAll { $0 == r } }
                    }
                }
                hint(L("ここにあるものは、自動でも、つないだアプリの API の頼み（POST /api/v1/memory/reclaim）でも閉じます。終了の合図を送り、止まらなければ強制終了します。API からは、ここにないものは閉じられません。",
                       "Items here are closed automatically and on API requests (POST /api/v1/memory/reclaim). They get a quit signal and are force-quit if they do not stop. The API cannot close anything that is not on this list."))
            }
            Section(L("閉じない一覧", "Never close")) {
                ForEach(state.config.memory.protected, id: \.self) { p in
                    HStack {
                        Text(p).font(.callout.monospaced())
                        Spacer()
                        Button(L("外す", "Remove")) { state.config.memory.protected.removeAll { $0 == p } }
                    }
                }
            }
            if !state.reclaimLog.isEmpty {
                Section(L("記録", "Recent")) {
                    ForEach(state.reclaimLog.prefix(10), id: \.self) { Text($0).font(.caption) }
                }
            }
        }
        .onAppear { state.refreshReclaim(); free = MacSensorReader.memory()?.availableGB }
    }

    @ViewBuilder private var tabs: some View {
        Section(L("ブラウザのタブ", "Browser tabs")) {
            Toggle(L("モデルを読み込むメモリが足りないとき、長く見ていないタブを閉じる", "When a model needs more memory, close tabs you have not viewed for a while"),
                   isOn: $state.config.memory.closeOldTabs).disabled(!state.config.memory.autoReclaim)
            if state.config.memory.closeOldTabs {
                Stepper(value: $state.config.memory.tabIdleMinutes, in: MemoryReclaim.Settings.tabIdleRange, step: 30) {
                    LabeledContent(L("見ていないとみなす", "Not viewed for"), value: L("\(state.config.memory.tabIdleMinutes) 分", "\(state.config.memory.tabIdleMinutes) min"))
                }
                if state.tabPermission.values.contains(.notAsked) {
                    HStack {
                        Text(L("ブラウザを操作する許可が、まだありません。", "lisorizon does not have permission to control the browser yet."))
                        Spacer()
                        Button(L("許可する…", "Allow…")) { state.askTabPermission() }
                    }
                } else if state.tabPermission.values.contains(.denied) {
                    HStack {
                        Text(L("ブラウザの操作が許可されていません。", "Controlling the browser is not allowed."))
                        Spacer()
                        Button(L("システム設定を開く", "Open System Settings")) {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(u) }
                        }
                    }
                }
                LabeledContent(L("開いているタブ", "Open tabs"), value: L("\(state.openTabs.count) 個（閉じてよいもの \(state.oldTabs.count) 個）", "\(state.openTabs.count) (\(state.oldTabs.count) can be closed)"))
                Button(L("長く見ていないタブをいま閉じる", "Close old tabs now")) {
                    Task { await state.closeOldTabs(needGB: nil, why: L("画面から", "by hand")); free = MacSensorReader.memory()?.availableGB }
                }.disabled(state.oldTabs.isEmpty)
                KeepSitesField(sites: $state.config.memory.keepSites)
            }
            hint(L("Google Chrome・Microsoft Edge・Brave に対応しています。見ていない時間が長いものから、足りる分だけ閉じます。いま選んでいるタブ・シークレットの窓・閉じないサイトは閉じません。固定したタブと、書きかけのフォームは見分けられないので、残したいサイトは「閉じないサイト」に入れてください。",
                   "Works with Google Chrome, Microsoft Edge and Brave. Tabs not viewed for the longest are closed first, and only as many as needed. The selected tab in each window, Incognito windows and sites to keep are never closed. Pinned tabs and half-filled forms cannot be detected, so add sites you want to protect to Sites to keep."))
        }
        if !state.closedTabs.isEmpty {
            Section(L("閉じたタブ", "Closed tabs")) {
                ForEach(state.closedTabs.prefix(8)) { t in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title.isEmpty ? t.url : t.title).lineLimit(1)
                            Text(t.url).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button(L("開き直す", "Reopen")) { state.reopen([t]) }
                    }
                }
                HStack {
                    Text(L("全部で \(state.closedTabs.count) 個", "\(state.closedTabs.count) in total")).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("新しい 20 個を開き直す", "Reopen latest 20")) { state.reopen(Array(state.closedTabs.prefix(20))) }
                    Button(L("一覧を消す", "Clear list")) { state.forgetClosedTabs() }
                }
                hint(L("この一覧は、この Mac の中だけに置きます（新しいものから 500 個まで）。", "This list stays on this Mac (up to the latest 500)."))
            }
        }
    }

    private func kind(_ c: MemoryReclaim.Candidate) -> String {
        switch c.kind {
        case .registered: L("閉じてよい一覧", "Allowed list")
        case .idleApp: L("しばらく使っていないアプリ", "Unused app") + (c.idleSeconds.map { L("（\(Int($0 / 60)) 分）", " (\(Int($0 / 60)) min)") } ?? "")
        case .app: L("アプリ（使っている・裏で働いている。画面から閉じるときだけ）", "App in use or working in the background (closed only by hand)")
        }
    }
    private func hint(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/// 閉じないサイト（コンマで区切る）。打っている途中では直さず、打ち終わってから設定に入れる
private struct KeepSitesField: View {
    @Binding var sites: [String]
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        LabeledContent(L("閉じないサイト", "Sites to keep")) {
            TextField("", text: $text, axis: .vertical)
                .labelsHidden().accessibilityLabel(L("閉じないサイト", "Sites to keep"))
                .focused($editing).onSubmit(save)
        }
        .onAppear { text = sites.joined(separator: ", ") }
        .onDisappear(perform: save)
        .onChange(of: editing) { if !editing { save() } }
    }
    private func save() {
        // 住所をそのまま貼っても、サイトの名前だけにする
        let list = text.split(whereSeparator: { ",、\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            .map { URLComponents(string: $0)?.host ?? $0 }.filter { !$0.isEmpty }
        if list != sites { sites = list }
        text = list.joined(separator: ", ")
    }
}
