import CryptoKit
import Foundation

/// 会話の例 1 つ。最後は AI の答え
public struct TrainingExample: Sendable, Equatable, Hashable {
    public struct Turn: Codable, Sendable, Equatable, Hashable {
        public var role: String, content: String
        public init(_ role: String, _ content: String) { self.role = role; self.content = content }
    }
    /// 答えの前までのやり取り
    public var context: [Turn]
    /// 覚えさせる答え
    public var answer: String
    public init(context: [Turn], answer: String) { self.context = context; self.answer = answer }

    /// 1 つの会話から、AI の答えごとに 1 つの例を作る
    public static func from(_ turns: [Turn]) -> [TrainingExample] {
        turns.indices.compactMap { i in
            guard turns[i].role == "assistant", i > 0, turns[..<i].contains(where: { $0.role == "user" }) else { return nil }
            let a = turns[i].content.trimmingCharacters(in: .whitespacesAndNewlines)
            return a.isEmpty ? nil : TrainingExample(context: Array(turns[..<i]), answer: a)
        }
    }
    var line: JSON {
        .object(["messages": .array((context + [Turn("assistant", answer)]).map { .object(["role": .string($0.role), "content": .string($0.content)]) })])
    }
}

/// 学習の材料。読み取りと点検
public struct TrainingSet: Sendable, Equatable {
    public var examples: [TrainingExample] = []
    /// 読めなかった行（1 から）
    public var badLines: [Int] = []
    /// 同じ例が重なっていたので外した数
    public var duplicates = 0

    /// これより少ないと、覚えずに崩れやすい
    public static let minimum = 10
    public static let maximum = 5_000

    public init(_ examples: [TrainingExample] = []) { add(examples) }

    public mutating func add(_ more: [TrainingExample]) {
        var seen = Set(examples)
        for e in more { if seen.insert(e).inserted { examples.append(e) } else { duplicates += 1 } }
    }

    /// JSONL を読む。1 行に 1 つ：{"messages":[…]}・{"prompt","completion"}・{"instruction","input","output"}
    public init(jsonl text: String) {
        for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if let j = JSON(text: line), let e = Self.read(j), !e.isEmpty { add(e) } else { badLines.append(i + 1) }
        }
    }

    private static func read(_ j: JSON) -> [TrainingExample]? {
        func s(_ k: String) -> String? { j[k]?.string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        if case .array(let list)? = j["messages"] {
            var turns: [TrainingExample.Turn] = []
            for m in list {
                guard let r = m["role"]?.string, ["system", "user", "assistant"].contains(r), let c = m["content"]?.string else { return nil }
                turns.append(.init(r, c))
            }
            return TrainingExample.from(turns)
        }
        if let p = s("prompt"), let c = s("completion") ?? s("response") { return TrainingExample.from([.init("user", p), .init("assistant", c)]) }
        if let p = s("instruction"), let c = s("output") { return TrainingExample.from([.init("user", s("input").map { p + "\n\n" + $0 } ?? p), .init("assistant", c)]) }
        return nil
    }

    /// 個人の情報（メール・電話番号・カード番号らしい並び）が入っていそうな例の数
    public var personal: Int {
        examples.filter { e in
            let t = e.context.map(\.content).joined(separator: "\n") + "\n" + e.answer
            return t.contains(/[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/) || t.contains(/(^|[^0-9])0[0-9]{1,3}[-\s][0-9]{2,4}[-\s][0-9]{3,4}([^0-9]|$)/) || t.contains(/([0-9]{4}[-\s]){3}[0-9]{4}/)
        }.count
    }

    /// 学ぶ分と、覚えすぎを見つけるための分（1 割。学習には使わない）に分ける。同じ材料なら、いつも同じ分け方になる
    public func split() -> (train: [TrainingExample], check: [TrainingExample]) {
        func key(_ e: TrainingExample) -> String { SHA256.hash(data: Data(e.line.text.utf8)).map { String(format: "%02x", $0) }.joined() }
        let sorted = examples.map { (key($0), $0) }.sorted { $0.0 < $1.0 }.map(\.1)
        let n = examples.count < Self.minimum ? 0 : min(50, max(2, examples.count / 10))
        return (Array(sorted.dropFirst(n)), Array(sorted.prefix(n)))
    }
    public static func jsonl(_ e: [TrainingExample]) -> Data { Data(e.map { $0.line.text + "\n" }.joined().utf8) }
}

/// 学習 1 回の設定
public struct TrainingPlan: Codable, Sendable, Equatable {
    /// 覚えさせる強さ
    public enum Strength: String, Codable, Sendable, CaseIterable {
        case light, normal, strong
        public var rate: Double { switch self { case .light: 5e-5; case .normal: 1e-4; case .strong: 2e-4 } }
        /// 材料を何回くり返すか（途中で覚えすぎになったら、そこで止まる）
        public var rounds: Int { switch self { case .light: 2; case .normal: 4; case .strong: 6 } }
    }
    public var strength = Strength.normal
    /// 1 つの例の長さの上限（字句数）。長いほどメモリが要る
    public var maxTokens = 512
    public var layers = 16
    public var rank = 8
    public init() {}

    public static let tokenChoices = [256, 512, 1024, 2048]
    public func steps(_ count: Int) -> Int { min(2_000, max(40, count * strength.rounds)) }
}

/// 学習に要るメモリの見込み（GB）。M6 で測った値（Qwen3 1.7B 4bit、16 層：512 字句で 3.8、1024 字句で 6.6）に合わせた
public enum TrainingMemory {
    public static func estimate(modelGB: Double, hidden: Int, vocabulary: Int, layers: Int, tokens: Int) -> Double {
        let t = Double(tokens)
        return modelGB + 0.4 + t * (Double(vocabulary) * 16 + Double(min(layers, 64)) * Double(hidden) * 85) / 1e9
    }
}

/// できた追加分（LoRA）の説明。元のモデルが変わっていたら使わない
public struct AdapterInfo: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    /// 元のモデルの名前と、中身の印
    public var base: String, fingerprint: String
    public var examples: Int, steps: Int
    public var created: Date
    /// 学習に使っていない例での外れ具合（小さいほど良い）。前 → 後
    public var before: Double?, after: Double?
    public var id: String { name }
    /// モデルの一覧での名前
    public var model: String { base + "+" + name }

    public init(name: String, base: String, fingerprint: String, examples: Int, steps: Int, created: Date = Date(), before: Double? = nil, after: Double? = nil) {
        self.name = name; self.base = base; self.fingerprint = fingerprint; self.examples = examples; self.steps = steps
        self.created = created; self.before = before; self.after = after
    }

    public static let file = "lisorizon.json"
    public static func validName(_ s: String) -> Bool { s.count <= 40 && s.wholeMatch(of: /[\p{L}\p{N}][\p{L}\p{N} _\-]*/) != nil }

    /// 元のモデルの印：設定の中身と、重みのファイルの名前と大きさ
    public static func fingerprint(_ model: URL) -> String {
        var h = SHA256()
        h.update(data: (try? Data(contentsOf: model.appending(path: "config.json"))) ?? Data())
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: model.path)) ?? []).filter { $0.hasSuffix(".safetensors") }.sorted()
        for f in files { h.update(data: Data("\(f):\(MediaDownloader.size(model.appending(path: f)) ?? 0)\n".utf8)) }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// folder の中の、使えるもの
    public static func all(in folder: URL) -> [(info: AdapterInfo, directory: URL)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { d in
            guard FileManager.default.fileExists(atPath: d.appending(path: "adapters.safetensors").path),
                  let data = try? Data(contentsOf: d.appending(path: file)), let i = try? JSONDecoder().decode(AdapterInfo.self, from: data) else { return nil }
            return (i, d)
        }.sorted { $0.0.created > $1.0.created }
    }
}

/// 学習の補助プログラム（lisorizon-train）に渡す 1 回の仕事
public struct TrainingJob: Codable, Sendable, Equatable {
    public var model: String, train: String, check: String
    /// できたものを置くフォルダ。途中の控えもここに置くので、同じ仕事をもう一度渡すと続きから始まる
    public var output: String
    public var steps: Int, layers: Int, rank: Int, maxTokens: Int
    public var rate: Double
    public var seed: Int
    /// 前と後の答えを見くらべる質問
    public var questions: [String]
    public init(model: String, train: String, check: String, output: String, steps: Int, layers: Int, rank: Int, maxTokens: Int, rate: Double, seed: Int = 7, questions: [String] = []) {
        self.model = model; self.train = train; self.check = check; self.output = output; self.steps = steps; self.layers = layers
        self.rank = rank; self.maxTokens = maxTokens; self.rate = rate; self.seed = seed; self.questions = questions
    }
    public var line: String { String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self) }
}
