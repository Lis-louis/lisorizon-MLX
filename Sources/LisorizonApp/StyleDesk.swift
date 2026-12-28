import AgentCore
import Foundation
import LisorizonEngine
import ProtectionCore
import ServerCore

/// 画像の絵柄の学習。材料の画像・合言葉・進み具合・できたもの
@MainActor @Observable final class StyleDesk {
    struct Picture: Identifiable, Equatable { let id = UUID(); var url: URL, caption: String }
    private struct Unfinished: Codable { var job: StyleJob, info: StyleInfo }
    nonisolated static let types = ["png", "jpg", "jpeg", "heic", "webp", "tiff"]
    nonisolated static var parts: MediaModel { MediaCatalog.models(.style)[0] }

    var pictures: [Picture] = []
    var name = ""
    var trigger = ""
    var strength = TrainingPlan.Strength.normal

    private(set) var stage = TrainingDesk.Stage.idle
    private(set) var points: [TrainingDesk.Point] = []
    private(set) var styles: [(info: StyleInfo, directory: URL)] = []
    private(set) var unfinished: String?
    var problem: String?
    var finished: StyleInfo?

    @ObservationIgnored private let pool: ModelPool
    @ObservationIgnored private let governor: Governor
    @ObservationIgnored private var job: Task<Void, Never>?

    init(pool: ModelPool, governor: Governor) { self.pool = pool; self.governor = governor; reload() }

    var working: Bool { stage != .idle }
    var steps: Int { StylePlan.steps(pictures.count, strength) }
    var minutes: Int { max(1, Int((Double(steps) * StylePlan.secondsPerStep / 60).rounded())) }

    func reload() { styles = StyleInfo.all(in: ImageMaker.styles); unfinished = Self.pending()?.1.info.name }
    private static func pending() -> (URL, Unfinished)? {
        let all = (try? FileManager.default.contentsOfDirectory(at: ImageMaker.styles, includingPropertiesForKeys: nil)) ?? []
        for d in all { if let data = try? Data(contentsOf: d.appending(path: "job.json")), let u = try? JSONDecoder().decode(Unfinished.self, from: data) { return (d, u) } }
        return nil
    }

    /// 画像かフォルダを足す。同じ名前の .txt があれば、説明として読む
    func add(_ urls: [URL]) {
        problem = nil
        let files = urls.flatMap { u -> [URL] in
            u.hasDirectoryPath ? ((try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path } : [u]
        }.filter { Self.types.contains($0.pathExtension.lowercased()) }
        if files.isEmpty { problem = L("読める画像がありません（PNG・JPEG・HEIC・WebP・TIFF）。", "No readable images were found (PNG, JPEG, HEIC, WebP, TIFF)."); return }
        for f in files where !pictures.contains(where: { $0.url == f }) {
            let text = (try? String(contentsOf: f.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)) ?? ""
            pictures.append(Picture(url: f, caption: String(StylePlan.plain(text).prefix(500))))
        }
    }

    func whyNot(budgetGB: Double) -> String? {
        let r = StylePlan.images
        if StylePlan.memoryGB > budgetGB { return L("この Mac のメモリでは足りません（約 \(Int(StylePlan.memoryGB.rounded(.up))) GB 要ります）。", "This Mac does not have enough memory (about \(Int(StylePlan.memoryGB.rounded(.up))) GB is needed).") }
        if !r.contains(pictures.count) { return L("画像を \(r.lowerBound)〜\(r.upperBound) 枚入れてください（いま \(pictures.count) 枚）。10〜20 枚がおすすめです。", "Add \(r.lowerBound) to \(r.upperBound) images (now \(pictures.count)). 10 to 20 work well.") }
        if !AdapterInfo.validName(name) { return L("名前を付けてください（文字・数字・空白・-・_）。", "Enter a name (letters, numbers, spaces, - and _).") }
        if styles.contains(where: { $0.info.name == name }) { return L("同じ名前のものがあります。", "That name is already used.") }
        if !StylePlan.validTrigger(trigger) { return L("合言葉は、英字で始まる 3〜24 文字の英数字にしてください。", "The trigger word must be 3 to 24 letters or digits, starting with a letter.") }
        return nil
    }

    func start(models: URL, budgetGB: Double) {
        guard !working, whyNot(budgetGB: budgetGB) == nil, Self.parts.isInstalled(in: models) else { return }
        let dir = ImageMaker.styles.appending(path: UUID().uuidString, directoryHint: .isDirectory), fm = FileManager.default
        do {
            // 途中で元の画像が消えても続けられるように、写しを使う。終わったら消す
            let copies = dir.appending(path: "images", directoryHint: .isDirectory)
            try fm.createDirectory(at: copies, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let images = try pictures.enumerated().map { (i, p) -> StyleImage in
                let to = copies.appending(path: "\(i).\(p.url.pathExtension.lowercased())")
                try fm.copyItem(at: p.url, to: to)
                return StyleImage(path: to.path, caption: p.caption)
            }
            let u = Unfinished(job: StyleJob(parts: Self.parts.directory(in: models).path, images: images, output: dir.path, trigger: trigger, steps: steps),
                               info: StyleInfo(name: name, trigger: trigger, model: MediaCatalog.models(.image)[0].id, images: images.count, steps: 0))
            try Paths.writePrivate(try JSONEncoder().encode(u), to: dir.appending(path: "job.json"))
            run(dir, u)
        } catch { problem = error.localizedDescription; try? fm.removeItem(at: dir) }
    }
    func resume() { if !working, let (d, u) = Self.pending() { run(d, u) } }
    func discard() {
        guard !working, let (d, _) = Self.pending() else { return }
        try? FileManager.default.removeItem(at: d); reload()
    }

    private func run(_ dir: URL, _ u: Unfinished) {
        problem = nil; finished = nil; points = []; stage = .waiting
        job = Task {
            var info = u.info
            do {
                let lease = try await pool.leaseStyleTraining(URL(fileURLWithPath: u.job.parts), needGB: StylePlan.memoryGB)
                do {
                    let (events, send) = AsyncStream<MediaEvent>.makeStream()
                    let show = Task { @MainActor in for await e in events { self.show(e) } }
                    defer { send.finish() }
                    try await lease.runner.run(u.job, limitGB: StylePlan.memoryGB * 1.3, pacer: GovernorPacer(governor)) { send.yield($0) }
                    send.finish(); await show.value
                } catch { await pool.release(lease); throw error }
                await pool.release(lease)
                info.steps = u.job.steps
                info.created = Date()
                try JSONEncoder().encode(info).write(to: dir.appending(path: StyleInfo.file))
                for f in ["job.json", "images"] { try? FileManager.default.removeItem(at: dir.appending(path: f)) }
                finished = info; name = ""; trigger = ""; pictures = []
            } catch is CancellationError {}
            catch { problem = (error as? APIError)?.message ?? error.localizedDescription }
            stage = .idle; job = nil; reload()
        }
    }

    private func show(_ e: MediaEvent) {
        switch e {
        case .progress("loading", _, _): stage = .loading
        case .progress(_, let done, let total): stage = done < total ? .training(done, total) : .finishing
        case .metric(let s, let l, let c): points.append(.init(step: s, loss: l, check: c))
        default: break
        }
    }
    func cancel() { job?.cancel() }
    func stop() async { job?.cancel(); await job?.value }

    func delete(_ directory: URL) {
        do { try FileManager.default.trashItem(at: directory, resultingItemURL: nil) } catch { problem = error.localizedDescription }
        reload()
    }
}
