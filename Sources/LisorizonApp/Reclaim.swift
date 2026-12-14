import AgentCore
import AppKit
import Foundation
import MacSensors
import ProtectionCore
import ServerCore
import UserNotifications

/// メモリを空ける：使っていないプログラムを閉じる（何を閉じてよいかの決まりは ProtectionCore の MemoryReclaim）
extension AppState {
    /// いま動いているものの様子（アプリの名前・前に出ているか・使っていない時間を足す）
    /// working：裏で働いているもの（調べるのに 1 秒かかるので、自動で閉じるときだけ渡す）
    func reclaimSnapshot(working: Set<Int32> = []) -> (processes: [MemoryReclaim.Process], pidFiles: [String: Int32]) {
        let s = config.memory.normalized
        var list = MacProcesses.list()
        let now = ProcessInfo.processInfo.systemUptime
        var apps: [Int32: NSRunningApplication] = [:]
        for a in NSWorkspace.shared.runningApplications { apps[a.processIdentifier] = a }
        let needArguments = s.registered.contains { !($0.arguments ?? "").isEmpty }
        for i in list.indices {
            let pid = list[i].pid
            list[i].isWorking = working.contains(pid)
            if let a = apps[pid] {
                list[i].appID = a.bundleIdentifier
                list[i].displayName = a.localizedName
                list[i].isApp = a.activationPolicy == .regular
                list[i].isFrontmost = a.isActive
                // 前に出たのを見ていなければ、lisorizon を始めたとき（またはアプリを開いたとき）から使っていないとみなす
                let opened = a.launchDate.map { now - Date().timeIntervalSince($0) } ?? launchedAt
                list[i].idleSeconds = a.isActive ? 0 : now - (appActiveAt[pid] ?? max(launchedAt, opened))
            }
            if needArguments, list[i].ownedByUser { list[i].arguments = MacProcesses.arguments(pid) }
        }
        var files: [String: Int32] = [:]
        for r in s.registered { if let f = r.pidFile, !f.isEmpty, let pid = MacProcesses.pid(file: f) { files[f] = pid } }
        return (list, files)
    }

    func refreshReclaim() {
        let snap = reclaimSnapshot(working: MacProcesses.awakePIDs())
        reclaimCandidates = MemoryReclaim.candidates(snap.processes, settings: config.memory, selfPID: getpid(), pidFiles: snap.pidFiles)
    }

    /// needGB だけ空くまで閉じる（nil なら登録したものを全部）。閉じたものと、実際に空いた GB を返す
    @discardableResult
    func reclaimMemory(needGB: Double?, onlyRegistered: Bool, why: String) async -> (closed: [MemoryReclaim.Candidate], freedGB: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        reclaimAsked = reclaimAsked.filter { now - $0.value < 600 }
        let snap = reclaimSnapshot(working: onlyRegistered ? [] : await MacProcesses.workingPIDs())
        let candidates = MemoryReclaim.candidates(snap.processes, settings: config.memory, selfPID: getpid(), pidFiles: snap.pidFiles)
        reclaimCandidates = candidates
        let plan = MemoryReclaim.plan(candidates, needGB: needGB, settings: config.memory, onlyRegistered: onlyRegistered, skip: Set(reclaimAsked.keys))
        guard !plan.isEmpty else { return ([], 0) }
        let before = MacSensorReader.memory()?.availableGB ?? 0
        var closed: [MemoryReclaim.Candidate] = []
        for c in plan where close(c, path: snap.processes.first { $0.pid == c.pid }?.path ?? "") { closed.append(c) }
        guard !closed.isEmpty else { return ([], 0) }
        // 閉じたプログラムのメモリが戻るのを待つ（最大 10 秒）
        let expect = closed.reduce(0) { $0 + $1.gb }
        let target = before + min(expect, needGB ?? expect) * 0.8
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(500))
            if (MacSensorReader.memory()?.availableGB ?? 0) >= target { break }
        }
        let freed = max(0, (MacSensorReader.memory()?.availableGB ?? before) - before)
        let names = closed.map { String(format: "%@（約 %.1f GB）", $0.name, $0.gb) }.joined(separator: "、")
        record(L("\(names) を閉じた（\(why)）", "Closed \(names) (\(why))"))
        notifyReclaim(closed.map(\.name), why: why)
        refreshReclaim()
        return (closed, freed)
    }

    /// 閉じるよう頼む。閉じてよいかを、閉じる直前にもう一度確かめる（番号が別のプログラムに使い回されていないか）
    @discardableResult
    func close(_ c: MemoryReclaim.Candidate, path: String) -> Bool {
        guard !path.isEmpty, MacProcesses.path(c.pid) == path, c.pid != getpid() else { return false }
        reclaimAsked[c.pid] = ProcessInfo.processInfo.systemUptime
        switch c.kind {
        case .registered:
            // 終了の合図を送り、8 秒たっても動いていれば強制終了する（閉じてよい一覧に登録したものだけ）
            guard kill(c.pid, SIGTERM) == 0 else { return false }
            let pid = c.pid
            Task.detached {
                try? await Task.sleep(for: .seconds(8))
                if MacProcesses.isRunning(pid, path: path) { kill(pid, SIGKILL) }
            }
            return true
        case .idleApp, .app:
            // アプリにはふつうの終了を頼む（保存していない書類があれば、アプリがたずねる）
            return NSRunningApplication(processIdentifier: c.pid)?.terminate() ?? false
        }
    }

    /// 画面の「閉じる」
    func closeByHand(_ c: MemoryReclaim.Candidate) {
        let snap = reclaimSnapshot()
        // 画面に出したあとで、守るものに変わっていないか確かめる
        guard MemoryReclaim.candidates(snap.processes, settings: config.memory, selfPID: getpid(), pidFiles: snap.pidFiles).contains(where: { $0.pid == c.pid }),
              close(c, path: snap.processes.first { $0.pid == c.pid }?.path ?? "") else { return }
        record(String(format: L("%@ を閉じた（約 %.1f GB・画面から）", "Closed %@ (about %.1f GB, by hand)"), c.name, c.gb))
        Task { try? await Task.sleep(for: .seconds(2)); refreshReclaim() }
    }

    /// 閉じてよい一覧に入れる（アプリは ID、そのほかは実行ファイルの場所で見分ける）
    func allowClosing(_ c: MemoryReclaim.Candidate) {
        guard let p = reclaimSnapshot().processes.first(where: { $0.pid == c.pid }) else { return }
        let rule = p.appID.map { MemoryReclaim.Rule(name: c.name, appID: $0) } ?? MemoryReclaim.Rule(name: c.name, process: p.path)
        if !config.memory.registered.contains(rule) { config.memory.registered.append(rule) }
        refreshReclaim()
    }

    /// 閉じない一覧に入れる
    func neverClose(_ c: MemoryReclaim.Candidate) {
        guard let p = reclaimSnapshot().processes.first(where: { $0.pid == c.pid }) else { return }
        let key = p.appID ?? p.name
        if !config.memory.protected.contains(key) { config.memory.protected.append(key) }
        refreshReclaim()
    }

    /// モデルの読み込みで足りないとき（足りない GB → 空いた GB。閉じなければ 0）
    func autoReclaim(_ shortGB: Double) async -> Double {
        guard config.memory.autoReclaim else { return 0 }
        let why = L("モデルを読み込むため", "to load a model")
        var freed = 0.0, any = false
        // 先に、登録したものとブラウザの古いタブで空ける。足りなければ、使っていないアプリに終了を頼む（ブラウザを丸ごと閉じずに済むように）
        if config.memory.closeOldTabs {
            let r = await reclaimMemory(needGB: shortGB, onlyRegistered: true, why: why)
            freed += r.freedGB; any = !r.closed.isEmpty
            if freed < shortGB {
                let t = await closeOldTabs(needGB: shortGB - freed, why: why)
                freed += t.freedGB; any = any || t.closed > 0
            }
        }
        if freed < shortGB {
            let r = await reclaimMemory(needGB: shortGB - freed, onlyRegistered: false, why: why)
            freed += r.freedGB; any = any || !r.closed.isEmpty
        }
        return any ? max(freed, 0.01) : 0
    }

    func memoryJSON() -> JSON {
        refreshReclaim()
        let registered = reclaimCandidates.filter(\.isRegistered)
        return .object(["available_gb": .double(((MacSensorReader.memory()?.availableGB ?? 0) * 10).rounded() / 10),
                        "auto_reclaim": .bool(config.memory.autoReclaim),
                        "registered": .array(registered.map(Self.json)),
                        "recent": .array(reclaimLog.prefix(20).map { .string($0) })])
    }

    /// API の頼み：登録したものだけ閉じる
    func apiReclaim(_ needGB: Double?) async -> JSON {
        let r = await reclaimMemory(needGB: needGB, onlyRegistered: true, why: L("API で頼まれた", "requested through the API"))
        return .object(["closed": .array(r.closed.map(Self.json)), "freed_gb": .double((r.freedGB * 10).rounded() / 10),
                        "available_gb": .double(((MacSensorReader.memory()?.availableGB ?? 0) * 10).rounded() / 10)])
    }

    private static func json(_ c: MemoryReclaim.Candidate) -> JSON {
        .object(["name": .string(c.name), "pid": .int(Int(c.pid)), "gb": .double((c.gb * 10).rounded() / 10)])
    }

    func record(_ line: String) {
        let f = DateFormatter(); f.dateFormat = "M/d HH:mm"
        reclaimLog.insert("\(f.string(from: Date())) \(line)", at: 0)
        if reclaimLog.count > 50 { reclaimLog.removeLast(reclaimLog.count - 50) }
    }

    func notifyReclaim(_ names: [String], why: String) {
        let title = L("メモリを空けました", "Freed memory")
        let body = L("\(names.joined(separator: "、")) を閉じました（\(why)）。", "Closed \(names.joined(separator: ", ")) (\(why)).")
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body
            try? await center.add(UNNotificationRequest(identifier: "reclaim-\(UUID().uuidString)", content: c, trigger: nil))
        }
    }
}
