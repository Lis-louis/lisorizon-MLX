import AgentCore
import AppKit
import Foundation
import MacSensors
import ProtectionCore

/// ブラウザの、長く見ていないタブを閉じてメモリを空ける（何を閉じてよいかの決まりは ProtectionCore の BrowserTabs）
extension AppState {
    /// いま動いている、対応するブラウザ
    private var runningBrowsers: [(id: String, name: String)] {
        BrowserTabs.browsers.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.id).isEmpty }
    }

    /// 設定を入れたとき：許可の窓を出す（動いていないブラウザは、次に画面から頼んだときにたずねる）
    func askTabPermission() {
        let ids = runningBrowsers.map(\.id)
        Task {
            for id in ids {
                // 答えるまで戻らないので、画面を止めないよう別のところで待つ
                tabPermission[id] = await Task.detached { BrowserControl.permission(id, ask: true) }.value
            }
            tabsCheckedAt = 0
            watchTabs()
        }
    }

    /// 1 分に 1 度、どのタブを見ているかを覚える。許可の窓は出さない
    func watchTabs() {
        guard config.memory.closeOldTabs else { if !openTabs.isEmpty { openTabs = []; tabTracker = .init() }; return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - tabsCheckedAt >= 60, !closingTabs else { return }
        tabsCheckedAt = now
        Task { await readTabs() }
    }

    private func readTabs() async {
        var all: [BrowserTabs.Tab] = []
        for b in runningBrowsers {
            tabPermission[b.id] = BrowserControl.permission(b.id, ask: false)
            guard tabPermission[b.id] == .granted else { continue }
            if let t = await BrowserControl.tabs(b.id) { all += t } else { all += openTabs.filter { $0.browser == b.id } }   // 読めなかったときは、前の様子のまま
        }
        tabTracker.observe(all, now: ProcessInfo.processInfo.systemUptime)
        openTabs = all
    }

    /// 閉じてよいタブ（長く見ていない順）
    var oldTabs: [BrowserTabs.Tab] {
        BrowserTabs.stale(openTabs, tracker: tabTracker, settings: config.memory, now: ProcessInfo.processInfo.systemUptime, skip: refusedTabs)
    }

    /// needGB だけ空くまで、長く見ていないタブを少しずつ閉じる（nil なら全部：画面の「閉じる」）
    @discardableResult
    func closeOldTabs(needGB: Double?, why: String) async -> (closed: Int, freedGB: Double) {
        guard config.memory.closeOldTabs, !closingTabs else { return (0, 0) }
        closingTabs = true
        defer { closingTabs = false }
        await readTabs()
        var done = 0, freed = 0.0
        for b in runningBrowsers where tabPermission[b.id] == .granted {
            var closed = 0
            while needGB.map({ freed < $0 }) ?? true {
                let old = oldTabs.filter { $0.browser == b.id }
                guard !old.isEmpty, !closing else { break }
                let before = browserGB(b.id)
                let count = needGB.map { BrowserTabs.batch(needGB: $0 - freed, browserGB: before, tabs: openTabs.filter { $0.browser == b.id }.count) } ?? 20
                let batch = Array(old.prefix(count))
                let gone = await BrowserControl.close(batch, in: b.id)
                let goneIDs = Set(gone.map(\.id))
                refusedTabs.formUnion(batch.map(\.id).filter { !goneIDs.contains($0) })
                openTabs.removeAll { goneIDs.contains($0.id) }
                remember(gone)
                closed += gone.count
                try? await Task.sleep(for: .seconds(2))   // メモリが戻るのを待つ
                let back = max(0, before - browserGB(b.id))
                freed += back
                // 閉じても空かないなら、残りを閉じてもむだ（ブラウザが眠らせたタブなど）
                if needGB != nil, back < BrowserTabs.worthGB { break }
            }
            guard closed > 0 else { continue }
            done += closed
            let what = L("\(b.name) の長く見ていないタブ \(closed) 個", "\(closed) old \(b.name) tabs")
            record(L("\(what)を閉じた（約 \(String(format: "%.1f", freed)) GB・\(why)）", "Closed \(what) (about \(String(format: "%.1f", freed)) GB, \(why))"))
            notifyReclaim([what + L("（設定の「メモリ」から開き直せます）", " (reopen them in Settings › Memory)")], why: why)
        }
        return (done, freed)
    }

    /// ブラウザと、その手伝いのプログラムのメモリ
    private func browserGB(_ id: String) -> Double {
        let list = MacProcesses.list()
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).reduce(0) { $0 + MemoryReclaim.groupGB($1.processIdentifier, in: list) }
    }

    // MARK: 閉じたタブ

    static func loadClosedTabs() -> [BrowserTabs.Closed] {
        (try? Data(contentsOf: Paths.closedTabs)).flatMap { try? JSONDecoder().decode([BrowserTabs.Closed].self, from: $0) } ?? []
    }
    private func remember(_ tabs: [BrowserTabs.Tab]) {
        guard !tabs.isEmpty else { return }
        closedTabs = Array((tabs.map { BrowserTabs.Closed($0, at: Date()) } + closedTabs).prefix(500))
        saveClosedTabs()
    }
    private func saveClosedTabs() {
        guard let d = try? JSONEncoder().encode(closedTabs) else { return }
        try? FileManager.default.createDirectory(at: Paths.home, withIntermediateDirectories: true)
        try? d.write(to: Paths.closedTabs, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Paths.closedTabs.path)
    }
    /// 元のブラウザで開き直す
    func reopen(_ tabs: [BrowserTabs.Closed]) {
        for (browser, list) in Dictionary(grouping: tabs, by: \.browser) {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser) else { continue }
            let urls = list.compactMap { URL(string: $0.url) }
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: .init()) { _, _ in }
        }
        let ids = Set(tabs.map(\.id))
        closedTabs.removeAll { ids.contains($0.id) }
        saveClosedTabs()
    }
    func forgetClosedTabs() { closedTabs = []; saveClosedTabs() }
}
