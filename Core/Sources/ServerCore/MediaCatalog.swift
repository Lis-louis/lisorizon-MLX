import CryptoKit
import Foundation

/// 画像のモデルを作る部品 1 つ。版（revision）と中身（sha256）を固定する
public struct MediaFile: Sendable, Equatable {
    /// 補助プログラムに渡す設定の名前
    public var key: String
    public var url: URL
    public var name: String
    public var bytes: Int64
    public var sha256: String
    public init(key: String, url: URL, name: String, bytes: Int64, sha256: String) {
        self.key = key; self.url = url; self.name = name; self.bytes = bytes; self.sha256 = sha256
    }
    init(key: String, repo: String, revision: String, name: String, bytes: Int64, sha256: String) {
        self.init(key: key, url: URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(name)")!, name: name, bytes: bytes, sha256: sha256)
    }
}

/// 画像を作るモデル（部品の組み合わせ）
public struct MediaModel: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable {
        case image, video
        /// 画像の絵柄の学習にだけ使う部品（モデルの一覧には出さない）
        case style
    }
    public var id: String
    public var kind: Kind
    public var license: String
    public var files: [MediaFile]
    public var steps: Int
    public var cfg: Double
    /// 計算のしかたと、決まった刻み（少ない回数で作るように学んだモデルだけ）
    public var method: String, sigmas: [Double]
    /// 作っている間に使う最大のメモリ（GB）。ファイルの合計ではなく、測った値（M6 で 1024²・元の画像ありのとき 5.1）
    public var memoryGB: Double
    public init(id: String, license: String, files: [MediaFile], steps: Int, cfg: Double, memoryGB: Double, kind: Kind = .image, method: String = "euler", sigmas: [Double] = []) {
        self.kind = kind; self.method = method; self.sigmas = sigmas; self.memoryGB = memoryGB; self.id = id; self.license = license; self.files = files; self.steps = steps; self.cfg = cfg
    }

    /// 見込みをこれだけ超えたら、作るのをやめる（GB）
    public var limitGB: Double { memoryGB * 1.5 }
    public var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    /// モデルのフォルダの中の置き場所
    public func directory(in models: URL) -> URL {
        models.appending(path: "media", directoryHint: .isDirectory).appending(path: id, directoryHint: .isDirectory)
    }
    /// 全部の部品がそろっているか（中身は取ったときに照合してあるので、ここでは大きさだけ見る）
    public func isInstalled(in models: URL) -> Bool {
        let dir = directory(in: models)
        return files.allSatisfy { MediaDownloader.size(dir.appending(path: $0.name)) == $0.bytes }
    }
    /// 補助プログラムに渡す部品の場所
    public func paths(in models: URL) -> [String: String] {
        paths(at: directory(in: models))
    }
    public func paths(at dir: URL) -> [String: String] {
        Dictionary(files.map { ($0.key, dir.appending(path: $0.name).path) }, uniquingKeysWith: { a, _ in a })
    }
}

public enum MediaCatalog {
    public static let models = [
        MediaModel(id: "FLUX.2-klein-4B", license: "Apache-2.0", files: [
            MediaFile(key: "diffusion_model_path", repo: "leejet/FLUX.2-klein-4B-GGUF", revision: "3b1f5a9dc3abb32238b053aeb3d823c30afdacbd",
                      name: "flux-2-klein-4b-Q8_0.gguf", bytes: 4_300_629_440, sha256: "0bba6951258ec8f92d51114a8fa13e66828297bfff58a738f52729b3ef66fa28"),
            MediaFile(key: "llm_path", repo: "unsloth/Qwen3-4B-GGUF", revision: "22c9fc8a8c7700b76a1789366280a6a5a1ad1120",
                      name: "Qwen3-4B-Q4_K_M.gguf", bytes: 2_497_281_312, sha256: "f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a"),
            MediaFile(key: "vae_path", repo: "black-forest-labs/FLUX.2-small-decoder", revision: "a3efc24f613ef42d9428af62fdbd6f5fd8856c4a",
                      name: "full_encoder_small_decoder.safetensors", bytes: 249_519_092, sha256: "ea4273f02d1fafbf8e1d1c2cf6018ed8748652eb0bf34f2dd91171f16f15ab62"),
        ], steps: 4, cfg: 1, memoryGB: 5.2),
        // 3 回で作れるように学んだ 5B。1.3B を 20 回かけるより速く、大きく、きれい（M6 で 832x480・2 秒が約 1 分）
        MediaModel(id: "FastWan2.2-TI2V-5B", license: "Apache-2.0 / MIT", files: [
            MediaFile(key: "diffusion_model_path", repo: "Green-Sky/FastWan2.2-TI2V-5B-FullAttn-GGUF", revision: "3e8fe5537b1200654868aa24ea8d0f4012fb3a1e",
                      name: "FastWan2.2-TI2V-5B-q6_k.gguf", bytes: 4_210_247_200, sha256: "416a87e30f2328dbefd7666ac90b395ead74f443748ff31c83483ac4ac6121cc"),
            MediaFile(key: "t5xxl_path", repo: "city96/umt5-xxl-encoder-gguf", revision: "b535255bee98c2b0a59ea7c0ae2dcd0c6657b3b7",
                      name: "umt5-xxl-encoder-Q4_K_M.gguf", bytes: 3_655_145_312, sha256: "17cf97a5bbbc60a646d6105b832b6f657ce904a8a1ad970e4b59df0c67584a40"),
            // 仕上げの部品。元の VAE は Metal でとても遅いので、小さい方を使う
            MediaFile(key: "taesd_path", url: URL(string: "https://raw.githubusercontent.com/madebyollin/taehv/9055eee0391548d1787938d040a161cbe396bf98/safetensors/taew2_2.safetensors")!,
                      name: "taew2_2.safetensors", bytes: 22_848_048, sha256: "b84609b2a133d48434bd9636bfcb44bf05168dc436e2d3cecf26256faa1f5325"),
        ], steps: 3, cfg: 1, memoryGB: 5.7, kind: .video, method: "lcm", sigmas: [1, 0.757, 0.522, 0]),
        // 絵柄の学習用。少ない回数で作れるようにする前の版で学び、できた絵柄は上の FLUX.2-klein-4B で使う
        MediaModel(id: "FLUX.2-klein-base-4B", license: "Apache-2.0", files: [
            MediaFile(key: "transformer", url: huggingFace("black-forest-labs/FLUX.2-klein-base-4B", "a3b4f4849157f664bdbc776fd7453c2783562f4d", "transformer/diffusion_pytorch_model.safetensors"),
                      name: "transformer.safetensors", bytes: 7_751_109_744, sha256: "e109674697ffa1a3983126e32512f5428a9442bd8df59f9c95566ee90a473bb6"),
            MediaFile(key: "vae", url: huggingFace("black-forest-labs/FLUX.2-klein-base-4B", "a3b4f4849157f664bdbc776fd7453c2783562f4d", "vae/diffusion_pytorch_model.safetensors"),
                      name: "vae.safetensors", bytes: 168_120_878, sha256: "ca70d2202afe6415bdbcb8793ba8cd99fd159cfe6192381504d6c4d3036e0f04"),
            MediaFile(key: "text/config.json", url: huggingFace("lmstudio-community/Qwen3-4B-MLX-4bit", "480ec45ecf06ae3c061e4ef11345d05c7fdb02f1", "config.json"),
                      name: "text/config.json", bytes: 937, sha256: "b5efdcf3b0035a3638e7228dad4d85f5c4a23f156eb7cdb0b44c8366a5d34d9b"),
            MediaFile(key: "text/model.safetensors", url: huggingFace("lmstudio-community/Qwen3-4B-MLX-4bit", "480ec45ecf06ae3c061e4ef11345d05c7fdb02f1", "model.safetensors"),
                      name: "text/model.safetensors", bytes: 2_263_022_417, sha256: "365a6fff57490ca4e89e354c3295b7f2f60ac3fcb0a8a3fa06e21b80bb4d19ca"),
            MediaFile(key: "text/tokenizer.json", url: huggingFace("lmstudio-community/Qwen3-4B-MLX-4bit", "480ec45ecf06ae3c061e4ef11345d05c7fdb02f1", "tokenizer.json"),
                      name: "text/tokenizer.json", bytes: 11_422_654, sha256: "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
            MediaFile(key: "text/tokenizer_config.json", url: huggingFace("lmstudio-community/Qwen3-4B-MLX-4bit", "480ec45ecf06ae3c061e4ef11345d05c7fdb02f1", "tokenizer_config.json"),
                      name: "text/tokenizer_config.json", bytes: 10_219, sha256: "8e7dd4250db58b2a29792562d727b2715dc0fe79a94b446caa4c07db39eceba6"),
        ], steps: 0, cfg: 1, memoryGB: StylePlan.memoryGB, kind: .style),
    ]
    private static func huggingFace(_ repo: String, _ revision: String, _ path: String) -> URL { URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(path)")! }
    public static func models(_ kind: MediaModel.Kind) -> [MediaModel] { models.filter { $0.kind == kind } }
    public static func model(_ id: String) -> MediaModel? { models.first { $0.id == id } }
}

/// 部品を取る。止まっても続きから取り、最後に中身を照合してから使える名前にする
public enum MediaDownloader {
    /// 取り終えたあとに、起動ディスクなどに残しておく空き
    static let spareBytes: Int64 = 5_000_000_000

    static func size(_ u: URL) -> Int64? {
        // URL は大きさを覚えてしまうので、毎回読み直す
        ((try? FileManager.default.attributesOfItem(atPath: u.resolvingSymlinksInPath().path))?[.size] as? NSNumber)?.int64Value
    }

    public static func fetch(_ model: MediaModel, into models: URL, session: URLSession = .shared, free: Int64? = nil,
                             progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let fm = FileManager.default, dir = model.directory(in: models)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for f in model.files where f.name.contains("/") { try fm.createDirectory(at: dir.appending(path: f.name).deletingLastPathComponent(), withIntermediateDirectories: true) }
        func part(_ f: MediaFile) -> URL { dir.appending(path: f.name + ".part") }
        let missing = model.files.filter { size(dir.appending(path: $0.name)) != $0.bytes }
        var done = model.bytes - missing.reduce(0) { $0 + $1.bytes }
        let need = missing.reduce(Int64(0)) { $0 + $1.bytes - min($1.bytes, size(part($1)) ?? 0) }
        let room = free ?? (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
            ?? ((try? fm.attributesOfFileSystem(forPath: dir.path))?[.systemFreeSize] as? NSNumber)?.int64Value
        if let room, room < need + spareBytes {
            throw APIError(507, String(format: "not enough disk space: %.1f GB is needed, %.1f GB is free", Double(need + spareBytes) / 1e9, Double(room) / 1e9))
        }
        for f in missing {
            let base = done
            try await fetch(f, part: part(f), session: session) { progress(Double(base + $0) / Double(model.bytes)) }
            let to = dir.appending(path: f.name)
            try? fm.removeItem(at: to)
            try fm.moveItem(at: part(f), to: to)
            done += f.bytes
        }
        progress(1)
    }

    private static func fetch(_ f: MediaFile, part: URL, session: URLSession, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var tries = 0
        while true {
            try Task.checkCancellation()
            var have = size(part) ?? 0
            if have > f.bytes { try FileManager.default.removeItem(at: part); have = 0 }
            if have == f.bytes { break }
            do {
                try await Transfer(part: part, from: have, limit: f.bytes, progress: progress).run(f.url, session: session)
            } catch let e as APIError { throw e }
            catch {
                if Task.isCancelled { throw CancellationError() }
                // 少しでも進んでいれば数え直す（長いダウンロードで、たまに切れるのは普通のこと）
                tries = (size(part) ?? 0) > have ? 1 : tries + 1
                if tries >= 5 { throw error }
                try await Task.sleep(for: .seconds(tries * 2))
            }
        }
        guard try await digest(part) == f.sha256 else {
            try? FileManager.default.removeItem(at: part)
            throw APIError(502, "the downloaded file \(f.name) did not match its checksum")
        }
    }

    private static func digest(_ u: URL) async throws -> String {
        try await Task.detached {
            let h = try FileHandle(forReadingFrom: u)
            defer { try? h.close() }
            var sha = SHA256()
            while let d = try autoreleasepool(invoking: { try h.read(upToCount: 8 << 20) }), !d.isEmpty { sha.update(data: d) }
            return sha.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}

/// 1 回の受け取り。届いた分からファイルに足していく
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let part: URL, limit: Int64, progress: @Sendable (Int64) -> Void
    private var have: Int64, told: Int64 = 0
    private var file: FileHandle?
    private var failure: (any Error)?
    private var waiting: CheckedContinuation<Void, any Error>?

    init(part: URL, from have: Int64, limit: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.part = part; self.have = have; self.limit = limit; self.progress = progress
    }

    func run(_ url: URL, session: URLSession) async throws {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        if have > 0 { r.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: r)
        task.delegate = self
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting = $0; task.resume() }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        do {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 || code == 206 else { throw code >= 500 || code == 429 ? URLError(.badServerResponse) : APIError(502, "the download server answered \(code)") }
            if code == 200 { have = 0 }   // 続きからに応じない相手なら、初めから
            if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
            let f = try FileHandle(forWritingTo: part)
            try f.truncate(atOffset: UInt64(have)); try f.seekToEnd()
            file = f
            return .allow
        } catch { failure = error; return .cancel }
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            have += Int64(data.count)
            guard have <= limit else { throw APIError(502, "the downloaded file is larger than expected") }
            try file?.write(contentsOf: data)
            if have - told > 4_000_000 || have == limit { told = have; progress(have) }
        } catch { failure = failure ?? error; dataTask.cancel() }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? file?.close()
        if let e = failure ?? error { waiting?.resume(throwing: e) } else { waiting?.resume() }
        waiting = nil
    }
}
