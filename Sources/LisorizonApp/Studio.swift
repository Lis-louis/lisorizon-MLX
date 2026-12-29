import AgentCore
import AppKit
import Foundation
import LisorizonEngine
import ProtectionCore
import ServerCore

/// 作った画像か動画 1 つと、作ったときの頼み。画像の隣に同じ名前の .json で残す
struct MadeImage: Codable, Identifiable, Sendable, Equatable {
    var file: String
    var prompt: String
    var model: String
    var width: Int, height: Int, seed: Int
    var date: Date
    /// 動画の長さ（秒）。画像なら nil
    var seconds: Int?
    /// 使った絵柄
    var style: String?
    var id: String { file }
    var url: URL { Studio.folder.appending(path: file) }
}

/// 画像をつくる画面の中身。会話の道具も、同じところを通して作る
@MainActor @Observable final class Studio {
    enum Size: String, CaseIterable, Identifiable {
        case square = "1024x1024", landscape = "1152x896", portrait = "896x1152", small = "512x512"
        var id: String { rawValue }
        var width: Int { Int(rawValue.split(separator: "x")[0])! }
        var height: Int { Int(rawValue.split(separator: "x")[1])! }
    }
    enum Stage: Equatable { case idle, waiting, preparing, drawing(Int, Int), finishing }

    enum Mode: Hashable { case image, video }
    enum Shape: String, CaseIterable, Identifiable {
        case landscape = "832x480", portrait = "480x832", landscapeLarge = "1280x704", portraitLarge = "704x1280"
        case h3Landscape = "960x544", h3Portrait = "544x960"
        var id: String { rawValue }
        var portrait: Bool { [.portrait, .portraitLarge, .h3Portrait].contains(self) }
    }

    nonisolated static var folder: URL { Paths.home.appending(path: "media", directoryHint: .isDirectory) }

    var mode = Mode.image
    var shape = Shape.landscape
    /// 動画のモデル
    var movie = MediaCatalog.models(.video)[0] {
        didSet {
            guard movie != oldValue else { return }
            if !movie.sizes.contains(shape.rawValue) { shape = movie.sizes.compactMap(Shape.init).first { $0.portrait == shape.portrait } ?? .landscape }
            seconds = min(max(seconds, movie.secondsRange.lowerBound), movie.secondsRange.upperBound)
            if movie.engine == .h3 { source = nil }
        }
    }
    var seconds = VideoRequest.defaultSeconds
    var prompt = ""
    var size = Size.square
    var count = 1
    /// 空なら毎回ちがう絵にする
    var seed = ""
    var source: URL?
    /// 学習した絵柄（画像だけ）
    var style: String?
    var styleStrength = 1.0
    private(set) var stage = Stage.idle
    private(set) var items: [MadeImage] = []
    var problem: String?

    @ObservationIgnored private let pool: ModelPool
    @ObservationIgnored private let governor: Governor
    @ObservationIgnored private var job: Task<Void, Never>?

    init(pool: ModelPool, governor: Governor) { self.pool = pool; self.governor = governor; reload() }

    var working: Bool { stage != .idle }
    var seedIsValid: Bool { seed.isEmpty || Int(seed).map { (0...Int(Int32.max)).contains($0) } == true }
    var canStart: Bool { !working && seedIsValid && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && prompt.count <= ImageRequest.maxPrompt }

    /// 動画にかかる時間の目安（秒）。M6 で測った 1 ステップの時間から出す
    var videoEstimate: Double {
        if movie.engine == .h3 { return 290 }   // M6・24 GB で、960x544・22 コマを測った値
        let r = VideoRequest(prompt: "", size: shape.rawValue, seconds: seconds)
        return VideoEstimate.seconds(width: r.width, height: r.height, frames: r.frames, steps: movie.steps)
    }

    func start() {
        guard canStart else { return }
        problem = nil
        var data: Data?
        if let source {
            guard let d = try? Data(contentsOf: source), d.count <= ChatRequest.maxImageBytes else {
                problem = L("元の画像を読めません（20 MB まで）。", "The source image could not be read (20 MB or less).")
                return
            }
            data = d
        }
        if mode == .video {
            let r = VideoRequest(prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), model: movie.id, size: shape.rawValue, seconds: seconds, seed: Int(seed), source: data)
            run { _ = try await self.makeVideo(r) }
            return
        }
        var r = ImageRequest(prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), width: size.width, height: size.height, count: count, seed: Int(seed), source: data)
        r.style = style; r.styleStrength = styleStrength
        run { _ = try await self.make(r) }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        job = Task {
            do { try await work() }
            catch is CancellationError {}
            catch let e as APIError { problem = e.message }
            catch { problem = error.localizedDescription }
        }
    }

    func cancel() { job?.cancel() }
    func stop() async { job?.cancel(); await job?.value }

    /// 作って保存する。保護・メモリの上限・順番待ちは会話と同じところ（ModelPool）で効く
    func make(_ r: ImageRequest) async throws -> [MadeImage] {
        try await using(.image, r.model) { maker, name, pacer, tell in
            let made = try await maker.make(r, into: Self.folder, name: name, pacer: pacer, priority: .high, progress: tell)
            return made.map { MadeImage(file: $0.url.lastPathComponent, prompt: r.prompt, model: maker.name, width: r.width, height: r.height, seed: $0.seed, date: Date(), style: r.style) }
        }
    }

    func makeVideo(_ r: VideoRequest) async throws -> [MadeImage] {
        try await using(.video, r.model) { maker, name, pacer, tell in
            let r = try maker.fit(r)
            let v = try await maker.makeVideo(r, into: Self.folder, name: name, pacer: pacer, priority: .high, progress: tell)
            return [MadeImage(file: v.url.lastPathComponent, prompt: r.prompt, model: maker.name, width: r.width, height: r.height, seed: v.seed, date: Date(), seconds: r.seconds)]
        }
    }

    private func using(_ kind: ModelKind, _ model: String?,
                       _ work: @Sendable (ImageMaker, String, GovernorPacer, @escaping @Sendable (MediaEvent) -> Void) async throws -> [MadeImage]) async throws -> [MadeImage] {
        guard !working else { throw APIError(409, L("ほかの画像か動画を作っています。", "Another image or video is being made.")) }
        stage = .waiting
        defer { stage = .idle }
        let lease = try await pool.leaseImageMaker(model, kind: kind, autoLoad: true)
        do {
            let governor = self.governor
            let name = Date().formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
            let new = try await work(lease.maker, name, GovernorPacer(governor)) { [weak self] e in
                guard case .progress(let s, let done, let total) = e else { return }
                Task { @MainActor in self?.show(s, done, total) }
            }
            await pool.release(lease)
            for i in new { try? JSONEncoder().encode(i).write(to: Self.note(i), options: .atomic) }
            items = new + items
            return new
        } catch { await pool.release(lease); throw error }
    }

    private func show(_ s: String, _ done: Int, _ total: Int) {
        guard working else { return }   // 遅れて届いた知らせで、終わった表示を戻さない
        if s == "sampling", total > 0 { stage = done < total ? .drawing(done, total) : .finishing }
        else if case .waiting = stage { stage = .preparing }
    }

    // MARK: 一覧

    private static func note(_ i: MadeImage) -> URL { i.url.deletingPathExtension().appendingPathExtension("json") }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        items = files.filter { $0.pathExtension == "json" }
            .compactMap { u in (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(MadeImage.self, from: $0) } }
            .filter { $0.file == ($0.file as NSString).lastPathComponent && FileManager.default.fileExists(atPath: $0.url.path) }
            .sorted { $0.date > $1.date }
    }

    /// ゴミ箱に入れる（戻せるように）
    func delete(_ i: MadeImage) {
        do {
            try FileManager.default.trashItem(at: i.url, resultingItemURL: nil)
            try? FileManager.default.removeItem(at: Self.note(i))
            items.removeAll { $0.id == i.id }
        } catch { problem = error.localizedDescription }
    }

    func reuse(_ i: MadeImage) {
        prompt = i.prompt; seed = String(i.seed); count = 1
        // 消した絵柄は選ばない
        style = i.style.flatMap { s in StyleInfo.all(in: ImageMaker.styles).contains { $0.info.name == s } ? s : nil }
        mode = i.seconds == nil ? .image : .video
        if let s = Size(rawValue: "\(i.width)x\(i.height)") { size = s }
        if let n = i.seconds { if let m = MediaCatalog.model(i.model), m.kind == .video { movie = m }; seconds = n; if let s = Shape(rawValue: "\(i.width)x\(i.height)") { shape = s } }
    }
}

/// 会話の中で画像を作る道具
struct GenerateImageTool: AgentTool {
    let studio: Studio
    // 自分のフォルダに新しい画像を足すだけで、利用者のファイルは変えないので、許可はたずねない
    let spec: ToolSpec
    init(studio: Studio, styles: [String]) {
        self.studio = studio
        var fields = ["prompt": ("string", "A detailed description of the picture, in English: subject, style, light, composition."),
                      "shape": ("string", "square (default), landscape or portrait.")]
        // 学習した絵柄があるときだけ
        if !styles.isEmpty { fields["style"] = ("string", "A style the user trained. Use it only when the user asks for it by name. One of: " + styles.prefix(20).joined(separator: ", ")) }
        spec = ToolSpec(name: "generate_image",
                        description: "Make a new picture from a text description and show it to the user in this chat. Use it only when the user asks for a picture. It takes a while.",
                        parameters: AppTools.schema(fields, required: ["prompt"]), risk: .read)
    }
    func summary(_ a: JSON) -> String { L("画像をつくる", "Make an image") + "：\(a["prompt"]?.string ?? "")" }
    func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let p = a["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty, p.count <= ImageRequest.maxPrompt else { throw ToolError("prompt is required.") }
        let size: Studio.Size = switch a["shape"]?.string { case "landscape": .landscape; case "portrait": .portrait; default: .square }
        do {
            var r = ImageRequest(prompt: p, width: size.width, height: size.height)
            if let s = a["style"]?.string, !s.isEmpty { r.style = s }
            let made = try await studio.make(r)
            return ToolOutput("The picture was made and is already shown to the user. You cannot see it, so do not describe details you are not sure of.", images: made.map(\.url.path))
        } catch let e as APIError { throw ToolError(e.message) }
    }
}

/// 会話の中で短い動画を作る道具
struct GenerateVideoTool: AgentTool {
    let studio: Studio
    let spec = ToolSpec(name: "generate_video",
                        description: "Make a short silent video clip from a text description and show it to the user in this chat. Use it only when the user asks for a video. It takes several minutes.",
                        parameters: AppTools.schema(["prompt": ("string", "A detailed description of the clip, in English: subject, movement, place, light, style."),
                                                     "shape": ("string", "landscape (default) or portrait.")], required: ["prompt"]),
                        risk: .read)
    func summary(_ a: JSON) -> String { L("動画をつくる", "Make a video") + "：\(a["prompt"]?.string ?? "")" }
    func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let p = a["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty, p.count <= ImageRequest.maxPrompt else { throw ToolError("prompt is required.") }
        do {
            let made = try await studio.makeVideo(VideoRequest(prompt: p, size: a["shape"]?.string == "portrait" ? "480x832" : VideoRequest.defaultSize))
            return ToolOutput("The video was made and is already shown to the user. You cannot see it, so do not describe details you are not sure of.", images: made.map(\.url.path))
        } catch let e as APIError { throw ToolError(e.message) }
    }
}
