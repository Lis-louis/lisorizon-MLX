import AgentCore
import AppKit
import Foundation
import Hub
import LisorizonEngine
import MacSensors
import Observation
import ProtectionCore
import ServerCore
import UserNotifications

/// モデルを画像の形で読み込むか
enum VisionMode: String, CaseIterable, Identifiable {
    case auto, text, vision
    var id: String { rawValue }
    var title: String { switch self { case .auto: L("自動", "Automatic"); case .text: L("文だけ", "Text only"); case .vision: L("画像も読む", "Text and images") } }
    var flag: Bool? { switch self { case .auto: nil; case .text: false; case .vision: true } }
}

/// API が画面の処理を待たずに読むための写し
final class Shared: @unchecked Sendable {
    private let lock = NSLock()
    private var _keys: [APIKey] = [], _required = false, _autoLoad = true, _vision: [String: Bool] = [:], _download: JSON = .null
    var access: (keys: [APIKey], required: Bool, autoLoad: Bool) { lock.withLock { (_keys, _required, _autoLoad) } }
    func set(keys: [APIKey], required: Bool, autoLoad: Bool) { lock.withLock { _keys = keys; _required = required; _autoLoad = autoLoad } }
    func vision(_ name: String) -> Bool? { lock.withLock { _vision[name] } }
    func set(vision: [String: Bool]) { lock.withLock { _vision = vision } }
    var download: JSON { lock.withLock { _download } }
    func set(download: JSON) { lock.withLock { _download = download } }
}

/// 許可を待っている道具
struct PendingApproval: Identifiable {
    let id = UUID()
    let request: ApprovalRequest
    let answer: CheckedContinuation<ApprovalDecision, Never>
}

@MainActor @Observable final class AppState {
    static let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"

    // MARK: 様子
    var models: [ModelInfo] = []
    var loaded: [LoadedModel] = []
    /// 画面の会話で使うモデル
    var chatModel: String? { didSet { if let m = chatModel, m != config.chat.model { config.chat.model = m } } }
    var loadingName: String?
    var speed: Double?
    var error: String?
    var decision = Decision(duty: 0)
    var reading = Reading()
    var download: Double?
    var downloadName: String?
    var serverOn = false
    /// 作ったばかりの鍵（一度だけ見せる）
    var newKey: (name: String, secret: String)?
    var waiting = 0
    /// 会話のモデルの、会話の長さの上限（ふつう・作業）
    var limits: (chat: Int, work: Int)?

    // MARK: 設定（config.json。CLI と同じファイル）
    var config: AppConfig { didSet { if config != oldValue { configChanged(from: oldValue) } } }
    var keys: [APIKey] = [] { didSet { saveKeys(); share() } }
    /// 起動の指定（-port）で決めた口。保存はしない
    private let portOverride: Int?
    var port: Int { portOverride ?? config.api.port }
    var folder: URL { config.models.folder.map { URL(fileURLWithPath: $0) } ?? Paths.defaultModels }
    var visionModes: [String: VisionMode] {
        get { config.models.vision.compactMapValues(VisionMode.init(rawValue:)) }
        set { config.models.vision = newValue.filter { $0.value != .auto }.mapValues(\.rawValue) }
    }
    /// 窓を出さずに始めた（ログイン時など）
    let hidden: Bool
    var settingsTab = SettingsTab.general

    // MARK: 会話
    var conversations: [ConversationHeader] = []
    var current = Conversation()
    var query = "" { didSet { reloadList() } }
    var generating = false
    var status: AgentStatus = .idle
    var approval: PendingApproval?
    /// 最後の返事の入力の字句数と上限
    var usage: (prompt: Int, limit: Int)?
    var attachments: [Attachment] = []
    var memoryItems: [MemoryItem] = []
    var mcpProblems: [String: String] = [:]
    /// 会話ごとの「この会話では許す」
    var allowed: [UUID: Set<String>] = [:]
    /// 使えるスキル（利用者のものと、いまの作業フォルダのもの）
    var skills: [Skill] = []
    /// いまの会話で、ファイルの控えがある頼み（発言の id）
    var checkpointTurns: Set<UUID> = []
    /// 定期実行の様子（画面に出す）
    var scheduleNote: [UUID: String] = [:]
    var lastScheduleCheck = Date.distantPast

    private let modelLog: ModelLog
    let pool: ModelPool
    let store = ConversationStore()
    let memory = MemoryStore()
    let mcp = MCPHub()
    private let shared = Shared()
    private let governor: Governor
    private var server: APIServer?
    var job: Task<Void, Never>?
    private var downloadJob: Task<Void, Never>?
    private var swapHaltSince: Date?
    /// 新しい版（無ければ nil）
    var update: Release?
    var checkingUpdate = false
    /// アプリの中からの更新（使えない組み立てでは nil）と、その様子
    @ObservationIgnored private(set) var updater: AppUpdater?
    var canUpdateInApp: Bool { AppUpdater.isAvailable }
    var updateStage: AppUpdater.Stage?
    let launchedAt = ProcessInfo.processInfo.systemUptime
    // MARK: メモリを空ける（Reclaim.swift）
    /// アプリが最後に前に出た時刻（起動からの秒）
    var appActiveAt: [Int32: Double] = [:]
    /// 閉じるよう頼んだ時刻（閉じなかったものに、すぐ頼み直さない）
    var reclaimAsked: [Int32: Double] = [:]
    /// 閉じたものの記録（新しい順）
    var reclaimLog: [String] = []
    /// 画面に出す、いま閉じられるもの
    var reclaimCandidates: [MemoryReclaim.Candidate] = []
    /// ブラウザのタブを最後に見た時刻・いま開いているタブ・閉じたタブ（BrowserTabsState.swift）
    @ObservationIgnored var tabTracker = BrowserTabs.Tracker()
    var openTabs: [BrowserTabs.Tab] = []
    var closedTabs: [BrowserTabs.Closed] = AppState.loadClosedTabs()
    /// 閉じようとしたが残ったタブ（ページが引き止めたもの）。もう閉じようとしない
    @ObservationIgnored var refusedTabs: Set<String> = []
    @ObservationIgnored var tabsCheckedAt = 0.0
    @ObservationIgnored var closingTabs = false
    var tabPermission: [String: BrowserControl.Permission] = [:]
    /// 使っていないモデルや、スワップしそうなときにモデルを降ろす
    private var memoryGuard = MemoryGuard(idleSeconds: 600)
    var closing = false
    private var switching = false
    private var watcher: DispatchSourceFileSystemObject?
    private let cliKey: APIKey

    /// 画像をつくるところと、その画面を出しているか
    let studio: Studio
    let library: LibraryKeeper
    let training: TrainingDesk
    let styles: StyleDesk
    /// 右側に出す画面
    enum Page { case chat, create, train }
    var page = Page.chat

    init() {
        let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let cfg = ConfigFile.load() ?? Self.migrate()
        config = cfg
        AppLanguage.shared.choice = cfg.general.language
        let sensors = MacSensorReader()
        governor = Governor(settings: cfg.protection.level.settings, read: { sensors.read() })
        // 起動の指定（-port 18081 など）。文字でも数でも受ける
        let p = (args["port"] as? String).flatMap(Int.init) ?? (args["port"] as? Int)
        portOverride = p.flatMap { (1024...65535).contains($0) ? $0 : nil }
        hidden = (args["hidden"] as? String) == "YES"
        let modelLog = ModelLog(url: Paths.modelLog)
        self.modelLog = modelLog
        pool = ModelPool(policy: .init(budgetGB: 1), log: { modelLog.write($0) })
        studio = Studio(pool: pool, governor: governor)
        library = LibraryKeeper(pool: pool, governor: governor)
        training = TrainingDesk(pool: pool, governor: governor)
        styles = StyleDesk(pool: pool, governor: governor)
        modelLog.write("start version=\(Self.version) hidden=\(hidden)")
        cliKey = CLIToken.key()
        keys = Self.loadKeys()
        chatModel = nil
        memoryGuard.idleSeconds = Double(cfg.models.unloadAfterMinutes * 60)
        try? ConfigFile.save(config)
        share()
        applyPolicy()
        governor.start()
        training.changed = { [weak self] in self?.refresh() }
        reloadList()
        memoryItems = memory.items
        refreshSkills()
        watchConfig()
        // 初めからオン。アプリを動かしたときは場所を直す
        if !config.general.openAtLogin { LoginItem.set(false) } else if Installed.inApplications || LoginItem.isOn { LoginItem.set(true) }
        // CLI の「lisorizon serve」：API を始める
        DistributedNotificationCenter.default().addObserver(forName: .init("com.lisorizon.mlx.serve"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { _ = Task { await self.toggleServer(true, remember: false) } }
        }
        // CLI が保存した会話も一覧に出す
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.reloadList(); self.reloadMemory() }
        }
        // 使っていないアプリを見分けるため、前に出た時刻を覚える
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { if let pid { self.appActiveAt[pid] = ProcessInfo.processInfo.systemUptime } }
        }
        if AppUpdater.isAvailable { updater = AppUpdater(state: self) }
        Task { await self.applyLaunchArguments() }
        Task { while !Task.isCancelled { await self.tick(); try? await Task.sleep(for: .seconds(1)) } }
    }

    /// 前の版（UserDefaults）の設定を移す
    private static func migrate() -> AppConfig {
        let d = UserDefaults.standard
        var c = AppConfig()
        if let p = d.string(forKey: "preset"), let l = ProtectionLevel(rawValue: p) { c.protection.level = l }
        c.models.folder = d.string(forKey: "folder")
        if d.object(forKey: "port") != nil, (1024...65535).contains(d.integer(forKey: "port")) { c.api.port = d.integer(forKey: "port") }
        c.api.enabled = d.bool(forKey: "apiOn")
        c.api.autoLoad = d.object(forKey: "autoLoad") as? Bool ?? true
        c.api.requireKey = d.bool(forKey: "requireKey")
        if d.object(forKey: "memoryPercent") != nil { c.models.memoryPercent = d.integer(forKey: "memoryPercent") }
        c.general.keepRunning = d.bool(forKey: "keepRunning")
        c.models.vision = (d.dictionary(forKey: "visionModes") as? [String: String]) ?? [:]
        return c.normalized
    }

    private func configChanged(from old: AppConfig) {
        if config.general.checkUpdates != old.general.checkUpdates { updater?.sync() }
        let n = config.normalized
        if n != config { config = n; return }
        try? ConfigFile.save(config)
        if old.general.language != config.general.language {
            AppLanguage.shared.choice = config.general.language
            if !Paths.isCustomHome { AppLanguage.saveForSystemParts(config.general.language) }
        }
        if old.general.openAtLogin != config.general.openAtLogin { LoginItem.set(config.general.openAtLogin) }
        if !old.memory.closeOldTabs, config.memory.closeOldTabs { askTabPermission() }
        if old.protection.level != config.protection.level { governor.settings = config.protection.level.settings }
        if old.models.folder != config.models.folder { refresh() }
        memoryGuard.idleSeconds = Double(config.models.unloadAfterMinutes * 60)
        if old.models != config.models || old.chat.contextMode != config.chat.contextMode || old.chat.contextTokens != config.chat.contextTokens
            || old.chat.growForWork != config.chat.growForWork { applyPolicy() }
        share()
    }

    /// CLI などが設定のファイルを書きかえたら読み直す
    private func watchConfig() {
        let dir = Paths.home
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = Darwin.open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let c = ConfigFile.load(), c != self.config else { return }
                self.config = c
            }
        }
        src.setCancelHandler { Darwin.close(fd) }
        src.resume()
        watcher = src
    }

    private func share() {
        shared.set(keys: keys + [cliKey], required: config.api.requireKey, autoLoad: config.api.autoLoad)
        shared.set(vision: visionModes.compactMapValues(\.flag))
    }

    var memoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    /// Mac のメモリのこの割合以上を使うモデルは、1 つだけ動かす（最低限の保護。設定では変えない）
    static let largeShare = 0.4
    /// 大きいモデルか（ほかのモデルと並べて読み込まない）
    func isLarge(_ m: ModelInfo) -> Bool { m.kind == .chat && PoolPlanner.cost(m.gb) >= memoryGB * Self.largeShare }
    var budgetGB: Double { memoryGB * Double(config.models.memoryPercent) / 100 }
    /// 大きすぎるモデルは読み込まない（スワップを防ぐ）
    func fits(_ m: ModelInfo) -> Bool { PoolPlanner.cost(m.gb) <= budgetGB }

    private func applyPolicy() {
        let shared = self.shared, governor = self.governor
        let policy = ModelPool.Policy(budgetGB: budgetGB, vision: { shared.vision($0) }, blocker: {
            let why = governor.decision.reasons
            if why.contains(.swap) || why.contains(.memory) { return L("メモリが足りないため、読み込めません。", "Memory is low, so the model was not loaded.") }
            return nil
        }, available: { MacSensorReader.memory()?.availableGB }, lowMemory: { need, free in
            String(format: L("空いているメモリが足りないため、読み込みませんでした（要るのは約 %.0f GB、空きは %.0f GB）。ほかのアプリを閉じてから試してください。",
                             "Not enough free memory, so the model was not loaded (needs about %.0f GB, %.0f GB free). Close other apps and try again."), need, free)
        }, reclaim: { [weak self] short in await self?.autoReclaim(short) ?? 0 },
        largeGB: memoryGB * Self.largeShare, contextMode: config.chat.contextMode, contextTokens: config.chat.contextTokens, growForWork: config.chat.growForWork,
        // キューで待つほかのアプリの頼みは、ほかのアプリのモデルが「使っていないモデルを降ろす」時間で自然に降りるまで待つ
        appKeepSeconds: Double(max(config.models.unloadAfterMinutes, 1) * 60))
        let pool = self.pool
        Task { await pool.setPolicy(policy) }
    }

    /// 読み込んである会話のモデル。埋め込み・画像・動画のモデルと、学習の間だけの場所は入らない
    var chatReady: [LoadedModel] {
        let chat = Set(models.filter { $0.kind == .chat }.map(\.name))
        return loaded.filter { !$0.loading && chat.contains($0.name) }
    }

    private func tick() async {
        (decision, reading) = governor.status
        loaded = await pool.loaded
        waiting = await pool.gate.waitingCount
        if Date().timeIntervalSince(lastScheduleCheck) >= 20 { lastScheduleCheck = Date(); checkSchedules() }
        let ready = chatReady.map(\.name)
        // しばらく使わずに降ろしたモデルは、選んだままにする（次に送ると読み込み直す）。フォルダから消えたときだけ外す
        if let c = chatModel, !models.contains(where: { $0.name == c }), !generating { chatModel = nil }
        if chatModel == nil { chatModel = ready.contains(config.chat.model ?? "") ? config.chat.model : ready.first }
        if let m = chatModel { limits = (await pool.contextLimit(m, task: .chat), await pool.contextLimit(m, task: .work)) } else { limits = nil }
        await guardMemory()
        watchTabs()
        updater?.resume()
        if updater == nil, config.general.checkUpdates, !checkingUpdate, ProcessInfo.processInfo.systemUptime - launchedAt > 20,
           Date().timeIntervalSince(UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast) > Updates.interval {
            Task { await checkForUpdates() }
        }
        // スワップ・メモリの停止は、休むだけでは減らない。30 秒続いたらモデルを降ろす
        if decision.reasons.contains(.swap) || decision.reasons.contains(.memory), !loaded.isEmpty {
            let since = swapHaltSince ?? Date(); swapHaltSince = since
            if Date().timeIntervalSince(since) > 30 {
                swapHaltSince = nil
                stop()
                await pool.unloadForProtection(reason: .protection, detail: Self.memoryDetail(reading))
                loaded = await pool.loaded
            }
        } else { swapHaltSince = nil }
    }

    /// 新しい版が出たかを確かめる。manual（利用者が押した）なら、結果を知らせる
    func checkForUpdates(manual: Bool = false) async {
        if let updater { if manual { updater.check() }; return }
        guard !checkingUpdate, Self.version != "dev" || manual else { return }
        checkingUpdate = true
        defer { checkingUpdate = false }
        let d = UserDefaults.standard
        d.set(Date(), forKey: "lastUpdateCheck")
        do {
            if let r = try await Updates.latest(current: Self.version), Updates.isNewer(r.version, than: Self.version) {
                update = r
                if manual { error = L("新しい版 \(r.version) が出ています。左の欄の下の案内から入手できます。", "Version \(r.version) is available. Get it from the button at the bottom of the sidebar.") }
                else { notifyUpdate(r) }
            } else {
                update = nil
                if manual { error = L("最新の版です（\(Self.version)）。", "You're up to date (\(Self.version)).") }
            }
        } catch {
            // つながらないときは、1 時間後にもう一度
            d.set(Date().addingTimeInterval(3600 - Updates.interval), forKey: "lastUpdateCheck")
            if manual { self.error = L("確かめられませんでした。ネットにつながっているか確かめてください。", "Couldn't check. Make sure you're connected to the internet.") }
        }
    }

    /// Mac の通知で知らせる。同じ版は一度だけ
    private func notifyUpdate(_ r: Release) {
        let d = UserDefaults.standard
        guard d.string(forKey: "notifiedVersion") != r.version else { return }
        let title = L("lisorizon-MLX の新しい版が出ました", "A new version of lisorizon-MLX is available")
        let body = L("\(r.name) を入れられます。押すと、ダウンロードのページを開きます。", "\(r.name) is ready. Click to open the download page.")
        let id = "update-\(r.version)", link = r.url.absoluteString, version = r.version
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body; c.sound = .default; c.userInfo = ["url": link]
            do { try await center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil)); d.set(version, forKey: "notifiedVersion") } catch {}
        }
    }

    /// 新しい版を入れられることを、Mac の通知で知らせる。同じ版は一度だけ
    func notifyReady(_ version: String) {
        let d = UserDefaults.standard
        guard d.string(forKey: "notifiedVersion") != version else { return }
        let title = L("lisorizon-MLX を更新できます", "lisorizon-MLX is ready to update")
        let body = L("\(version) の準備ができました。アプリの左の欄の下の「更新する」を押すと、入れ替えて開き直します。", "Version \(version) is ready. Click Update at the bottom of the sidebar to install it and reopen the app.")
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body; c.sound = .default
            do { try await center.add(UNNotificationRequest(identifier: "ready-\(version)", content: c, trigger: nil)); d.set(version, forKey: "notifiedVersion") } catch {}
        }
    }

    /// リリースのページを開く（このリポジトリのページだけ）
    func openRelease(_ r: Release) {
        guard r.url.absoluteString.hasPrefix(Updates.pages) else { return }
        NSWorkspace.shared.open(r.url)
    }

    /// 使っていないモデルを降ろす。Mac がメモリの圧迫を知らせたときや、スワップへ書き出し始めたときは、すぐ降ろす
    private func guardMemory() async {
        let models = loaded.map { MemoryGuard.Model(name: $0.name, busy: $0.busy || $0.loading, idleSeconds: $0.idleSeconds) }
        guard let action = memoryGuard.check(reading, models: models, now: ProcessInfo.processInfo.systemUptime) else { return }
        switch action {
        case .unload(let names, let r):
            let names = names.filter { !(chatModel == $0 && generating) }
            if r == .idle { for n in names { await pool.unload(n, reason: .idle) } }
            else { await pool.unloadForProtection(names, reason: Self.unloadReason(r), detail: Self.memoryDetail(reading)) }
            loaded = await pool.loaded
        case .unloadAll(let r):
            stop()
            await pool.unloadForProtection(reason: Self.unloadReason(r), detail: Self.memoryDetail(reading))
            loaded = await pool.loaded
        }
        // 降ろしたことは窓で知らせない（2026-12-15 Louis）。理由は記録と状態（last_unload）に残り、次に送ると読み込み直す
    }

    private static func unloadReason(_ r: MemoryGuard.Reason) -> UnloadReason {
        switch r { case .idle: .idle; case .pressure: .memoryPressure; case .swapping: .swapping; case .swapGrew: .swapGrew }
    }
    /// 降ろしたときの Mac の様子（記録に残す）
    private static func memoryDetail(_ r: Reading) -> String {
        [r.availableGB.map { String(format: "free_gb=%.1f", $0) }, r.swapGB.map { String(format: "swap_gb=%.1f", $0) },
         "pressure=\(r.memory)"].compactMap { $0 }.joined(separator: " ")
    }

    // MARK: モデル

    func refresh() { show(ModelScanner.scan(folder)) }

    /// 起動したときの 1 回目。外付けのディスクなどでは、macOS の許可の窓に答えるまで戻らないことがあるので、裏で調べて、画面と API は先に動かす
    private func firstScan() async {
        let folder = self.folder
        let scan = Task.detached { ModelScanner.scan(folder) }
        let done = Task { @MainActor in
            let found = await scan.value
            if self.folder == folder { self.show(found) } else { self.refresh() }
            if self.error == Self.waitingForFolder { self.error = nil }
        }
        // ふつうはすぐ終わる。長ければ、待たずに先へ進む
        let late = Task { @MainActor in
            try await Task.sleep(for: .seconds(3))
            if self.error == nil { self.error = Self.waitingForFolder }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let once = Once { c.resume() }
            Task { await done.value; late.cancel(); once.run() }
            Task { _ = try? await late.value; once.run() }
        }
    }
    private static var waitingForFolder: String {
        L("モデルのフォルダを開けるのを待っています。macOS の許可の窓が出ていたら「許可」を押してください。", "Waiting to open the models folder. If macOS is asking for permission, click Allow.")
    }

    private func show(_ found: [ModelInfo]) {
        models = found.filter { m in MediaCatalog.model(m.name).map(mayUse) ?? true }
        let list = models, pool = self.pool
        Task { await pool.setCatalog(list) }
    }

    func state(of m: ModelInfo) -> LoadedModel? { loaded.first { $0.name == m.name } }

    func load(_ m: ModelInfo) async {
        guard loadingName == nil else { return }
        guard fits(m) else { error = L("このモデルは、モデルに使うメモリの上限より大きいです。", "This model is larger than the memory limit for models."); return }
        guard !governor.decision.isHalted else { error = L("保護のため停止中です。落ち着いてから試してください。", "Paused for protection. Try again once it settles."); return }
        loadingName = m.name
        defer { loadingName = nil }
        await pool.setCatalog(models)
        do { try await pool.load(m.name); if !closing, m.kind == .chat { chatModel = m.name } }
        catch let e as APIError { if !closing { error = e.status == 503 ? e.message : L("モデルを読み込めませんでした：", "Could not load the model: ") + e.message } }
        catch {}
        loaded = await pool.loaded
    }
    func unload(_ m: ModelInfo) async {
        if chatModel == m.name { stop() }
        await pool.unload(m.name)
        loaded = await pool.loaded
    }
    func unloadAll() async {
        stop()
        await pool.unloadAll()
        loaded = await pool.loaded
    }

    // MARK: 会話

    func reloadList() { conversations = store.list(query: query) }

    func newConversation(_ mode: ConversationMode, workspace: URL? = nil, project: UUID? = nil) {
        guard !generating else { return }
        page = .chat
        current = Conversation(mode: mode, model: chatModel, workspace: workspace?.path)
        current.project = project
        // プロジェクトのモデルが読み込んであれば、それに切り替える
        if let m = self.project(project)?.model, loaded.contains(where: { $0.name == m && !$0.loading }) { chatModel = m; current.model = m }
        usage = nil; attachments = []; checkpointTurns = []
        refreshSkills()
    }

    func open(_ id: UUID) {
        guard !generating else { return }
        page = .chat
        guard id != current.id, let c = store.load(id) else { return }
        current = c; usage = nil; attachments = []
        if let m = c.model, loaded.contains(where: { $0.name == m && !$0.loading }) { chatModel = m }
        checkpointTurns = Set(Checkpoints.turns(c.id))
        refreshSkills()
    }

    func delete(_ id: UUID) {
        guard !(generating && id == current.id) else { return }
        store.delete(id)
        Checkpoints.deleteAll(id)
        allowed[id] = nil
        if current.id == id { current = Conversation(mode: current.mode, model: chatModel) }
        reloadList()
    }

    func rename(_ id: UUID, _ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if current.id == id { current.title = t; save(current) }
        else if var c = store.load(id) { c.title = t; save(c) }
    }

    func save(_ c: Conversation) {
        guard config.chat.saveHistory, !c.messages.isEmpty else { return }
        try? store.save(c)
        reloadList()
    }

    /// 作業フォルダを決める（作業モード）
    func setWorkspace(_ url: URL) {
        guard !generating else { return }
        current.workspace = url.path
        if !current.messages.isEmpty { save(current) }
        refreshSkills()
    }

    func attach(_ urls: [URL]) {
        for u in urls {
            do { attachments.append(try Attachments.load(u)) }
            catch { self.error = L("添えられません：", "Could not attach: ") + "\(u.lastPathComponent) — \(error)" }
        }
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !generating, !text.isEmpty || !attachments.isEmpty else { return }
        var m = StoredMessage(role: "user", text: text, attachments: attachments)
        // 「/名前」ならスキルの手順書を添える
        do { _ = try Skills.attach(&m, toolContext(current).skills) } catch { self.error = "\(error)"; return }
        run(m)
        attachments = []
    }

    /// 作業フォルダの変更を点検してもらう
    func review() {
        guard !generating, current.mode == .work, let w = current.workspace else { return }
        let url = URL(fileURLWithPath: w)
        generating = true
        Task {
            let m = await Review.message(workspace: url)
            generating = false
            run(m)
        }
    }

    /// 縮める（要約）を今すぐ行う
    func compactNow() {
        guard !generating, let model = chatModel, current.messages.filter({ !$0.compacted }).count > 2 else { return }
        current.model = model
        let start = current, ctx = toolContext(start)
        let runner = AgentRunner(client: client, tools: [], context: ctx, host: AppHost(self, start.id))
        generating = true
        job = Task {
            do {
                let limit = await client.contextLimit(model: model, task: start.mode == .work ? .work : .chat)
                if let (s, ids) = try await runner.summarize(start, limit: limit), current.id == start.id {
                    current.apply(.compacted(summary: s, ids: ids)); save(current)
                }
            } catch is CancellationError {} catch let e as APIError { error = e.message } catch { self.error = "\(error)" }
            generating = false; status = .idle
        }
    }

    /// アプリだけの道具。画像・動画の道具はそのモデルがあるとき、資料の道具はフォルダを足したときだけ
    var appTools: [any AgentTool] {
        AppTools.all + (models.contains { $0.kind == .image } ? [GenerateImageTool(studio: studio, styles: styles.styles.map(\.info.name))] : [])
            + (models.contains { $0.kind == .video } ? [GenerateVideoTool(studio: studio)] : [])
            + (config.library.folders.isEmpty ? [] : [SearchLibraryTool { [library, folders = config.library.folders] in try await library.find($0, in: folders) }])
    }

    var client: LocalModelClient {
        let governor = self.governor
        return LocalModelClient(pool: pool, pacer: { GovernorPacer(governor) })
    }

    func toolContext(_ c: Conversation) -> ToolContext {
        let w = c.workspace.map { URL(fileURLWithPath: $0) }
        return ToolContext(mode: c.mode, workspace: w, folders: config.agent.folders.map { URL(fileURLWithPath: $0) }, config: config,
                           memory: config.chat.memory ? memory : nil, skills: Skills.enabled(config, workspace: c.mode == .work ? w : nil),
                           project: project(c.project))
    }

    func run(_ message: StoredMessage) {
        guard let model = chatModel else { error = L("先にモデルを選んでください。", "Choose a model first."); return }
        if current.mode == .work, current.workspace == nil { error = L("先に作業フォルダを選んでください。", "Choose a work folder first."); return }
        current.model = model
        let start = current, cfg = config
        var ctx = toolContext(start)
        // 頼みごとに、道具で変えるファイルの控えを取る（あとで戻せるように）
        if message.role == "user" { ctx.checkpoint = Checkpoints.Recorder(conversation: start.id, turn: message.id) }
        let useTools = start.tools ?? cfg.agent.tools
        generating = true; speed = nil; status = .thinking
        let host = AppHost(self, start.id), client = self.client, mcp = self.mcp
        job = Task {
            let mcpTools = useTools ? await mcp.tools(for: cfg.agent.mcp) : []
            mcpProblems = await mcp.problems
            let tools = useTools ? Toolbox.tools(for: ctx, extra: appTools, mcp: mcpTools) : []
            let runner = AgentRunner(client: client, tools: tools, context: ctx, host: host)
            runner.allowed = allowed[start.id] ?? []
            do {
                let done = try await runner.send(message, in: start)
                if current.id == done.id { current = done }
                save(done)
            } catch {
                if !(error is CancellationError) { self.error = (error as? APIError)?.message ?? "\(error)" }
                if current.id == start.id {
                    // 途中で止めた空の返事は残さない
                    if let last = current.messages.last, last.role == "assistant", last.text.isEmpty, last.toolCalls.isEmpty { current.messages.removeLast() }
                    save(current)
                }
            }
            allowed[start.id] = runner.allowed
            if current.id == start.id { checkpointTurns = Set(Checkpoints.turns(start.id)) }
            generating = false; status = .idle
            if let a = approval { approval = nil; a.answer.resume(returning: .deny) }
        }
    }

    func stop() {
        job?.cancel()
        if let a = approval { approval = nil; a.answer.resume(returning: .deny) }
    }

    func answer(_ d: ApprovalDecision) {
        guard let a = approval else { return }
        approval = nil
        a.answer.resume(returning: d)
    }

    fileprivate func apply(_ e: AgentEvent, _ id: UUID) {
        guard current.id == id else { return }
        current.apply(e)
        switch e {
        case .status(let s): status = s
        case .usage(let p, let l, let s): usage = (p, l); if s > 0 { speed = s }
        default: break
        }
    }

    fileprivate func ask(_ r: ApprovalRequest, _ c: CheckedContinuation<ApprovalDecision, Never>) {
        if let old = approval { old.answer.resume(returning: .deny) }
        guard generating else { c.resume(returning: .deny); return }
        approval = PendingApproval(request: r, answer: c)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    // MARK: 覚えておくこと

    func forget(_ id: UUID) { try? memory.remove(id); memoryItems = memory.items }
    func forgetAll() { try? memory.removeAll(); memoryItems = memory.items }
    func reloadMemory() { memoryItems = memory.items }

    // MARK: API

    /// - remember: 次に開いたときも同じにする（画面で切り替えたとき）
    func toggleServer(_ on: Bool, remember: Bool = true) async {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        if remember { config.api.enabled = on }
        server?.stop(); server = nil; serverOn = false
        guard on else { return }
        let governor = self.governor, shared = self.shared
        let context = ServerContext(pool: pool, pacer: { GovernorPacer(governor) }, access: { shared.access },
                                    protection: { Self.protectionJSON(governor.status) }, version: Self.version,
                                    paused: {
                                        let d = governor.decision
                                        guard d.isHalted else { return nil }
                                        return ("paused to protect this Mac (\(d.reasons.map { "\($0)" }.joined(separator: ", "))); try again later",
                                                Int(max(10, governor.settings.cooldownSeconds)))
                                    },
                                    pull: { name in try await MainActor.run { try self.pull(name) } },
                                    download: { shared.download },
                                    memory: { [weak self] in await self?.memoryJSON() ?? .null },
                                    reclaim: { [weak self] need in await self?.apiReclaim(need) ?? .null },
                                    web: { [weak self] r in
                                        guard let cfg = await self?.config.web else { throw APIError(503, "shutting down") }
                                        return try await Web.answer(r, cfg)
                                    })
        let s = APIServer(port: UInt16(port), context: context)
        do { try await s.start(); server = s; serverOn = true }
        catch { self.error = L("API を始められません。ポート \(port) がほかで使われているかもしれません。", "Could not start the API. Port \(port) may be in use.") }
    }

    nonisolated static func protectionJSON(_ s: (decision: Decision, reading: Reading)) -> JSON {
        let d = s.decision
        let reasons: [JSON] = d.reasons.map { r in
            switch r {
            case .chipHot: .string("chip_hot")
            case .systemHot: .string("system_hot")
            case .swap: .string("swap")
            case .memory: .string("memory")
            case .battery: .string("battery")
            case .coolingDown: .string("cooling_down")
            case .sensorLost: .string("sensor_lost")
            }
        }
        return .object(["state": .string(d.isHalted ? "paused" : d.duty < 0.999 ? "slowed" : "full"), "speed": .double((d.duty * 100).rounded() / 100),
                        "reasons": .array(reasons), "chip_c": s.reading.chipC.map { .double($0.rounded()) } ?? .null,
                        "swap_gb": s.reading.swapGB.map { .double(($0 * 10).rounded() / 10) } ?? .null])
    }

    // MARK: 鍵

    func addKey(name: String, priority: Priority, canManage: Bool) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        let (key, secret) = APIKey.make(name: n, priority: priority, canManage: canManage)
        keys.append(key)
        newKey = (n, secret)
    }
    func removeKey(_ k: APIKey) { keys.removeAll { $0.id == k.id } }
    func updateKey(_ k: APIKey) { if let i = keys.firstIndex(where: { $0.id == k.id }) { keys[i] = k } }

    private static func loadKeys() -> [APIKey] {
        guard let d = try? Data(contentsOf: Paths.keys) else { return [] }
        return (try? JSONDecoder().decode([APIKey].self, from: d)) ?? []
    }
    private func saveKeys() {
        guard let d = try? JSONEncoder().encode(keys) else { return }
        try? Paths.writePrivate(d, to: Paths.keys)
    }

    // MARK: ダウンロード

    static func validRepo(_ id: String) -> Bool {
        id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.\-]*\/[A-Za-z0-9][A-Za-z0-9_.\-]*/) != nil && !id.contains("..")
    }

    func startDownload(_ raw: String) {
        do { try pull(raw) } catch let e as APIError { error = e.message } catch {}
    }

    /// 試験的なモデル（利用条件への同意が要るもの）を使える組み立てか。配布用の組み立てでは使えない
    static let allowsExperimental = Bundle.main.object(forInfoDictionaryKey: "LisorizonExperimental") as? Bool == true
    func mayUse(_ m: MediaModel) -> Bool { m.terms == nil || Self.allowsExperimental && config.models.accepted.contains(m.id) }
    /// 試験的なモデルの利用条件に同意する・取り消す
    func accept(_ m: MediaModel, _ on: Bool) {
        config.models.accepted.removeAll { $0 == m.id }
        if on { config.models.accepted.append(m.id) }
        refresh()
    }

    /// Hugging Face から取る（画面と API の両方から）
    func pull(_ raw: String) throws {
        let id = raw.trimmingCharacters(in: .whitespaces)
        let media = MediaCatalog.model(id)
        guard media != nil || Self.validRepo(id) else { throw APIError(400, L("「作者/モデル名」の形で入れてください。", "Use the form author/model-name.")) }
        if let media, !mayUse(media) { throw APIError(403, L("\(id) は、先にアプリの「つくる」→「動画」で利用条件への同意が要ります。配布版では使えません。", "\(id) needs its terms accepted in the app first (Create → Video). It is not available in the released app.")) }
        guard downloadJob == nil else { throw APIError(409, L("ほかのモデルを取っています。", "Another download is in progress.")) }
        download = 0; downloadName = id
        shared.set(download: .object(["model": .string(id), "progress": .double(0)]))
        let base = folder, shared = self.shared
        downloadJob = Task {
            do {
                let report: @Sendable (Double) -> Void = { f in
                    shared.set(download: .object(["model": .string(id), "progress": .double((f * 1000).rounded() / 1000)]))
                    Task { @MainActor in if self.download != nil { self.download = f } }
                }
                if let media { try await MediaDownloader.fetch(media, into: base, progress: report) }
                else { _ = try await HubApi(downloadBase: base, cache: nil).snapshot(from: id, matching: ["*.safetensors", "*.json", "*.jinja", "*.txt", "*.model"]) { @Sendable (p: Progress) in
                    report(p.fractionCompleted)
                } }
                shared.set(download: .object(["model": .string(id), "progress": .double(1), "done": .bool(true)]))
            } catch is CancellationError {
                shared.set(download: .object(["model": .string(id), "error": .string("cancelled")]))
            } catch {
                shared.set(download: .object(["model": .string(id), "error": .string(error.localizedDescription)]))
                if !Task.isCancelled { self.error = L("ダウンロードできませんでした：", "Download failed: ") + ((error as? APIError)?.message ?? error.localizedDescription) }
            }
            download = nil; downloadName = nil; downloadJob = nil
            refresh()
        }
    }
    func cancelDownload() { downloadJob?.cancel() }

    /// 起動の指定：-loadModel <モデル名>（読み込む）・-serve YES（API を始める）・-hidden YES（窓を出さない）
    private func applyLaunchArguments() async {
        await firstScan()
        let d = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if (d["serve"] as? String) == "YES" || config.api.enabled { await toggleServer(true, remember: false) }
        await installCLIIfWanted()
        if let name = d["loadModel"] as? String, let m = models.first(where: { $0.name == name }) { await load(m) }
    }

    /// 端末の lisorizon コマンドを入れておく（初めからオン）。パスワードが要らなければそのまま入れ、要るときは窓を出して始めたときに 1 度だけたずねる
    private func installCLIIfWanted() async {
        guard config.cli.install, Installed.inApplications, CLIInstaller.canAutoInstall else { return }
        if CLIInstaller.needsPassword {
            let d = UserDefaults.standard
            guard !hidden, !d.bool(forKey: "cliAsked") else { return }
            try? await Task.sleep(for: .seconds(4))   // 起動画面が終わってから
            guard !closing, CLIInstaller.installedPath == nil else { return }
            d.set(true, forKey: "cliAsked")
            let a = NSAlert()
            a.messageText = L("端末で lisorizon コマンドを使えるようにしますか？", "Set up the lisorizon command for Terminal?")
            a.informativeText = L("/usr/local/bin にリンクを置きます。このあと Mac のパスワードを聞かれます。あとから設定の「CLI」でも入れられます。",
                                  "This places a link in /usr/local/bin. Your Mac will ask for your password next. You can also do this later in Settings › CLI.")
            a.addButton(withTitle: L("入れる", "Set Up")); a.addButton(withTitle: L("あとで", "Not Now"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        _ = CLIInstaller.install()
    }

    /// GPU の計算が終わってから閉じる
    func shutdown() async {
        defer { modelLog.flush() }
        closing = true
        stop()
        server?.stop(); downloadJob?.cancel()
        await studio.stop()
        await library.stop()
        await training.stop()
        await styles.stop()
        await mcp.stopAll()
        while loadingName != nil { try? await Task.sleep(for: .milliseconds(100)) }
        await unloadAll()
        governor.stop()
    }
}

/// エージェントの知らせを画面に渡す
final class AppHost: AgentHost, @unchecked Sendable {
    weak var state: AppState?
    let id: UUID
    @MainActor init(_ state: AppState, _ id: UUID) { self.state = state; self.id = id }
    func approve(_ r: ApprovalRequest) async -> ApprovalDecision {
        await withCheckedContinuation { c in
            Task { @MainActor in
                guard let s = self.state else { c.resume(returning: .deny); return }
                s.ask(r, c)
            }
        }
    }
    func handle(_ e: AgentEvent) async {
        let id = self.id
        await MainActor.run { self.state?.apply(e, id) }
    }
}

/// 1 度だけ動かす
@MainActor private final class Once {
    private var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }
    func run() { action?(); action = nil }
}

/// フォルダの中のモデルを探す
enum ModelScanner {
    static func scan(_ folder: URL) -> [ModelInfo] {
        let fm = FileManager.default
        func children(_ u: URL) -> [URL] { (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [] }
        func model(_ u: URL) -> ModelInfo? {
            guard fm.fileExists(atPath: u.appending(path: "config.json").path) else { return nil }
            let weights = ((try? fm.contentsOfDirectory(at: u.resolvingSymlinksInPath(), includingPropertiesForKeys: [.fileSizeKey])) ?? []).filter { $0.pathExtension == "safetensors" }
            guard !weights.isEmpty else { return nil }
            // 分かれたモデルは、全部そろっているものだけ出す（ダウンロードの途中を出さない）
            if let d = try? Data(contentsOf: u.appending(path: "model.safetensors.index.json")),
               let map = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["weight_map"] as? [String: String],
               !Set(map.values).isSubset(of: Set(weights.map(\.lastPathComponent))) { return nil }
            let bytes = weights.reduce(0) { $0 + ((try? $1.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return ModelInfo(name: u.lastPathComponent, url: u, gb: Double(bytes) / 1_073_741_824, kind: ModelKind.detect(u))
        }
        var found: [ModelInfo] = [], level = [folder]
        // 画像・動画・絵柄の学習の部品は、下で別に見る（文を読む部品が、会話のモデルに見えるため）
        let parts = folder.appending(path: "media").standardizedFileURL.path
        for _ in 0..<4 {
            var next: [URL] = []
            for u in level where u.standardizedFileURL.path != parts { if let m = model(u) { found.append(m) } else { next += children(u) } }
            level = Array(next.prefix(500))
        }
        // 画像と動画のモデルは、部品が全部そろっているものだけ
        found += MediaCatalog.models.filter { $0.kind != .style && $0.isInstalled(in: folder) }.map { ModelInfo(name: $0.id, url: $0.directory(in: folder), gb: PoolPlanner.size(measuredGB: $0.memoryGB), kind: $0.kind == .video ? .video : .image) }
        // 学習した追加分：元のモデルがあり、学習したときから変わっていないものだけ
        for (a, dir) in AdapterInfo.all(in: TrainingDesk.folder) {
            guard let b = found.first(where: { $0.name == a.base && $0.kind == .chat }), AdapterInfo.fingerprint(b.url) == a.fingerprint else { continue }
            found.append(ModelInfo(name: a.model, url: b.url, gb: b.gb, adapter: dir))
        }
        // 同じ名前は最初の 1 つだけ（名前で選ぶため）
        var seen = Set<String>()
        return found.sorted { $0.url.path < $1.url.path }.filter { seen.insert($0.name).inserted }.sorted { $0.name < $1.name }
    }
}

/// CLI がアプリの API を使うための鍵。この Mac の利用者だけが読めるファイルに置く
enum CLIToken {
    static func key() -> APIKey {
        var secret = (try? String(contentsOf: Paths.cliToken, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if secret.count < 20 {
            secret = APIKey.make(name: "CLI").secret
            try? Paths.writePrivate(Data(secret.utf8), to: Paths.cliToken)
        }
        return APIKey(id: UUID(uuidString: "00000000-0000-0000-0000-00000000C11A")!, name: "CLI", hash: APIKey.digest(secret), hint: String(secret.suffix(4)), priority: .normal, canManage: true)
    }
}

/// このアプリの置き場所
enum Installed {
    /// 「アプリケーション」に入れてあり、ふだんの設定で動いているか（ダウンロードしたまま・試験用の写しでは、Mac 全体の設定を自動で変えない）
    static var inApplications: Bool {
        // ホームがリンクの Mac でも合うように、リンクをたどってから比べる
        let p = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications").resolvingSymlinksInPath().path
        return !Paths.isCustomHome && (p.hasPrefix("/Applications/") || p.hasPrefix(home + "/"))
    }
}

/// ログインしたときに、窓を出さずに API を始める（~/Library/LaunchAgents に置く）
enum LoginItem {
    static let label = "com.lisorizon.mlx"
    static var file: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/\(label).plist") }
    static var isOn: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// 次のログインから効く（いま動いているアプリは止めない）
    static func set(_ on: Bool) {
        guard !Paths.isCustomHome else { return }   // 試験用に動かしているときは、Mac の設定に触らない
        guard on else { try? FileManager.default.removeItem(at: file); return }
        guard let exe = Bundle.main.executablePath else { return }
        let plist: [String: Any] = ["Label": label, "ProgramArguments": [exe, "-serve", "YES", "-hidden", "YES"],
                                    "RunAtLoad": true, "ProcessType": "Interactive"]
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) { try? d.write(to: file, options: .atomic) }
    }
}
