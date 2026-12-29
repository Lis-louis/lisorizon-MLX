import AgentCore
import Foundation
import ProtectionCore
import ServerCore

/// 画像か動画を作るモデル。計算は補助プログラム（lisorizon-media）がするので、作っている間だけメモリを使う。
/// 会話のモデルと同じ順番待ち（gate）を通る（GPU を取り合わない）
public final class ImageMaker: Sendable {
    public let name: String
    private let model: MediaModel
    private let directory: URL
    private let helper: URL
    private let turn: PriorityGate
    private let jobs = Jobs()

    /// アプリに入っている補助プログラム（無ければ nil）
    public static var bundledHelper: URL? {
        // 試験では、組み立てたばかりのものを指定できる
        if let p = ProcessInfo.processInfo.environment["LISORIZON_MEDIA_HELPER"], !p.isEmpty { return URL(fileURLWithPath: p) }
        let u = Bundle.main.bundleURL.appending(path: "Contents/Helpers/lisorizon-media")
        return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }

    /// 学習した絵柄の置き場所
    public static var styles: URL { Paths.home.appending(path: "styles", directoryHint: .isDirectory) }

    init(name: String, directory: URL, gate: PriorityGate) throws {
        guard let model = MediaCatalog.model(name) else { throw APIError(404, "image model '\(name)' was not found") }
        guard let helper = Self.bundledHelper else { throw APIError(500, "the image helper is missing from this app") }
        self.name = name; self.model = model; self.directory = directory; self.helper = helper; turn = gate
    }

    public var busy: Bool { jobs.count > 0 }

    /// 画像を作って folder に保存する。取り消すと補助プログラムを終わらせ、途中の画像は残さない
    public func make(_ r: ImageRequest, into folder: URL, name: String, pacer: any Pacer, priority: Priority = .normal, owner: String = "",
                     progress: @escaping @Sendable (MediaEvent) -> Void = { _ in }) async throws -> [MediaRunner.Made] {
        let job = Task { [self] in
            try await turn.enter(priority, owner: owner)
            do {
                let made = try await run(r, folder, name, pacer, progress)
                await turn.leave()
                return made
            } catch { await turn.leave(); throw error }
        }
        let id = jobs.add { job.cancel() }
        defer { jobs.remove(id) }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    /// 元の画像を、作る間だけ自分しか読めないファイルに置く
    private static func keep(_ data: Data?) throws -> URL? {
        guard let data else { return nil }
        let u = FileManager.default.temporaryDirectory.appending(path: "lisorizon-source-\(UUID().uuidString)")
        try Paths.writePrivate(data, to: u)
        return u
    }

    private func run(_ r: ImageRequest, _ folder: URL, _ name: String, _ pacer: any Pacer, _ progress: @escaping @Sendable (MediaEvent) -> Void) async throws -> [MediaRunner.Made] {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = try Self.keep(r.source)
        defer { if let source { try? fm.removeItem(at: source) } }
        var r = r, style: URL?
        if let want = r.style {
            guard let found = StyleInfo.all(in: Self.styles).first(where: { $0.info.name == want && $0.info.model == model.id }) else { throw APIError(404, "style '\(want)' was not found") }
            style = found.directory.appending(path: StyleInfo.weights); r.prompt = found.info.prompt(r.prompt)
        }
        var job = MediaJob(request: r, model: model.paths(at: directory), steps: model.steps, cfg: model.cfg,
                           seed: r.seed ?? Int.random(in: 0...Int(Int32.max)), folder: folder, name: name, source: source)
        job.style = style
        return try await MediaRunner.run(helper: helper, job: job, limitGB: model.limitGB, rest: { work, cancelled in pacer.rest(afterWork: work, cancelled: cancelled) }, progress: progress)
    }

    /// このモデルで作れる大きさと長さに合わせる
    public func fit(_ r: VideoRequest) throws -> VideoRequest { try r.fitted(to: model) }

    /// 動画を作り、MP4 にして folder に保存する。取り消すと補助プログラムを終わらせ、途中のものは残さない
    public func makeVideo(_ r: VideoRequest, into folder: URL, name: String, pacer: any Pacer, priority: Priority = .normal, owner: String = "",
                          progress: @escaping @Sendable (MediaEvent) -> Void = { _ in }) async throws -> MediaRunner.Made {
        let r = try fit(r)
        let job = Task { [self] in
            try await turn.enter(priority, owner: owner)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let source = try Self.keep(r.source)
                defer { if let source { try? FileManager.default.removeItem(at: source) } }
                let sound = folder.appending(path: name + ".f32")
                defer { try? FileManager.default.removeItem(at: sound); try? FileManager.default.removeItem(at: folder.appending(path: name + ".rgb")) }
                var video = MediaJob.Video(frames: model.frames(r.seconds), fps: VideoRequest.fps, method: model.method, sigmas: model.sigmas)
                video.engine = model.engine
                let work = MediaJob(request: ImageRequest(prompt: r.prompt, width: r.width, height: r.height), model: model.paths(at: directory), steps: model.steps, cfg: model.cfg,
                                    seed: r.seed ?? Int.random(in: 0...Int(Int32.max)), folder: folder, name: name, source: source,
                                    video: video)
                let made = try await MediaRunner.run(helper: helper, job: work, limitGB: model.limitGB, rest: { w, cancelled in pacer.rest(afterWork: w, cancelled: cancelled) }, progress: progress)
                guard let raw = made.first else { throw APIError(500, "no video was made") }
                defer { try? FileManager.default.removeItem(at: raw.url) }
                let out = folder.appending(path: name + ".mp4")
                do { try await MovieWriter.write(raw.url, width: r.width, height: r.height, fps: VideoRequest.fps, sound: model.hasSound ? sound : nil, to: out) }
                catch { try? FileManager.default.removeItem(at: out); throw error }
                await turn.leave()
                return MediaRunner.Made(url: out, seed: raw.seed)
            } catch { await turn.leave(); throw error }
        }
        let id = jobs.add { job.cancel() }
        defer { jobs.remove(id) }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    /// 作っている途中なら取り消して、終わるのを待つ
    func close() async {
        jobs.cancelAll()
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private final class Jobs: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [UUID: @Sendable () -> Void] = [:]
        var count: Int { lock.withLock { all.count } }
        func add(_ cancel: @escaping @Sendable () -> Void) -> UUID { let id = UUID(); lock.withLock { all[id] = cancel }; return id }
        func remove(_ id: UUID) { _ = lock.withLock { all.removeValue(forKey: id) } }
        func cancelAll() { for c in lock.withLock({ Array(all.values) }) { c() } }
    }
}

/// 使っている間は降ろされない、画像のモデルの借り物
public struct ImageLease: Sendable {
    public let maker: ImageMaker
    let ticket: UUID
}
