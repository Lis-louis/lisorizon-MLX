import Foundation
import MLX
import MLXEmbedders
import MLXLMCommon
import ServerCore

/// この Mac にあるモデルの種類（フォルダの中身で決める）
public enum ModelKind: String, Sendable, Hashable {
    /// 会話・文を作るモデル
    case chat
    /// 文を意味の数の並びにするモデル（POST /v1/embeddings で使う）
    case embedding
    /// 画像を作るモデル（POST /v1/images/generations で使う。MediaCatalog にあるもの）
    case image
    /// 動画を作るモデル（POST /v1/videos で使う。MediaCatalog にあるもの）
    case video

    /// 学習の間だけ取る場所（一覧には出ない）
    case training

    /// 補助プログラムが、作っている間だけ使うモデルか
    public var isMedia: Bool { self == .image || self == .video }

    /// 埋め込みのモデルと見なすのは、次のどれか：
    /// 1. sentence-transformers の形（modules.json・config_sentence_transformers.json・1_Pooling）
    /// 2. config.json の architectures が「〜Model」だけで、文を作る形（〜ForCausalLM・〜ForConditionalGeneration）が無い（BertModel・Gemma3TextModel など）
    /// 3. フォルダの名前に embed が入っている（mlx-community の Qwen3-Embedding のように、config.json が会話のモデルと同じ書き方のもの）
    public static func detect(_ directory: URL) -> ModelKind {
        let fm = FileManager.default
        for name in ["modules.json", "config_sentence_transformers.json", "1_Pooling"]
        where fm.fileExists(atPath: directory.appending(path: name).path) { return .embedding }
        if let d = try? Data(contentsOf: directory.appending(path: "config.json")),
           let list = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["architectures"] as? [String], !list.isEmpty,
           list.allSatisfy({ $0.hasSuffix("Model") }) { return .embedding }
        if directory.lastPathComponent.lowercased().contains("embed") { return .embedding }
        return .chat
    }
}

/// 埋め込みのモデルを 1 つ持つ。計算は会話のモデルと同じ順番待ち（gate）を通る（GPU を取り合わない）
public final class Embedder: Sendable {
    public let name: String
    private let container: EmbedderModelContainer
    private let turn: PriorityGate
    private let running = Counter()
    /// 1 つの文の長さの上限（字句数）。これより長い文は前から切る
    public static let maxTokens = 8_192

    public init(name: String, directory: URL, gate: PriorityGate = PriorityGate()) async throws {
        self.name = name
        self.turn = gate
        container = try await EmbedderModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
        Memory.cacheLimit = 512 * 1024 * 1024
    }

    /// 使っている頼みがあるか
    public var busy: Bool { running.value > 0 }

    /// 文ごとに、長さ 1 にそろえた数の並びと、使った字句の数を返す
    public func embed(_ texts: [String], priority: Priority = .normal, owner: String = "") async throws -> (vectors: [[Float]], tokens: Int) {
        running.add(1)
        defer { running.add(-1) }
        try await turn.enter(priority, owner: owner)
        do {
            // 1 つずつ計算する（詰め物の字句を入れないので、最後の字句で数を決めるモデルでも正しく読める）
            let result = try await container.perform { context -> ([[Float]], Int) in
                var vectors: [[Float]] = [], tokens = 0
                for text in texts {
                    try Task.checkCancellation()
                    var ids = context.tokenizer.encode(text: text, addSpecialTokens: true)
                    if ids.isEmpty { ids = [0] }
                    if ids.count > Self.maxTokens { ids = Array(ids.prefix(Self.maxTokens)) }
                    tokens += ids.count
                    let input = MLXArray(ids.map(Int32.init)).expandedDimensions(axis: 0)
                    let mask = MLXArray.ones([1, ids.count], type: Int32.self)
                    let output = context.model(input, positionIds: nil, tokenTypeIds: MLXArray.zeros(like: input), attentionMask: mask)
                    let pooled = context.pooling(output, mask: mask, normalize: true)
                    pooled.eval()
                    vectors.append(pooled[0].asArray(Float.self))
                }
                return (vectors, tokens)
            }
            await turn.leave()
            return (result.0, result.1)
        } catch { await turn.leave(); throw error }
    }

    /// 動いている計算が終わるまで待つ
    public func close() async {
        while running.value > 0 { try? await Task.sleep(for: .milliseconds(20)) }
        MLX.Stream.defaultStream.synchronize()
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add(_ n: Int) { lock.withLock { count += n } }
}
