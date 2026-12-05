import Foundation
import Hub
import LisorizonEngine
import MacSensors
import Observation
import ProtectionCore
import ServerCore

struct Message: Identifiable { let id = UUID(); var role: String, text: String, thinking = "" }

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
    private var _keys: [APIKey] = [], _required = false, _autoLoad = true, _vision: [String: Bool] = [:]
    var access: (keys: [APIKey], required: Bool, autoLoad: Bool) { lock.withLock { (_keys, _required, _autoLoad) } }
    func set(keys: [APIKey], required: Bool, autoLoad: Bool) { lock.withLock { _keys = keys; _required = required; _autoLoad = autoLoad } }
    func vision(_ name: String) -> Bool? { lock.withLock { _vision[name] } }
    func set(vision: [String: Bool]) { lock.withLock { _vision = vision } }
}

@MainActor @Observable final class AppState {
    enum Preset: String, CaseIterable, Identifiable { case gentle, balanced, loosest; var id: String { rawValue }
        var settings: ProtectionSettings { switch self { case .gentle: .gentle; case .balanced: .balanced; case .loosest: .loosest } }
        var title: String { switch self { case .gentle: L("やさしい", "Gentle"); case .balanced: L("標準", "Balanced"); case .loosest: L("速さ優先", "Faster") } }
    }
    static let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
    static let defaultPort = 8081
    /// モデルに使ってよいメモリの割合（%）の範囲
    static let memoryRange = 50...85

    var models: [ModelInfo] = []
    var loaded: [LoadedModel] = []
    /// 画面の会話で使うモデル
    var chatModel: String?
    var loadingName: String?
    var messages: [Message] = []
    var generating = false
    var speed: Double?
    var error: String?
    var decision = Decision(duty: 0)
    var reading = Reading()
    var download: Double?
    var serverOn = false
    /// 作ったばかりの鍵（一度だけ見せる）
    var newKey: (name: String, secret: String)?
    var waiting = 0

    // 設定（この Mac に保存する）
    var preset: Preset { didSet { governor.settings = preset.settings; defaults.set(preset.rawValue, forKey: "preset") } }
    var folder: URL { didSet { defaults.set(folder.path, forKey: "folder"); refresh() } }
    var port: Int { didSet { defaults.set(port, forKey: "port") } }
    /// API を使う（次に開いたときも始める）
    var apiWanted: Bool { didSet { defaults.set(apiWanted, forKey: "apiOn") } }
    /// 頼みに書かれた名前でモデルを読み込む
    var autoLoad: Bool { didSet { defaults.set(autoLoad, forKey: "autoLoad"); share() } }
    var requireKey: Bool { didSet { defaults.set(requireKey, forKey: "requireKey"); share() } }
    var keys: [APIKey] = [] { didSet { saveKeys(); share() } }
    var memoryPercent: Int { didSet { defaults.set(memoryPercent, forKey: "memoryPercent"); applyPolicy() } }
    var keepRunning: Bool { didSet { defaults.set(keepRunning, forKey: "keepRunning") } }
    var openAtLogin: Bool { didSet { LoginItem.set(openAtLogin) } }
    var visionModes: [String: VisionMode] { didSet { defaults.set(visionModes.mapValues(\.rawValue), forKey: "visionModes"); share() } }
    /// 窓を出さずに始めた（ログイン時など）
    let hidden: Bool

    let pool: ModelPool
    private let shared = Shared()
    private let defaults = UserDefaults.standard
    private let governor: Governor
    private var server: APIServer?
    private var job: Task<Void, Never>?
    private var downloadJob: Task<Void, Never>?
    private var swapHaltSince: Date?
    private var closing = false
    private var switching = false

    init() {
        let d = UserDefaults.standard
        let args = d.volatileDomain(forName: UserDefaults.argumentDomain)
        let p = Preset(rawValue: d.string(forKey: "preset") ?? "") ?? .balanced
        let sensors = MacSensorReader()
        preset = p
        governor = Governor(settings: p.settings, read: { sensors.read() })
        folder = d.string(forKey: "folder").map { URL(fileURLWithPath: $0) }
            ?? URL.applicationSupportDirectory.appending(path: "lisorizon-MLX/models")
        // 起動の指定（-port 18081 など）も読めるよう、文字の数も受ける
        port = d.object(forKey: "port") != nil && (1024...65535).contains(d.integer(forKey: "port")) ? d.integer(forKey: "port") : Self.defaultPort
        apiWanted = d.bool(forKey: "apiOn")
        autoLoad = d.object(forKey: "autoLoad") as? Bool ?? true
        requireKey = d.bool(forKey: "requireKey")
        memoryPercent = d.object(forKey: "memoryPercent") != nil ? min(max(d.integer(forKey: "memoryPercent"), Self.memoryRange.lowerBound), Self.memoryRange.upperBound) : 70
        keepRunning = d.bool(forKey: "keepRunning")
        openAtLogin = LoginItem.isOn
        visionModes = ((d.dictionary(forKey: "visionModes") as? [String: String]) ?? [:]).compactMapValues(VisionMode.init(rawValue:))
        hidden = (args["hidden"] as? String) == "YES"
        pool = ModelPool(policy: .init(budgetGB: 1))
        keys = Self.loadKeys()
        share()
        applyPolicy()
        governor.start()
        refresh()
        if openAtLogin { LoginItem.set(true) }   // アプリを動かしたときに場所を直す
        Task { await self.applyLaunchArguments() }
        Task { while !Task.isCancelled { await self.tick(); try? await Task.sleep(for: .seconds(1)) } }
    }

    private func share() {
        shared.set(keys: keys, required: requireKey, autoLoad: autoLoad)
        shared.set(vision: visionModes.compactMapValues(\.flag))
    }

    var memoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    var budgetGB: Double { memoryGB * Double(memoryPercent) / 100 }
    /// 大きすぎるモデルは読み込まない（スワップを防ぐ）
    func fits(_ m: ModelInfo) -> Bool { PoolPlanner.cost(m.gb) <= budgetGB }

    private func applyPolicy() {
        let shared = self.shared, governor = self.governor
        let policy = ModelPool.Policy(budgetGB: budgetGB, vision: { shared.vision($0) }, blocker: {
            let why = governor.decision.reasons
            if why.contains(.swap) || why.contains(.memory) { return L("メモリが足りないため、読み込めません。", "Memory is low, so the model was not loaded.") }
            return nil
        })
        let pool = self.pool
        Task { await pool.setPolicy(policy) }
    }

    private func tick() async {
        (decision, reading) = governor.status
        loaded = await pool.loaded
        waiting = await pool.gate.waitingCount
        let ready = loaded.filter { !$0.loading }.map(\.name)
        if let c = chatModel, !ready.contains(c), loadingName != c { chatModel = nil }
        if chatModel == nil { chatModel = ready.first }
        // スワップ・メモリの停止は、休むだけでは減らない。30 秒続いたらモデルを降ろす
        if decision.reasons.contains(.swap) || decision.reasons.contains(.memory), !loaded.isEmpty {
            let since = swapHaltSince ?? Date(); swapHaltSince = since
            if Date().timeIntervalSince(since) > 30 {
                swapHaltSince = nil
                await unloadAll()
                error = L("Mac を守るため、モデルをメモリから降ろしました。ほかの重いアプリを閉じるか、Mac を再起動してください。",
                          "Models were unloaded to protect your Mac. Close other heavy apps or restart your Mac.")
            }
        } else { swapHaltSince = nil }
    }

    func refresh() {
        let fm = FileManager.default
        func children(_ u: URL) -> [URL] { (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [] }
        func model(_ u: URL) -> ModelInfo? {
            guard fm.fileExists(atPath: u.appending(path: "config.json").path) else { return nil }
            let weights = ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.fileSizeKey])) ?? []).filter { $0.pathExtension == "safetensors" }
            guard !weights.isEmpty else { return nil }
            // 分かれたモデルは、全部そろっているものだけ出す（ダウンロードの途中を出さない）
            if let d = try? Data(contentsOf: u.appending(path: "model.safetensors.index.json")),
               let map = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["weight_map"] as? [String: String],
               !Set(map.values).isSubset(of: Set(weights.map(\.lastPathComponent))) { return nil }
            let bytes = weights.reduce(0) { $0 + ((try? $1.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return ModelInfo(name: u.lastPathComponent, url: u, gb: Double(bytes) / 1_073_741_824)
        }
        var found: [ModelInfo] = [], level = [folder]
        for _ in 0..<4 {
            var next: [URL] = []
            for u in level { if let m = model(u) { found.append(m) } else { next += children(u) } }
            level = Array(next.prefix(500))
        }
        // 同じ名前は最初の 1 つだけ（名前で選ぶため）
        var seen = Set<String>()
        models = found.sorted { $0.url.path < $1.url.path }.filter { seen.insert($0.name).inserted }.sorted { $0.name < $1.name }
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
        do { try await pool.load(m.name); if !closing { chatModel = m.name } }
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

    func send(_ text: String) {
        guard let name = chatModel, !generating, !text.isEmpty else { return }
        messages.append(Message(role: "user", text: text))
        var turns: [[String: String]] = []
        for m in messages {
            if m.role == "user", turns.last?["role"] == "user" { turns.removeLast() }
            if !m.text.isEmpty { turns.append(["role": m.role, "content": m.text]) }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["messages": turns]), let request = try? ChatRequest(json: data) else { return }
        messages.append(Message(role: "assistant", text: ""))
        let index = messages.count - 1
        generating = true; speed = nil
        let pacer = GovernorPacer(governor), pool = self.pool
        job = Task {
            do {
                let lease = try await pool.lease(name, autoLoad: false)
                do {
                    for try await event in lease.engine.generate(request, pacer: pacer) {
                        switch event {
                        case .text(let t): messages[index].text += t
                        case .reasoning(let t): messages[index].thinking += t
                        case .toolCalls: break
                        case .finished(_, _, let s): speed = s
                        }
                    }
                } catch { await pool.release(lease); throw error }
                await pool.release(lease)
            } catch is CancellationError {} catch let e as APIError { self.error = e.message } catch { self.error = error.localizedDescription }
            generating = false
        }
    }
    func stop() { job?.cancel() }
    func clear() { guard !generating else { return }; messages = [] }

    /// - remember: 次に開いたときも同じにする（画面で切り替えたとき）
    func toggleServer(_ on: Bool, remember: Bool = true) async {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        if remember { apiWanted = on }
        server?.stop(); server = nil; serverOn = false
        guard on else { return }
        let governor = self.governor, shared = self.shared
        let context = ServerContext(pool: pool, pacer: { GovernorPacer(governor) }, access: { shared.access },
                                    protection: { Self.protectionJSON(governor.status) }, version: Self.version)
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

    private static var keysFile: URL { URL.applicationSupportDirectory.appending(path: "lisorizon-MLX/keys.json") }
    private static func loadKeys() -> [APIKey] {
        guard let d = try? Data(contentsOf: keysFile) else { return [] }
        return (try? JSONDecoder().decode([APIKey].self, from: d)) ?? []
    }
    private func saveKeys() {
        let f = Self.keysFile
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let d = try? JSONEncoder().encode(keys) else { return }
        try? d.write(to: f, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
    }

    // MARK: ダウンロード

    func startDownload(_ raw: String) {
        let id = raw.trimmingCharacters(in: .whitespaces)
        guard id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.\-]*\/[A-Za-z0-9][A-Za-z0-9_.\-]*/) != nil, !id.contains("..") else {
            error = L("「作者/モデル名」の形で入れてください。", "Use the form author/model-name."); return
        }
        guard downloadJob == nil else { return }
        download = 0
        let base = folder
        downloadJob = Task {
            do {
                _ = try await HubApi(downloadBase: base, cache: nil).snapshot(from: id, matching: ["*.safetensors", "*.json", "*.jinja", "*.txt", "*.model"]) { @Sendable (p: Progress) in
                    let f = p.fractionCompleted
                    Task { @MainActor in if self.download != nil { self.download = f } }
                }
            } catch is CancellationError {} catch { if !Task.isCancelled { self.error = L("ダウンロードできませんでした：", "Download failed: ") + error.localizedDescription } }
            download = nil; downloadJob = nil
            refresh()
        }
    }
    func cancelDownload() { downloadJob?.cancel() }

    /// 起動の指定：-loadModel <モデル名>（読み込む）・-serve YES（API を始める）・-hidden YES（窓を出さない）
    private func applyLaunchArguments() async {
        let d = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if (d["serve"] as? String) == "YES" || apiWanted { await toggleServer(true, remember: false) }
        if let name = d["loadModel"] as? String, let m = models.first(where: { $0.name == name }) { await load(m) }
    }

    /// GPU の計算が終わってから閉じる
    func shutdown() async {
        closing = true
        server?.stop(); downloadJob?.cancel()
        while loadingName != nil { try? await Task.sleep(for: .milliseconds(100)) }
        await unloadAll()
        governor.stop()
    }
}

/// ログインしたときに、窓を出さずに API を始める（~/Library/LaunchAgents に置く）
enum LoginItem {
    static let label = "com.lisorizon.mlx"
    static var file: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/\(label).plist") }
    static var isOn: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// 次のログインから効く（いま動いているアプリは止めない）
    static func set(_ on: Bool) {
        guard on else { try? FileManager.default.removeItem(at: file); return }
        guard let exe = Bundle.main.executablePath else { return }
        let plist: [String: Any] = ["Label": label, "ProgramArguments": [exe, "-serve", "YES", "-hidden", "YES"],
                                    "RunAtLoad": true, "ProcessType": "Interactive"]
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) { try? d.write(to: file, options: .atomic) }
    }
}
