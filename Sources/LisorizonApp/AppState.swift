import Foundation
import Hub
import LisorizonEngine
import MacSensors
import Observation
import ProtectionCore
import ServerCore

struct LocalModel: Identifiable, Hashable { var name: String, url: URL, gb: Double; var id: String { url.path } }
struct Message: Identifiable { let id = UUID(); var role: String, text: String, thinking = "" }

@MainActor @Observable final class AppState {
    enum Preset: String, CaseIterable, Identifiable { case gentle, balanced, loosest; var id: String { rawValue }
        var settings: ProtectionSettings { switch self { case .gentle: .gentle; case .balanced: .balanced; case .loosest: .loosest } }
        var title: String { switch self { case .gentle: L("やさしい", "Gentle"); case .balanced: L("標準", "Balanced"); case .loosest: L("速さ優先", "Faster") } }
    }
    var models: [LocalModel] = []
    var loaded: LocalModel?
    var loading = false
    var messages: [Message] = []
    var generating = false
    var speed: Double?
    var error: String?
    var decision = Decision(duty: 0)
    var reading = Reading()
    var download: Double?
    var serverOn = false
    let port: UInt16 = 8081
    var preset: Preset { didSet { governor.settings = preset.settings; UserDefaults.standard.set(preset.rawValue, forKey: "preset") } }
    var folder: URL { didSet { UserDefaults.standard.set(folder.path, forKey: "folder"); refresh() } }

    private var engine: Engine? { didSet { shared.value = engine } }
    /// API が画面の処理を待たずに読むための写し
    private let shared = EngineBox()
    private let governor: Governor
    private var server: APIServer?
    private var job: Task<Void, Never>?
    private var downloadJob: Task<Void, Never>?
    private var swapHaltSince: Date?
    private var closing = false
    private var switching = false

    init() {
        let p = Preset(rawValue: UserDefaults.standard.string(forKey: "preset") ?? "") ?? .balanced
        let sensors = MacSensorReader()
        preset = p
        governor = Governor(settings: p.settings, read: { sensors.read() })
        folder = UserDefaults.standard.string(forKey: "folder").map { URL(fileURLWithPath: $0) }
            ?? URL.applicationSupportDirectory.appending(path: "lisorizon-MLX/models")
        governor.start()
        refresh()
        Task { await self.applyLaunchArguments() }
        Task { while !Task.isCancelled { self.tick(); try? await Task.sleep(for: .seconds(1)) } }
    }

    private func tick() {
        (decision, reading) = governor.status
        // スワップ・メモリの停止は、休むだけでは減らない。30 秒続いたらモデルを降ろす
        if decision.reasons.contains(.swap) || decision.reasons.contains(.memory), engine != nil {
            let since = swapHaltSince ?? Date(); swapHaltSince = since
            if Date().timeIntervalSince(since) > 30 {
                swapHaltSince = nil
                Task {
                    await unload()
                    error = L("Mac を守るため、モデルをメモリから降ろしました。ほかの重いアプリを閉じるか、Mac を再起動してください。",
                              "The model was unloaded to protect your Mac. Close other heavy apps or restart your Mac.")
                }
            }
        } else { swapHaltSince = nil }
    }

    func refresh() {
        let fm = FileManager.default
        func children(_ u: URL) -> [URL] { (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [] }
        func model(_ u: URL) -> LocalModel? {
            guard fm.fileExists(atPath: u.appending(path: "config.json").path) else { return nil }
            let weights = ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.fileSizeKey])) ?? []).filter { $0.pathExtension == "safetensors" }
            guard !weights.isEmpty else { return nil }
            // 分かれたモデルは、全部そろっているものだけ出す（ダウンロードの途中を出さない）
            if let d = try? Data(contentsOf: u.appending(path: "model.safetensors.index.json")),
               let map = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["weight_map"] as? [String: String],
               !Set(map.values).isSubset(of: Set(weights.map(\.lastPathComponent))) { return nil }
            let bytes = weights.reduce(0) { $0 + ((try? $1.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return LocalModel(name: u.lastPathComponent, url: u, gb: Double(bytes) / 1_073_741_824)
        }
        var found: [LocalModel] = [], level = [folder]
        for _ in 0..<4 {
            var next: [URL] = []
            for u in level { if let m = model(u) { found.append(m) } else { next += children(u) } }
            level = Array(next.prefix(500))
        }
        models = found.sorted { $0.name < $1.name }
    }

    var memoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    /// 大きすぎるモデルは読み込まない（スワップを防ぐ）
    func fits(_ m: LocalModel) -> Bool { m.gb * 1.15 <= memoryGB * 0.7 }

    func load(_ m: LocalModel) async {
        guard !loading else { return }
        guard fits(m) else { error = L("このモデルは、この Mac のメモリには大きすぎます。", "This model is too large for this Mac's memory."); return }
        guard !governor.decision.isHalted else { error = L("保護のため停止中です。落ち着いてから試してください。", "Paused for protection. Try again once it settles."); return }
        loading = true
        defer { loading = false }
        await unload()
        do {
            let e = try await Engine(name: m.name, directory: m.url)
            // 読み込んでいる間に危なくなったら使わない（熱だけなら、冷えるのを待てばよい）
            let why = governor.decision.reasons
            if closing || why.contains(.swap) || why.contains(.memory) {
                await e.close()
                if !closing { error = L("メモリが足りないため、読み込みをやめました。", "Loading stopped because memory is low.") }
                return
            }
            engine = e; loaded = m
        }
        catch { self.error = L("モデルを読み込めませんでした：", "Could not load the model: ") + error.localizedDescription }
    }
    func unload() async {
        stop()
        var old = engine
        engine = nil; loaded = nil
        await old?.close()
        old = nil
        Engine.releaseMemory()
    }

    func send(_ text: String) {
        guard let engine, !generating, !text.isEmpty else { return }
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
        let pacer = GovernorPacer(governor)
        job = Task {
            do {
                for try await event in engine.generate(request, pacer: pacer) {
                    switch event {
                    case .text(let t): messages[index].text += t
                    case .reasoning(let t): messages[index].thinking += t
                    case .finished(_, _, let s): speed = s
                    }
                }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
            generating = false
        }
    }
    func stop() { job?.cancel() }
    func clear() { guard !generating else { return }; messages = [] }

    func toggleServer(_ on: Bool) async {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        server?.stop(); server = nil; serverOn = false
        guard on else { return }
        let governor = self.governor
        let shared = self.shared
        let s = APIServer(port: port) {
            guard let e = shared.value else { return nil }
            return (e, GovernorPacer(governor))
        }
        do { try await s.start(); server = s; serverOn = true }
        catch { self.error = L("API を始められません。ポート \(port) がほかで使われているかもしれません。", "Could not start the API. Port \(port) may be in use.") }
    }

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

    /// 起動の指定：-loadModel <モデル名>（読み込む）・-serve YES（API を始める）
    private func applyLaunchArguments() async {
        let d = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if (d["serve"] as? String) == "YES" { await toggleServer(true) }
        if let name = d["loadModel"] as? String, let m = models.first(where: { $0.name == name }) { await load(m) }
    }

    /// GPU の計算が終わってから閉じる
    func shutdown() async {
        closing = true
        server?.stop(); downloadJob?.cancel()
        await unload()
        while loading { try? await Task.sleep(for: .milliseconds(100)) }
        governor.stop()
    }
}

private final class EngineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: Engine?
    var value: Engine? { get { lock.withLock { engine } } set { lock.withLock { engine = newValue } } }
}
