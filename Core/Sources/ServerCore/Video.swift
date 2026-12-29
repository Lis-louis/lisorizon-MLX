import Foundation

/// 動画を作る頼み（POST /v1/videos。OpenAI の形に seed を足したもの）
public struct VideoRequest: Sendable, Equatable {
    public var model: String?
    public var prompt: String
    public var width: Int, height: Int
    public var seconds: Int
    public var seed: Int?
    /// 初めのコマにする画像。縦横の割合がちがえば、真ん中を使う
    public var source: Data?

    /// 使える大きさ（このモデルは縦横とも 32 の倍数）
    public static let sizes = ["832x480", "480x832", "1280x704", "704x1280"]
    /// ほかのモデルだけで使える大きさ
    static let moreSizes = ["960x544", "544x960"]
    public static let defaultSize = "832x480"
    public static let secondsRange = 1...5
    public static let defaultSeconds = 2
    public static let fps = 24

    public init(prompt: String, model: String? = nil, size: String = defaultSize, seconds: Int = defaultSeconds, seed: Int? = nil, source: Data? = nil) {
        self.source = source
        let p = size.split(separator: "x").compactMap { Int($0) }
        self.prompt = prompt; self.model = model; width = p[0]; height = p[1]; self.seconds = seconds; self.seed = seed
    }

    /// このモデルで作れる形に合わせる。explicit：頼みに書かれた大きさ・長さが合わないときに断る（API）
    public func fitted(to m: MediaModel, explicit: Bool = false) throws -> VideoRequest {
        if source != nil, m.engine == .h3 { throw APIError(400, "the model '\(m.id)' cannot start from an image") }
        var r = self
        if !m.sizes.contains(size) {
            if explicit, given.contains("size") { throw APIError(400, "size must be one of \(m.sizes.joined(separator: ", ")) for the model '\(m.id)'") }
            let p = (m.sizes.first { s in let p = s.split(separator: "x").compactMap { Int($0) }; return (p[1] > p[0]) == (height > width) } ?? m.sizes[0]).split(separator: "x").compactMap { Int($0) }
            r.width = p[0]; r.height = p[1]
        }
        if !m.secondsRange.contains(seconds) {
            if explicit, given.contains("seconds") { throw APIError(400, "seconds must be from \(m.secondsRange.lowerBound) to \(m.secondsRange.upperBound) for the model '\(m.id)'") }
            r.seconds = min(max(seconds, m.secondsRange.lowerBound), m.secondsRange.upperBound)
        }
        return r
    }
    /// 頼みに書かれていた項目（書かれていなければ、モデルに合わせて変えてよい）
    var given: Set<String> = []

    /// コマ数（このモデルは 4 の倍数 + 1）
    public var frames: Int { seconds * Self.fps + 1 }
    public var size: String { "\(width)x\(height)" }

    public init(json data: Data) throws {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw APIError(400, "body must be a JSON object") }
        let body = object.compactMapValues { v -> JSON? in v is NSNull ? nil : JSON(v) }
        guard let p = body["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { throw APIError(400, "prompt is required") }
        guard p.count <= ImageRequest.maxPrompt else { throw APIError(400, "prompt can have at most \(ImageRequest.maxPrompt) characters") }
        var size = Self.defaultSize, seconds = Self.defaultSeconds
        if let s = body["size"] {
            guard let v = s.string, Self.sizes.contains(v) || Self.moreSizes.contains(v) else { throw APIError(400, "size must be one of \(Self.sizes.joined(separator: ", "))") }
            size = v
        }
        if let s = body["seconds"] {   // OpenAI は文字列（"4"）で送る
            let n: Int? = if case .int(let i) = s { i } else { s.string.flatMap { Int($0) } }
            guard let n, Self.secondsRange.contains(n) else { throw APIError(400, "seconds must be from \(Self.secondsRange.lowerBound) to \(Self.secondsRange.upperBound)") }
            seconds = n
        }
        var seed: Int?
        if let s = body["seed"] {
            guard case .int(let n) = s, (0...Int(Int32.max)).contains(n) else { throw APIError(400, "seed must be an integer from 0 to \(Int32.max)") }
            seed = n
        }
        if let m = body["model"], m.string?.isEmpty != false { throw APIError(400, "model must be a model id") }
        // 画像から始める：data: URL をそのままか、{"image_url": "data:…"} で受け取る
        let source = try body["input_reference"].map { try ChatRequest.image($0.string ?? $0["image_url"]?.string) }
        self.init(prompt: p, model: body["model"]?.string, size: size, seconds: seconds, seed: seed, source: source)
        given = Set(["size", "seconds"].filter { body[$0] != nil })
    }
}

/// 動画にかかる時間の目安。M6・24 GB で測った 1 ステップの時間（33 コマの 832x480 で 14 秒・1280x704 で 27 秒、81 コマの 832x480 で 29 秒・1280x704 で 86 秒）に合わせた
public enum VideoEstimate {
    public static func seconds(width: Int, height: Int, frames: Int, steps: Int) -> Double {
        let parts = Double((width / 32) * (height / 32) * ((frames - 1) / 4 + 1))
        return 24 + Double(steps) * (8 + 1.15e-3 * parts + 1.65e-7 * parts * parts)
    }
}

/// 時間のかかる動画の頼み 1 つ
public struct VideoJob: Sendable, Equatable {
    public enum Status: String, Sendable { case queued, in_progress, completed, failed }
    public let id: String
    public let owner: String
    public let request: VideoRequest
    public let created: Date
    public var model: String
    public var status = Status.queued
    public var progress = 0
    public var finished: Date?
    public var error: String?
    public var file: URL?

    public func json(keep: TimeInterval) -> Data {
        var o: [String: Any] = ["id": id, "object": "video", "model": model, "status": status.rawValue, "progress": progress,
                                "created_at": Int(created.timeIntervalSince1970), "seconds": String(request.seconds), "size": request.size]
        if let finished {
            o["completed_at"] = Int(finished.timeIntervalSince1970)
            o["expires_at"] = Int(finished.addingTimeInterval(keep).timeIntervalSince1970)
        }
        if let error { o["error"] = ["code": "video_generation_failed", "message": error] }
        return OpenAIJSON.data(o)
    }
}

/// 動画の頼みの一覧。頼んだアプリ（owner）にだけ見せ、できた動画は 1 時間で消す
public actor VideoJobs {
    public typealias Work = @Sendable (VideoRequest, URL, @escaping @Sendable (Int) -> Void) async throws -> URL
    public static let keepSeconds: TimeInterval = 3600
    /// 1 つのアプリが同時に待たせておける数
    public static let maxPerOwner = 4

    private var jobs: [String: VideoJob] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private let root: URL, keep: TimeInterval

    public init(root: URL = FileManager.default.temporaryDirectory.appending(path: "lisorizon-videos-\(UUID().uuidString)", directoryHint: .isDirectory), keep: TimeInterval = keepSeconds) {
        self.root = root; self.keep = keep
    }

    /// 受け付けてすぐ返す。作るのは裏で進める
    public func start(_ r: VideoRequest, model: String, owner: String, work: @escaping Work) throws -> VideoJob {
        sweep()
        guard jobs.values.filter({ $0.owner == owner && $0.finished == nil }).count < Self.maxPerOwner else {
            throw APIError(429, "this app already has \(Self.maxPerOwner) videos waiting; try again later", retryAfter: 60)
        }
        let id = "video_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let job = VideoJob(id: id, owner: owner, request: r, created: Date(), model: model)
        jobs[id] = job
        let folder = root.appending(path: id, directoryHint: .isDirectory)
        tasks[id] = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = try await work(r, folder) { [weak self] p in Task { [weak self] in await self?.advance(id, p) } }
                await self?.finish(id, .success(file))
            } catch { await self?.finish(id, .failure(error)) }
        }
        return job
    }

    /// ほかのアプリの頼みは、無いものとして扱う
    public func get(_ id: String, owner: String) throws -> VideoJob {
        sweep()
        guard let j = jobs[id], j.owner == owner else { throw APIError(404, "video '\(id)' was not found") }
        return j
    }
    public func list(owner: String) -> [VideoJob] { sweep(); return jobs.values.filter { $0.owner == owner }.sorted { $0.created > $1.created } }

    /// 作っている途中なら止め、できたものは消す
    public func remove(_ id: String, owner: String) throws {
        _ = try get(id, owner: owner)
        drop(id)
    }
    public func removeAll() async {
        let running = Array(tasks.values)
        for id in Array(jobs.keys) { drop(id) }
        for t in running { await t.value }
        try? FileManager.default.removeItem(at: root)
    }

    private func advance(_ id: String, _ p: Int) {
        guard var j = jobs[id], j.finished == nil else { return }
        j.status = .in_progress
        j.progress = max(j.progress, min(99, p))
        jobs[id] = j
    }
    private func finish(_ id: String, _ r: Result<URL, any Error>) {
        tasks[id] = nil
        // 途中で消された頼みは、できたファイルも残さない
        guard jobs[id] != nil else { try? FileManager.default.removeItem(at: root.appending(path: id)); return }
        jobs[id]?.finished = Date()
        switch r {
        case .success(let u): jobs[id]?.status = .completed; jobs[id]?.progress = 100; jobs[id]?.file = u
        case .failure(let e): jobs[id]?.status = .failed; jobs[id]?.error = (e as? APIError)?.message ?? (e is CancellationError ? "cancelled" : "generation failed")
        }
    }
    private func drop(_ id: String) {
        tasks[id]?.cancel()
        jobs[id] = nil
        if tasks[id] == nil { try? FileManager.default.removeItem(at: root.appending(path: id)) }
    }
    private func sweep() {
        for (id, j) in jobs { if let f = j.finished, -f.timeIntervalSinceNow > keep { drop(id) } }
    }
}
