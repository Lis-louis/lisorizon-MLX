import Foundation

/// 画像を作る頼み（POST /v1/images/generations。OpenAI と同じ形に、seed と image を足したもの）
public struct ImageRequest: Sendable, Equatable {
    public var model: String?
    public var prompt: String
    public var width: Int, height: Int
    public var count: Int
    /// 同じ種なら同じ絵になる。nil なら毎回変える
    public var seed: Int?
    /// 元にする画像（data: URL から取り出した中身）
    public var source: Data?

    public static let defaultSide = 1024
    public static let sides = 256...1536
    /// 縦横の画素の合計の上限（計算とメモリが急に増えるのを防ぐ）
    public static let maxPixels = 1024 * 1024
    /// 縦横はこの倍数にする（モデルの作りによる）
    public static let sideStep = 16
    public static let maxCount = 4
    public static let maxPrompt = 8_000

    public init(prompt: String, model: String? = nil, width: Int = defaultSide, height: Int = defaultSide, count: Int = 1, seed: Int? = nil, source: Data? = nil) {
        self.prompt = prompt; self.model = model; self.width = width; self.height = height; self.count = count; self.seed = seed; self.source = source
    }

    /// 縦横が使える大きさか
    public static func validSize(_ w: Int, _ h: Int) -> Bool {
        sides.contains(w) && sides.contains(h) && w % sideStep == 0 && h % sideStep == 0 && w * h <= maxPixels
    }

    public init(json data: Data) throws {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw APIError(400, "body must be a JSON object") }
        let body = object.compactMapValues { v -> JSON? in v is NSNull ? nil : JSON(v) }
        func whole(_ key: String, _ range: ClosedRange<Int>) throws -> Int? {
            guard let v = body[key] else { return nil }
            guard case .int(let n) = v, range.contains(n) else { throw APIError(400, "\(key) must be an integer from \(range.lowerBound) to \(range.upperBound)") }
            return n
        }
        guard let p = body["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { throw APIError(400, "prompt is required") }
        guard p.count <= Self.maxPrompt else { throw APIError(400, "prompt can have at most \(Self.maxPrompt) characters") }
        prompt = p
        if let m = body["model"] {
            guard let s = m.string, !s.isEmpty else { throw APIError(400, "model must be a model id") }
            model = s
        }
        (width, height) = (Self.defaultSide, Self.defaultSide)
        if let size = body["size"], size.string != "auto" {
            let parts = (size.string ?? "").split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
            guard parts.count == 2, let w = parts[0], let h = parts[1], Self.validSize(w, h) else {
                throw APIError(400, "size must be WIDTHxHEIGHT, each side \(Self.sides.lowerBound) to \(Self.sides.upperBound) in steps of \(Self.sideStep), at most \(Self.maxPixels) pixels in total")
            }
            (width, height) = (w, h)
        }
        count = try whole("n", 1...Self.maxCount) ?? 1
        seed = try whole("seed", 0...Int(Int32.max))
        if let f = body["response_format"], f.string != "b64_json" { throw APIError(400, "response_format supports only b64_json") }
        if let f = body["output_format"], f.string != "png" { throw APIError(400, "output_format supports only png") }
        if let s = body["stream"], s != .bool(false) { throw APIError(400, "stream is not supported for images") }
        source = try body["image"].map { try ChatRequest.image($0.string) }
    }
}

/// 生成の補助プログラムが、標準出力に 1 行ずつ書く知らせ
public enum MediaEvent: Sendable, Equatable {
    case progress(stage: String, done: Int, total: Int)
    /// 1 ステップ終わって待っている。「go」を送るまで進まない（この間に Mac を休ませる）
    case wait
    case saved(path: String, seed: Int)
    case done
    case failed(String)

    public init?(line: String) {
        guard let j = JSON(text: line), let event = j["event"]?.string else { return nil }
        func int(_ key: String) -> Int { if case .int(let n)? = j[key] { n } else { 0 } }
        switch event {
        case "progress": self = .progress(stage: j["stage"]?.string ?? "", done: int("done"), total: int("total"))
        case "wait": self = .wait
        case "saved":
            guard let path = j["path"]?.string else { return nil }
            self = .saved(path: path, seed: int("seed"))
        case "done": self = .done
        case "error": self = .failed(j["message"]?.string ?? "unknown error")
        default: return nil
        }
    }
}

extension OpenAIJSON {
    public static func images(_ pngs: [Data], created: Int) -> Data {
        data(["created": created, "data": pngs.map { ["b64_json": $0.base64EncodedString()] }])
    }
}

/// 補助プログラムに渡す 1 回の仕事
public struct MediaJob: Sendable, Equatable {
    public var request: ImageRequest
    /// モデルの部品（stable-diffusion.cpp の設定の名前 → ファイル）
    public var model: [String: String]
    public var steps: Int
    public var cfg: Double
    public var seed: Int
    /// 保存先のフォルダと、拡張子を除いた名前
    public var folder: URL
    public var name: String
    /// 元の画像のファイル
    public var source: URL?

    public init(request: ImageRequest, model: [String: String], steps: Int, cfg: Double, seed: Int, folder: URL, name: String, source: URL? = nil) {
        self.request = request; self.model = model; self.steps = steps; self.cfg = cfg; self.seed = seed
        self.folder = folder; self.name = name; self.source = source
    }

    public var line: String {
        var o: [String: JSON] = [
            "model": .object(model.mapValues { .string($0) }), "prompt": .string(request.prompt),
            "width": .int(request.width), "height": .int(request.height), "count": .int(request.count),
            "steps": .int(steps), "cfg": .double(cfg), "seed": .int(seed), "folder": .string(folder.path), "name": .string(name),
        ]
        if let source { o["source"] = .string(source.path) }
        return JSON.object(o).text
    }
}

/// 補助プログラムを 1 回動かす。取り消すとすぐに終了させるので、メモリが確実に戻る
public final class MediaRunner: @unchecked Sendable {
    public struct Made: Sendable, Equatable {
        public var url: URL, seed: Int
        public init(url: URL, seed: Int) { self.url = url; self.seed = seed }
    }

    /// これだけの間、知らせが 1 つも来なければ、固まったとみなして終わらせる（秒）
    public static let stallSeconds: Double = 900

    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var cancelled = false, stalled = false
    private var heard = ProcessInfo.processInfo.systemUptime

    private init(_ helper: URL) {
        process.executableURL = helper
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        // 相手が先に終わったときに、書き込みでアプリごと落ちないようにする
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    /// - rest: 1 ステップ働いた秒数を受け取り、Mac を休ませてから戻る（保護で止まっている間は戻らない）
    public static func run(helper: URL, job: MediaJob, stall: Double = stallSeconds,
                           rest: @escaping @Sendable (Double, () -> Bool) -> Void,
                           progress: @escaping @Sendable (MediaEvent) -> Void = { _ in }) async throws -> [Made] {
        let r = MediaRunner(helper)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                Thread.detachNewThread { c.resume(with: Result { try r.work(job, stall: stall, rest: rest, progress: progress) }) }
            }
        } onCancel: { r.stop() }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }
    private func stop() {
        lock.withLock {
            cancelled = true
            if process.isRunning { process.terminate() }
        }
    }

    private func work(_ job: MediaJob, stall: Double, rest: (Double, () -> Bool) -> Void, progress: (MediaEvent) -> Void) throws -> [Made] {
        // エラーの出力は読み捨てる（詰まらないように）。最後の部分だけ、失敗の説明に使う
        let tail = Tail()
        errors.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { tail.add(d) }
        }
        try lock.withLock {
            if cancelled { throw CancellationError() }
            do { try process.run() } catch { throw APIError(500, "could not start the image helper: \(error.localizedDescription)") }
        }
        let watch = DispatchSource.makeTimerSource(queue: .global())
        watch.schedule(deadline: .now() + min(5, stall), repeating: min(5, stall))
        watch.setEventHandler { [self] in
            lock.withLock {
                guard ProcessInfo.processInfo.systemUptime - heard > stall, process.isRunning else { return }
                stalled = true; process.terminate()
            }
        }
        watch.resume()
        defer { watch.cancel() }

        var made: [Made] = [], finished = false, failure: String?
        try? input.fileHandleForWriting.write(contentsOf: Data((job.line + "\n").utf8))
        var buffer = Data(), working = ProcessInfo.processInfo.systemUptime
        while true {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...end)
                lock.withLock { heard = ProcessInfo.processInfo.systemUptime }
                guard let event = MediaEvent(line: line) else { continue }
                progress(event)
                switch event {
                case .wait:
                    // 休んでいる間は、固まったとみなさない
                    lock.withLock { heard = .infinity }
                    rest(ProcessInfo.processInfo.systemUptime - working) { self.isCancelled }
                    lock.withLock { heard = ProcessInfo.processInfo.systemUptime }
                    working = ProcessInfo.processInfo.systemUptime
                    if !isCancelled { try? input.fileHandleForWriting.write(contentsOf: Data("go\n".utf8)) }
                case .saved(let path, let seed): made.append(Made(url: URL(fileURLWithPath: path), seed: seed))
                case .done:
                    finished = true
                    // 後始末で止まっても待ち続けないように、少し待って終わらせる（画像はもう保存されている）
                    DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [process] in if process.isRunning { process.terminate() } }
                case .failed(let why): failure = why
                case .progress: break
                }
            }
        }
        process.waitUntilExit()
        let (cancelled, stalled) = lock.withLock { (self.cancelled, self.stalled) }
        if finished, !cancelled { return made }
        // 途中で終わったときは、できていた分も残さない（頼んだ側に渡らないファイルになるため）
        for m in made { try? FileManager.default.removeItem(at: m.url) }
        if cancelled { throw CancellationError() }
        if stalled { throw APIError(500, "the image helper stopped responding") }
        throw APIError(500, "could not make the image: \(failure ?? tail.lastLine ?? "the helper stopped (code \(process.terminationStatus))")")
    }

    private final class Tail: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ d: Data) { lock.withLock { data = (data + d).suffix(4_096) } }
        var lastLine: String? {
            lock.withLock { String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init) }
        }
    }
}
