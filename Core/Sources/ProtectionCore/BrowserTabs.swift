import Foundation

/// 開いたままのブラウザのタブを、長く見ていない順に閉じる決まり（タブの読み取りと閉じる操作は外でする）。
///
/// どの場合も閉じないもの：窓ごとのいま選んでいるタブ（だから窓は無くならない）、シークレットの窓、読み込み中、
/// Web のページでないもの（設定の画面・手元のファイルなど）、閉じないサイトの一覧にあるもの
public enum BrowserTabs {
    /// 対応するブラウザ（Chrome と同じ操作の仕組みを持つもの）
    public static let browsers: [(id: String, name: String)] = [
        ("com.google.Chrome", "Google Chrome"), ("com.microsoft.edgemac", "Microsoft Edge"), ("com.brave.Browser", "Brave"),
    ]

    public struct Tab: Sendable, Equatable, Identifiable {
        public var browser: String
        public var window: String
        public var tab: String
        public var url: String
        public var title: String
        /// その窓で選んでいるタブ
        public var active: Bool
        public var loading: Bool
        public var incognito: Bool
        public var id: String { "\(browser)/\(tab)" }
        public init(browser: String, window: String, tab: String, url: String, title: String, active: Bool = false, loading: Bool = false, incognito: Bool = false) {
            self.browser = browser; self.window = window; self.tab = tab; self.url = url; self.title = title
            self.active = active; self.loading = loading; self.incognito = incognito
        }
        public var host: String { URLComponents(string: url)?.host?.lowercased() ?? "" }
    }

    /// 閉じたタブ（開き直すため）
    public struct Closed: Codable, Sendable, Equatable, Identifiable {
        public var browser: String, url: String, title: String, at: Date
        public var id: String { "\(at.timeIntervalSince1970)/\(browser)/\(url)" }
        public init(_ t: Tab, at: Date) { browser = t.browser; url = t.url; title = t.title; self.at = at }
    }

    /// 最後に見た時刻を覚える係。ブラウザは最後に見た時刻を教えないので、ときどき様子を見て、選ばれていたタブを「見た」とする
    public struct Tracker: Sendable, Equatable {
        private var usedAt: [String: Double] = [:]
        public init() {}

        /// はじめて見たタブは、いま見たとみなす（いつから開いているか分からないので、閉じるのが遅くなる側に倒す）
        public mutating func observe(_ tabs: [Tab], now: Double) {
            var next: [String: Double] = [:]
            for t in tabs where !t.incognito { next[t.id] = t.active ? now : usedAt[t.id] ?? now }
            usedAt = next
        }
        public func idleSeconds(_ t: Tab, now: Double) -> Double? { usedAt[t.id].map { now - $0 } }
    }

    /// 閉じてよいタブを、長く見ていない順に
    public static func stale(_ tabs: [Tab], tracker: Tracker, settings: MemoryReclaim.Settings, now: Double, skip: Set<String> = []) -> [Tab] {
        let s = settings.normalized, limit = Double(s.tabIdleMinutes * 60)
        return tabs.compactMap { t -> (Tab, Double)? in
            guard !t.active, !t.incognito, !t.loading, !skip.contains(t.id), isWeb(t.url), !isKept(t.host, s.keepSites),
                  let idle = tracker.idleSeconds(t, now: now), idle >= limit else { return nil }
            return (t, idle)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func isWeb(_ url: String) -> Bool { let u = url.lowercased(); return u.hasPrefix("https://") || u.hasPrefix("http://") }
    /// example.com と書けば、www.example.com なども含む
    static func isKept(_ host: String, _ sites: [String]) -> Bool {
        host.isEmpty || sites.contains { s in
            let s = s.lowercased().trimmingCharacters(in: .whitespaces)
            return !s.isEmpty && (host == s || host.hasSuffix("." + s))
        }
    }

    /// 1 度に閉じる数。1 つあたりの見込みから決め、空き具合を見ながら少しずつ閉じる
    public static func batch(needGB: Double, browserGB: Double, tabs: Int) -> Int {
        guard needGB > 0, tabs > 0 else { return 0 }
        let each = max(0.03, browserGB / Double(tabs))
        return min(20, max(3, Int((needGB / each).rounded(.up))))
    }
    /// 閉じてもこれだけ減らなければ、そのブラウザのタブはもう閉じない（ブラウザが眠らせたタブは、もともとメモリを使っていない）
    public static let worthGB = 0.1

    // MARK: 読み取った文

    /// 項目の区切り・タブの区切り（題名や住所に入らない文字）
    public static let fieldSeparator = "\u{1F}", rowSeparator = "\u{1E}"
    /// 1 つのタブ：窓・種類・いま選んでいるタブ・タブ・読み込み中・住所・題名
    public static func parse(_ text: String, browser: String) -> [Tab] {
        text.components(separatedBy: rowSeparator).compactMap { row in
            let f = row.components(separatedBy: fieldSeparator)
            // 番号は数字だけ（閉じる命令に入れるので、ほかのものは受け付けない）
            guard f.count == 7, !f[3].isEmpty, f[3].allSatisfy(\.isASCIIDigit) else { return nil }
            return Tab(browser: browser, window: f[0], tab: f[3], url: f[5], title: f[6], active: f[2] == f[3], loading: f[4] == "true", incognito: f[1] != "normal")
        }
    }
}

private extension Character { var isASCIIDigit: Bool { ("0"..."9").contains(self) } }
