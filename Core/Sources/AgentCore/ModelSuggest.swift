import Foundation
import ServerCore

/// 頼みに合うモデル：送る前に、入っているモデルの中からもっと合うものをすすめる（Windows 版 recommend.rs の後半と同じ）
public enum ModelSuggest {
    /// 入っているモデル（アプリの /api/v1/status の models から）
    public struct Installed: Sendable, Equatable {
        public var id: String
        public var sizeGB: Double
        /// 会話・作業モードで使える文脈の長さ（字句）
        public var chatContext: Int, workContext: Int
        /// この Mac で動かせる
        public var fits: Bool
        /// 画像を読める（読み込んだことがあって分かっているとき）
        public var visionKnown: Bool
        public init(id: String, sizeGB: Double, chatContext: Int, workContext: Int, fits: Bool = true, visionKnown: Bool = false) {
            self.id = id; self.sizeGB = sizeGB; self.chatContext = chatContext; self.workContext = workContext; self.fits = fits; self.visionKnown = visionKnown
        }

        /// status の models の 1 つから読む（埋め込みのモデルは除く）
        public init?(status m: JSON) {
            guard let id = m["id"]?.string, m["kind"]?.string ?? "chat" == "chat" else { return nil }
            func num(_ v: JSON?) -> Double { switch v { case .double(let d)?: d; case .int(let i)?: Double(i); default: 0 } }
            self.init(id: id, sizeGB: num(m["size_gb"]), chatContext: Int(num(m["context"]?["chat"])), workContext: Int(num(m["context"]?["work"])),
                      fits: m["fits"] != .bool(false), visionKnown: m["vision"] == .bool(true))
        }

        /// 画像を読める（名前から見る。読み込んだことがあればその結果）
        public var vision: Bool {
            if visionKnown { return true }
            let n = id.lowercased()
            return ["-vl", "vl-", "vision", "llava", "pixtral", "smolvlm", "gemma-3-4b", "gemma-3-12b", "gemma-3-27b", "gemma-3n", "gemma-4"].contains { n.contains($0) }
        }
    }

    /// 頼みが求めるもの
    public enum Need: Sendable, Equatable {
        /// 作る・直す・コード（賢さと長い文脈）
        case build
        /// 考える・調べる・長い文を読む（賢さ）
        case think
        /// 画像を読む
        case vision
        /// 短いあいさつや雑談（速さ）
        case quick
    }

    /// 頼みの文から、求めるものを見る（はっきりしないときは nil）
    public static func need(_ text: String, work: Bool, hasImage: Bool) -> Need? {
        if hasImage { return .vision }
        let t = text.lowercased()
        let has = { (words: [String]) in words.contains { t.contains($0) } }
        let build = ["作って", "作成", "作る", "プログラム", "コード", "実装", "直して", "修正", "バグ", "ゲーム", "アプリ", "スクリプト", "関数",
                     "python", "javascript", "rust", "swift", "html", "build", "create", "implement", "fix", "code", "script", "program", "refactor", "debug"]
        let think = ["計算", "証明", "分析", "比較", "詳しく", "理由", "考えて", "要約", "まとめて", "翻訳", "計画", "設計",
                     "explain", "analy", "compare", "prove", "summar", "translate", "plan", "why"]
        if has(build) || work { return .build }
        if has(think) || text.count > 600 { return .think }
        if text.count <= 30 { return .quick }
        return nil
    }

    /// 求めるものに合う、入っているモデル（いまのモデルのほうがよい・同じなら nil）。(名前, 理由)
    public static func suggest(_ need: Need, work: Bool, current: String, models: [Installed]) -> (String, String)? {
        let say = AgentRunner.say
        let usable = models.filter { $0.fits && $0.sizeGB > 0 }
        let cur = usable.first { $0.id == current }
        // 道具の説明と指示だけで数千字句を使うので、作業には長い文脈が要る
        func ctxOK(_ m: Installed, _ n: Int) -> Bool { (work ? m.workContext : m.chatContext) >= n }
        func biggest(_ n: Int) -> Installed? { usable.filter { ctxOK($0, n) }.max { $0.sizeGB < $1.sizeGB } }
        let pick: Installed, reason: String
        switch need {
        case .build:
            guard let p = biggest(16 * 1024) else { return nil }
            pick = p; reason = say("ファイル作りやコードは、より賢いモデルのほうが最後までうまく進みます。", "Bigger models do better at building and coding tasks.")
        case .think:
            guard let p = biggest(8 * 1024) else { return nil }
            pick = p; reason = say("考える頼みは、より賢いモデルのほうが正確です。", "Bigger models are more accurate at reasoning.")
        case .vision:
            if cur?.vision == true { return nil }
            guard let p = usable.filter(\.vision).min(by: { $0.sizeGB < $1.sizeGB }) else { return nil }
            pick = p; reason = say("このモデルは画像を読めます。", "This model can read images.")
        case .quick:
            guard let p = usable.filter({ ctxOK($0, 8 * 1024) }).min(by: { $0.sizeGB < $1.sizeGB }) else { return nil }
            pick = p; reason = say("短い会話なら、軽いモデルのほうが速く答えます。", "A lighter model answers short chats faster.")
        }
        if pick.id == current { return nil }
        // 少しの差ではすすめない（何度も聞かれるとうるさいので）
        if let c = cur {
            switch need {
            // where は後ろの 1 つにしか掛からないので、分けて書く
            case .build where pick.sizeGB < c.sizeGB * 1.3, .think where pick.sizeGB < c.sizeGB * 1.3: return nil
            case .quick where c.sizeGB < pick.sizeGB * 1.8: return nil
            default: break
            }
        }
        return (pick.id, reason)
    }
}
