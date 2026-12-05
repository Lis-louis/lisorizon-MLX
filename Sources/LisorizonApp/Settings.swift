import AppKit
import ServerCore
import SwiftUI

/// API の設定：口・名前で読み込む・鍵・動き続ける・ログイン時に始める
struct APISettingsView: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var portText = ""
    @State private var keyName = ""
    @State private var keyPriority = Priority.normal
    @State private var keyManage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("API の設定", "API settings")).font(.system(size: 17, weight: .semibold, design: .rounded)).padding([.horizontal, .top], 20).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    connection
                    keys
                    background
                }.padding(.horizontal, 20).padding(.bottom, 12)
            }
            HStack { Spacer(); Button(L("閉じる", "Done")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(PillButton(strong: true)) }.padding(20)
        }
        .frame(width: 560, height: 640)
        .background(Look.canvas).foregroundStyle(Look.text).tint(Look.accent)
        .onAppear { portText = String(state.port) }
        .alert(L("新しい鍵", "New API key"), isPresented: Binding(get: { state.newKey != nil }, set: { if !$0 { state.newKey = nil } })) {
            Button(L("コピーして閉じる", "Copy and close")) {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(state.newKey?.secret ?? "", forType: .string); state.newKey = nil
            }
            Button(L("閉じる", "Close"), role: .cancel) { state.newKey = nil }
        } message: {
            Text(L("「\(state.newKey?.name ?? "")」の鍵です。この画面を閉じると二度と見られません。\n\n", "The key for “\(state.newKey?.name ?? "")”. You can't see it again after closing.\n\n") + (state.newKey?.secret ?? ""))
        }
    }

    private func section(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(Look.accentText)
    }
    private func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(Look.soft).fixedSize(horizontal: false, vertical: true) }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 10) {
            section(L("つなぎ方", "Connection"), "point.3.connected.trianglepath.dotted")
            HStack {
                Text(L("ポート", "Port"))
                TextField("8081", text: $portText).textFieldStyle(.roundedBorder).frame(width: 90).disabled(state.serverOn)
                    .onSubmit(applyPort).onChange(of: portText) { applyPort() }
                if state.serverOn { note(L("変えるときは API を止めてください。", "Turn the API off to change it.")) }
            }
            note(L("この Mac の中（127.0.0.1）だけで受けます。ほかの機械からは使えません。", "Only this Mac (127.0.0.1) can connect. Other devices can't."))
            Toggle(L("頼みに書かれた名前でモデルを読み込む", "Load models by the name in the request"), isOn: $state.autoLoad)
            note(L("オンなら、アプリが \"model\" に書いたモデルを読み込みます。メモリが足りなければ、使っていないモデルを降ろし、使い中なら空くのを待ちます。",
                   "When on, the model named in \"model\" is loaded. If memory is short, idle models are unloaded; models in use are waited for."))
        }.glowCard()
    }

    private func applyPort() {
        if let p = Int(portText), (1024...65535).contains(p) { state.port = p }
    }

    private var keys: some View {
        VStack(alignment: .leading, spacing: 10) {
            section(L("アプリごとの鍵", "API keys"), "key")
            Toggle(L("鍵のないアプリは使えないようにする", "Require an API key"), isOn: $state.requireKey).disabled(state.keys.isEmpty && !state.requireKey)
            note(L("鍵は「Authorization: Bearer <鍵>」で送ります。オフでも、鍵を送ったアプリにはその優先度が使われます。",
                   "Apps send the key as \"Authorization: Bearer <key>\". Even when off, an app that sends a key gets that key's priority."))
            if state.keys.isEmpty { note(L("鍵はまだありません。", "No keys yet.")) }
            ForEach(state.keys) { k in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(k.name).lineLimit(1)
                        Text(verbatim: "lsk-…\(k.hint)").font(.caption.monospaced()).foregroundStyle(Look.soft)
                    }
                    Spacer()
                    Picker(L("優先度", "Priority"), selection: Binding(get: { k.priority }, set: { var c = k; c.priority = $0; state.updateKey(c) })) {
                        ForEach(Priority.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                    Toggle(L("管理", "Manage"), isOn: Binding(get: { k.canManage }, set: { var c = k; c.canManage = $0; state.updateKey(c) })).toggleStyle(.checkbox)
                        .help(L("モデルの読み込み・降ろすを頼める", "Can load and unload models"))
                    Button { state.removeKey(k) } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel(L("鍵を消す", "Delete key"))
                }
            }
            Divider()
            HStack(spacing: 8) {
                TextField(L("アプリの名前", "App name"), text: $keyName).textFieldStyle(.roundedBorder)
                Picker(L("優先度", "Priority"), selection: $keyPriority) { ForEach(Priority.allCases) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                Toggle(L("管理", "Manage"), isOn: $keyManage).toggleStyle(.checkbox)
                Button(L("鍵を作る", "Create key")) { state.addKey(name: keyName, priority: keyPriority, canManage: keyManage); keyName = "" }
                    .buttonStyle(PillButton(strong: true)).disabled(keyName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            note(L("優先度の高い頼みが先に動きます（同じなら先に来た順）。鍵のないアプリは「ふつう」です。",
                   "Higher-priority requests run first; equal ones run in arrival order. Apps without a key are Normal."))
        }.glowCard()
    }

    private var background: some View {
        VStack(alignment: .leading, spacing: 10) {
            section(L("動かし方", "Running"), "menubar.rectangle")
            Toggle(L("窓を閉じてもメニューバーで動き続ける", "Keep running in the menu bar after closing the window"), isOn: $state.keepRunning)
            Toggle(L("ログインしたら、窓を出さずに API を始める", "At login, start the API without opening a window"), isOn: $state.openAtLogin)
            note(L("次のログインから効きます。アプリを別の場所に動かしたら、一度このアプリを開いてください。",
                   "Takes effect from the next login. If you move the app, open it once."))
        }.glowCard()
    }
}

extension Priority {
    var title: String { switch self { case .low: L("低い", "Low"); case .normal: L("ふつう", "Normal"); case .high: L("高い", "High") } }
}
