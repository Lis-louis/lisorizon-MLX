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

    private func kind(_ c: MemoryReclaim.Candidate) -> String {
        switch c.kind {
        case .registered: L("閉じてよい一覧", "Allowed list")
        case .idleApp: L("しばらく使っていないアプリ", "Unused app") + (c.idleSeconds.map { L("（\(Int($0 / 60)) 分）", " (\(Int($0 / 60)) min)") } ?? "")
        case .app: L("アプリ（画面から閉じるときだけ）", "App (closed only by hand)")
        }
    }
    private func hint(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}
