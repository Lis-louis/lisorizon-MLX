import Foundation

/// 画像の絵柄の学習（LoRA）。材料 1 枚と、その説明
public struct StyleImage: Codable, Sendable, Equatable {
    public var path: String, caption: String
    public init(path: String, caption: String) { self.path = path; self.caption = caption }
}

public enum StylePlan {
    public static let images = 5...100
    /// 学習に使う大きさ。大きくするとメモリが足りなくなる
    public static let side = 256
    public static let rank = 8, bits = 8, rate = 2e-4
    /// 学習中に使う最大のメモリ（GB）。M6 で測った値は 11.1
    public static let memoryGB = 11.5
    /// 1 回にかかる時間（秒）。M6 のアプリの中で測った値で、チップを冷ます休みを含む（計算だけなら約 2.8）
    public static let secondsPerStep = 6.0

    /// 10 枚なら、ふつうで 200 回
    public static func steps(_ images: Int, _ s: TrainingPlan.Strength) -> Int {
        let each = switch s { case .light: 10; case .normal: 20; case .strong: 35 }
        return min(1_500, max(100, images * each))
    }
    /// 文の頭に置く形。学習のときと使うときで、必ず同じにする
    public static func lead(_ trigger: String) -> String { trigger + " style" }
    /// ほかの学習ソフトの目印（[trigger]）を外した説明。合言葉はこちらで足す
    public static func plain(_ caption: String) -> String {
        caption.replacingOccurrences(of: "[trigger]", with: "", options: .caseInsensitive).trimmingCharacters(in: CharacterSet(charactersIn: ",").union(.whitespacesAndNewlines))
    }
    /// 画像を作るときの文に入れる合言葉。ほかの意味を持つ言葉だと、元の絵が混ざるので、英字と数字だけ
    public static func validTrigger(_ s: String) -> Bool { s.wholeMatch(of: /[A-Za-z][A-Za-z0-9]{2,23}/) != nil }
}

/// できた絵柄の説明
public struct StyleInfo: Codable, Sendable, Equatable, Identifiable {
    public var name: String, trigger: String
    /// 使える画像のモデル
    public var model: String
    public var images: Int, steps: Int
    public var created: Date
    public var id: String { name }
    public init(name: String, trigger: String, model: String, images: Int, steps: Int, created: Date = Date()) {
        self.name = name; self.trigger = trigger; self.model = model; self.images = images; self.steps = steps; self.created = created
    }

    public static let file = "style.json", weights = "style.safetensors"

    /// folder の中の、使えるもの（新しい順）
    public static func all(in folder: URL) -> [(info: StyleInfo, directory: URL)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { d in
            guard FileManager.default.fileExists(atPath: d.appending(path: weights).path),
                  let data = try? Data(contentsOf: d.appending(path: file)), let i = try? JSONDecoder().decode(StyleInfo.self, from: data) else { return nil }
            return (i, d)
        }.sorted { $0.0.created > $1.0.created }
    }

    /// 合言葉が文に無ければ、頭に足す
    public func prompt(_ p: String) -> String { p.range(of: trigger, options: .caseInsensitive) == nil ? "\(StylePlan.lead(trigger)), \(p)" : p }
}

/// 学習の補助プログラム（lisorizon-train）に渡す、絵柄の仕事
public struct StyleJob: Codable, Sendable, Equatable {
    /// 学習に使う部品のフォルダ（MediaCatalog の .style）
    public var parts: String
    public var styleImages: [StyleImage]
    /// できたものと、途中の控えを置くフォルダ
    public var output: String
    public var trigger: String
    public var steps: Int, side: Int, rank: Int, bits: Int
    public var rate: Double, seed: Int
    public init(parts: String, images: [StyleImage], output: String, trigger: String, steps: Int, side: Int = StylePlan.side, rank: Int = StylePlan.rank, bits: Int = StylePlan.bits, rate: Double = StylePlan.rate, seed: Int = 7) {
        self.parts = parts; styleImages = images; self.output = output; self.trigger = trigger; self.steps = steps; self.side = side
        self.rank = rank; self.bits = bits; self.rate = rate; self.seed = seed
    }
    public var line: String { String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self) }
    /// 学習に使う説明。何も書いていなければ、合言葉だけ
    public func caption(_ i: StyleImage) -> String {
        let c = StylePlan.plain(i.caption)
        return c.isEmpty ? StylePlan.lead(trigger) : "\(StylePlan.lead(trigger)), \(c)"
    }
}
