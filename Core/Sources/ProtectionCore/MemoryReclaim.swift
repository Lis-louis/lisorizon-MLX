import Foundation

/// モデルを読み込むメモリが足りないとき、使っていないプログラムを閉じて空ける決まり。
/// OS から読んだ様子を外から渡すので、Mac にも Windows にも依らずにテストできる（lisorizon-WinX の memory_reclaim.rs と同じ決まり）。
///
/// 閉じてよいもの：
/// - 「閉じてよい一覧」に登録したもの（自動でも、API の頼みでも閉じる）
/// - しばらく前に出ていないアプリ（設定で入れたときだけ自動で閉じる。保存していない書類があれば、アプリが聞く）
/// - そのほかのアプリは、画面で利用者が選んだときだけ
///
/// どの場合も閉じないもの：OS のもの、ほかの利用者や管理者のもの、いま前に出ているアプリ、lisorizon 自身とその子、守る一覧にあるもの
public enum MemoryReclaim {
    /// 動いているプログラム 1 つの様子
    public struct Process: Sendable, Equatable {
        public var pid: Int32
        /// 親のプログラムの番号
        public var parent: Int32
        /// 名前（実行ファイルの名前）
        public var name: String
        /// 実行ファイルの場所（読めなければ空）
        public var path: String
        /// 起動のときの引数（読めなければ nil）
        public var arguments: [String]?
        /// アプリの ID（Mac の bundle ID・Windows のアプリの名前。無ければ nil）
        public var appID: String?
        /// 画面に表示されるアプリの名前（無ければ nil）
        public var displayName: String?
        /// いまの利用者のプログラムか
        public var ownedByUser: Bool
        /// このプログラムだけが使っているメモリ（GB）
        public var footprintGB: Double
        /// 窓を出すふつうのアプリ（Dock・タスクバーに出るもの）
        public var isApp: Bool
        /// いま前に出ている
        public var isFrontmost: Bool
        /// 最後に前に出てからの秒数（アプリだけ。分からなければ nil）
        public var idleSeconds: Double?
        /// 裏で働いている（音を出している・画面を眠らせないようにしている・計算している）。置きっぱなしとはみなさない
        public var isWorking = false

        public init(pid: Int32, parent: Int32 = 1, name: String, path: String = "", arguments: [String]? = nil, appID: String? = nil, displayName: String? = nil,
                    ownedByUser: Bool = true, footprintGB: Double, isApp: Bool = false, isFrontmost: Bool = false, idleSeconds: Double? = nil, isWorking: Bool = false) {
            self.isWorking = isWorking
            self.pid = pid; self.parent = parent; self.name = name; self.path = path; self.arguments = arguments; self.appID = appID
            self.displayName = displayName; self.ownedByUser = ownedByUser; self.footprintGB = footprintGB; self.isApp = isApp
            self.isFrontmost = isFrontmost; self.idleSeconds = idleSeconds
        }
        public var title: String { displayName ?? name }
    }

    /// 閉じてよいプログラムの見分け方（どれか 1 つ以上を書く。書いたものは全部合う必要がある）
    public struct Rule: Codable, Sendable, Equatable, Identifiable {
        /// 画面や記録に出す名前
        public var name: String
        /// アプリの ID（Mac の bundle ID など）
        public var appID: String?
        /// 実行ファイルの名前、または場所
        public var process: String?
        /// 起動のときの引数に、この文字が入っている
        public var arguments: String?
        /// プログラムの番号を書いたファイル（pid ファイル）
        public var pidFile: String?
        public var id: String { name + (appID ?? "") + (process ?? "") + (arguments ?? "") + (pidFile ?? "") }

        public init(name: String, appID: String? = nil, process: String? = nil, arguments: String? = nil, pidFile: String? = nil) {
            self.name = name; self.appID = appID; self.process = process; self.arguments = arguments; self.pidFile = pidFile
        }
        /// 見分け方が 1 つも無い決まりは、何にも合わない
        public var isEmpty: Bool { [appID, process, pidFile].allSatisfy { ($0 ?? "").isEmpty } }

        /// pidFiles：pidFile の場所 → 書かれていた番号
        public func matches(_ p: Process, pidFiles: [String: Int32] = [:]) -> Bool {
            guard !isEmpty else { return false }
            if let id = appID, !id.isEmpty, p.appID?.caseInsensitiveCompare(id) != .orderedSame { return false }
            if let want = process, !want.isEmpty {
                let same = want.contains("/") || want.contains("\\")
                    ? p.path.caseInsensitiveCompare(want) == .orderedSame
                    : p.name.caseInsensitiveCompare(want) == .orderedSame || (p.path as NSString).lastPathComponent.caseInsensitiveCompare(want) == .orderedSame
                if !same { return false }
            }
            if let want = arguments, !want.isEmpty {
                guard let args = p.arguments, args.joined(separator: " ").localizedCaseInsensitiveContains(want) else { return false }
            }
            if let file = pidFile, !file.isEmpty {
                guard let pid = pidFiles[file], pid == p.pid else { return false }
            }
            return true
        }
    }

    /// 閉じる候補 1 つ
    public struct Candidate: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            /// 閉じてよい一覧に登録したもの（終了の合図を送る。止まらなければ強制終了）
            case registered(String)
            /// しばらく前に出ていないアプリ（ふつうの終了を頼む）
            case idleApp
            /// そのほかのアプリ（画面で選んだときだけ。ふつうの終了を頼む）
            case app
        }
        public var pid: Int32
        public var name: String
        /// このプログラムと、その子が使っているメモリ（GB）
        public var gb: Double
        public var kind: Kind
        public var idleSeconds: Double?
        public var id: Int32 { pid }
        public init(pid: Int32, name: String, gb: Double, kind: Kind, idleSeconds: Double? = nil) {
            self.pid = pid; self.name = name; self.gb = gb; self.kind = kind; self.idleSeconds = idleSeconds
        }
        public var isRegistered: Bool { if case .registered = kind { return true } else { return false } }
    }

    /// OS のものが置かれる場所（ここにあるものは閉じない）
    public static let systemPaths = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/", "/private/", "/Applications/Utilities/",
                                     "C:\\Windows\\", "C:\\Program Files\\WindowsApps\\"]
    /// OS のアプリの ID のはじまり
    public static let systemAppPrefixes = ["com.apple."]

    /// いつも閉じないアプリ。lisorizon を使う仲間で、AI の返事を待つ間に後ろに回っても、書きかけの文書を開いている
    public static let family = ["com.lisorizon.lisoffice", "lis-office"]

    /// どの場合も閉じないか（lis Office・OS のもの・ほかの利用者のもの・前に出ているアプリ・lisorizon 自身と子・守る一覧）
    public static func isProtected(_ p: Process, selfPID: Int32, protected: [String]) -> Bool {
        if p.pid <= 1 || p.pid == selfPID || p.parent == selfPID { return true }
        if !p.ownedByUser || p.isFrontmost { return true }
        if p.path.isEmpty { return true }   // 場所が読めないものは、何か分からないので閉じない
        if systemPaths.contains(where: { p.path.lowercased().hasPrefix($0.lowercased()) }) { return true }
        if let id = p.appID, systemAppPrefixes.contains(where: { id.hasPrefix($0) }) { return true }
        return (protected + family).contains { w in
            !w.isEmpty && (p.appID?.caseInsensitiveCompare(w) == .orderedSame || p.name.caseInsensitiveCompare(w) == .orderedSame
                           || p.displayName?.caseInsensitiveCompare(w) == .orderedSame)
        }
    }

    /// そのプログラムと、子・孫のメモリの合計（ブラウザなどは手伝いのプログラムに分かれている）
    public static func groupGB(_ pid: Int32, in processes: [Process]) -> Double {
        var children: [Int32: [Process]] = [:]
        for p in processes where p.pid != p.parent { children[p.parent, default: []].append(p) }
        var total = 0.0, seen: Set<Int32> = [], stack = [pid]
        while let id = stack.popLast(), seen.insert(id).inserted {
            if let me = processes.first(where: { $0.pid == id }), me.ownedByUser { total += me.footprintGB }
            stack.append(contentsOf: (children[id] ?? []).map(\.pid))
        }
        return total
    }

    /// そのプログラムか、子・孫のどれかが裏で働いているか
    static func groupWorks(_ pid: Int32, in processes: [Process]) -> Bool {
        let parents = Dictionary(processes.map { ($0.pid, $0.parent) }, uniquingKeysWith: { a, _ in a })
        return processes.contains { p in
            guard p.isWorking else { return false }
            var id = p.pid, steps = 0
            while id != pid, let up = parents[id], up != id, steps < 32 { id = up; steps += 1 }
            return id == pid
        }
    }

    /// これより小さいアプリは、置きっぱなしでも先には閉じない（閉じてもほとんど空かない）
    public static let smallGB = 0.2

    /// 閉じてよいものの一覧。登録したもの（メモリの多い順）→ 使っていないアプリ（置きっぱなしの可能性が高い＝長く使っていない順。
    /// 小さいものは最後）→ ほかのアプリ（メモリの多い順）
    public static func candidates(_ processes: [Process], settings: Settings, selfPID: Int32, pidFiles: [String: Int32] = [:]) -> [Candidate] {
        let s = settings.normalized
        var registered: [Candidate] = [], idle: [Candidate] = [], apps: [Candidate] = []
        for p in processes where !isProtected(p, selfPID: selfPID, protected: s.protected) {
            let gb = groupGB(p.pid, in: processes)
            if let rule = s.registered.first(where: { $0.matches(p, pidFiles: pidFiles) }) {
                registered.append(Candidate(pid: p.pid, name: rule.name, gb: gb, kind: .registered(rule.name), idleSeconds: p.idleSeconds))
            } else if p.isApp {
                let isIdle = (p.idleSeconds ?? 0) >= Double(s.idleMinutes * 60) && !groupWorks(p.pid, in: processes)
                apps.append(Candidate(pid: p.pid, name: p.title, gb: gb, kind: isIdle ? .idleApp : .app, idleSeconds: p.idleSeconds))
            }
        }
        let order: (Candidate, Candidate) -> Bool = { $0.gb > $1.gb }
        idle = apps.filter { $0.kind == .idleApp }.sorted { a, b in
            if (a.gb >= smallGB) != (b.gb >= smallGB) { return a.gb >= smallGB }
            let x = a.idleSeconds ?? 0, y = b.idleSeconds ?? 0
            return x == y ? a.gb > b.gb : x > y
        }
        return registered.sorted(by: order) + idle + apps.filter { $0.kind == .app }.sorted(by: order)
    }

    /// 自動で閉じる順（needGB だけ空くまで）。使っていないアプリは設定で入れたときだけ。
    /// onlyRegistered：API からの頼み（登録したものだけ）
    public static func plan(_ candidates: [Candidate], needGB: Double?, settings: Settings, onlyRegistered: Bool = false, skip: Set<Int32> = []) -> [Candidate] {
        let s = settings.normalized
        let allowed = candidates.filter { c in
            guard !skip.contains(c.pid), c.gb > 0 else { return false }
            switch c.kind {
            case .registered: return true
            case .idleApp: return !onlyRegistered && s.quitIdleApps
            case .app: return false
            }
        }
        guard let need = needGB else { return allowed.filter(\.isRegistered) }
        var picked: [Candidate] = [], freed = 0.0
        for c in allowed where freed < need {
            picked.append(c); freed += c.gb
        }
        return picked
    }

    /// 設定（config.json の memory）
    public struct Settings: Codable, Sendable, Equatable {
        /// モデルを読み込むメモリが足りないとき、自動で空ける
        public var autoReclaim = true
        /// しばらく前に出ていないアプリも、自動で終了を頼む
        public var quitIdleApps = false
        /// この分数、前に出ていないアプリを「使っていない」とみなす
        public var idleMinutes = 30
        /// ブラウザの、長く見ていないタブも閉じる（Google Chrome など。初めは切ってある）
        public var closeOldTabs = false
        /// この分数、見ていないタブを「置きっぱなし」とみなす
        public var tabIdleMinutes = 120
        /// 閉じないサイト（裏で音を流す・通話する・手元で作っているもの）
        public var keepSites = Settings.defaultKeepSites
        /// 閉じてよい一覧
        public var registered: [Rule] = []
        /// 閉じない一覧（アプリの ID・名前）。端末や編集のアプリは、中で作業が動いていることが多いので初めから入れておく
        public var protected = Settings.defaultProtected
        public init() {}

        public static let idleRange = 5...1440
        public static let tabIdleRange = 30...10_080
        public static let defaultKeepSites = ["meet.google.com", "zoom.us", "teams.microsoft.com", "teams.live.com", "discord.com", "slack.com",
                                              "youtube.com", "spotify.com", "music.apple.com", "soundcloud.com", "twitch.tv", "localhost", "127.0.0.1"]
        public static let defaultProtected = ["com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
                                              "com.github.wez.wezterm", "org.alacritty", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92",
                                              "dev.zed.Zed", "com.anthropic.claudefordesktop", "com.jetbrains.intellij", "com.google.android.studio"]

        public var normalized: Settings {
            var s = self
            s.idleMinutes = min(max(idleMinutes, Self.idleRange.lowerBound), Self.idleRange.upperBound)
            s.tabIdleMinutes = min(max(tabIdleMinutes, Self.tabIdleRange.lowerBound), Self.tabIdleRange.upperBound)
            s.registered = registered.filter { !$0.isEmpty }
            return s
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self), d = Self()
            autoReclaim = try c.decodeIfPresent(Bool.self, forKey: .autoReclaim) ?? d.autoReclaim
            quitIdleApps = try c.decodeIfPresent(Bool.self, forKey: .quitIdleApps) ?? d.quitIdleApps
            idleMinutes = try c.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? d.idleMinutes
            closeOldTabs = try c.decodeIfPresent(Bool.self, forKey: .closeOldTabs) ?? d.closeOldTabs
            tabIdleMinutes = try c.decodeIfPresent(Int.self, forKey: .tabIdleMinutes) ?? d.tabIdleMinutes
            keepSites = try c.decodeIfPresent([String].self, forKey: .keepSites) ?? d.keepSites
            registered = try c.decodeIfPresent([Rule].self, forKey: .registered) ?? []
            protected = try c.decodeIfPresent([String].self, forKey: .protected) ?? d.protected
        }
    }
}
