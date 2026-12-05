import Foundation

/// 頼みの種類。会話の長さの上限を、作業に合わせて変える
public enum TaskKind: String, Codable, Sendable, CaseIterable {
    /// ふつうの会話（控えめ）
    case chat
    /// 作業モード・ファイルを読む作業・ほかのアプリからの頼み（大きく）
    case work
}

/// モデルの形のうち、会話の記憶（KV キャッシュ）の大きさを決めるもの
public struct ModelShape: Sendable, Equatable {
    public var layers: Int
    public var kvHeads: Int
    public var headDim: Int
    /// モデルが扱える一番長い入力（分からなければ nil）
    public var maxPositions: Int?

    public init(layers: Int, kvHeads: Int, headDim: Int, maxPositions: Int? = nil) {
        self.layers = layers; self.kvHeads = kvHeads; self.headDim = headDim; self.maxPositions = maxPositions
    }

    /// モデルの config.json から読む。画像も読むモデルは text_config の中を見る
    public init?(configJSON data: Data) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let c = (root["text_config"] as? [String: Any]).map { root.merging($0) { _, inner in inner } } ?? root
        func int(_ k: String) -> Int? { (c[k] as? NSNumber)?.intValue }
        guard let layers = int("num_hidden_layers") ?? int("n_layer") ?? int("num_layers"), layers > 0 else { return nil }
        let heads = int("num_attention_heads") ?? int("n_head")
        let kv = int("num_key_value_heads") ?? heads
        var dim = int("head_dim")
        if dim == nil, let hidden = int("hidden_size") ?? int("n_embd"), let heads, heads > 0 { dim = hidden / heads }
        guard let kv, kv > 0, let dim, dim > 0 else { return nil }
        self.init(layers: layers, kvHeads: kv, headDim: dim, maxPositions: int("max_position_embeddings").flatMap { $0 > 0 ? $0 : nil })
    }

    public init?(directory: URL) {
        guard let d = try? Data(contentsOf: directory.appending(path: "config.json")) else { return nil }
        self.init(configJSON: d)
    }

    /// 1 字句ごとに要る記憶の大きさ（バイト。キーと値・16 ビットとして多めに見る）
    public var bytesPerToken: Int { 2 * layers * kvHeads * headDim * 2 }
}

/// 会話の長さの上限の決め方
public enum ContextMode: String, Codable, Sendable, CaseIterable {
    /// メモリとモデルから決める（おすすめ）
    case auto
    /// 利用者が決めた数（メモリの上限は超えない）
    case manual
}

/// 会話の長さの上限（字句数）を決める
public enum ContextPlanner {
    /// どんなときもこれより短くしない
    public static let floor = 4_096
    /// 自動で決めるときの上限
    public static let ceiling = 131_072
    /// ふつうの会話の、自動のときの上限
    public static let chatCeiling = 32_768
    /// 形が分からないモデルの上限
    public static let unknown = 16_384
    /// 余っているメモリのうち、会話の記憶に使ってよい割合（残りは計算の作業用）
    public static let share = 0.5

    /// メモリから決めた、このモデルの一番長い上限
    /// - Parameters:
    ///   - usedGB: いま読み込んでいるモデル（このモデルを含む）が使うメモリの見込み
    ///   - budgetGB: モデルに使ってよいメモリの合計
    public static func memoryLimit(shape: ModelShape?, usedGB: Double, budgetGB: Double) -> Int {
        guard let shape, shape.bytesPerToken > 0 else { return unknown }
        let spare = max(0, budgetGB - usedGB) * share * 1_073_741_824
        var tokens = Int(spare / Double(shape.bytesPerToken))
        tokens = min(tokens, shape.maxPositions ?? ceiling, ceiling)
        return max(floor, tokens / 1024 * 1024)
    }

    /// 頼みの種類と設定から、使う上限を決める
    /// - manual: 利用者が決めた数。memoryLimit を超えない
    /// - growForWork: 手動のときも、作業ではメモリの上限まで大きくする
    public static func limit(mode: ContextMode, manual: Int, growForWork: Bool, memoryLimit: Int, task: TaskKind) -> Int {
        switch mode {
        case .auto:
            return task == .chat ? min(memoryLimit, chatCeiling) : memoryLimit
        case .manual:
            let chosen = min(max(manual, floor), memoryLimit)
            return task == .work && growForWork ? memoryLimit : chosen
        }
    }
}
