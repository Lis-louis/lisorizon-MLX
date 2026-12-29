import Foundation

/// 公開された版 1 つ
public struct Release: Sendable, Equatable {
    public var version: String
    /// リリースのページ（GitHub）
    public var url: URL
    public var name: String
    public init(version: String, url: URL, name: String) { self.version = version; self.url = url; self.name = name }
}

/// 新しい版が出たかを確かめる。GitHub の「最新のリリース」を読んで知らせるだけ。更新の公開鍵が入っていない組み立て（自分でビルドしたものなど）で使う。配るアプリの入れ替えは AppUpdater（Sparkle）
public enum Updates {
    public static let repository = "Lis-louis/lisorizon-MLX"
    /// 自動で確かめる間隔
    public static let interval: TimeInterval = 24 * 3600
    static let api = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    /// 開いてよいページ（このリポジトリのリリースだけ）
    public static let pages = "https://github.com/\(repository)/releases/"

    /// "v0.5.0" や "0.5.0-beta" を [0, 5, 0] にする。読めなければ nil
    public static func numbers(_ s: String) -> [Int]? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        if let dash = t.firstIndex(where: { $0 == "-" || $0 == "+" }) { t = String(t[..<dash]) }
        let parts = t.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.count <= 4, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        return parts.map { $0! }
    }

    /// a が b より新しいか（0.5 と 0.5.0 は同じ）
    public static func isNewer(_ a: String, than b: String) -> Bool {
        guard var x = numbers(a), var y = numbers(b) else { return false }
        let n = max(x.count, y.count)
        x += Array(repeating: 0, count: n - x.count); y += Array(repeating: 0, count: n - y.count)
        return y.lexicographicallyPrecedes(x)
    }

    /// GitHub の答えから読む。下書き・試しの版・このリポジトリ以外のページは使わない
    public static func parse(_ data: Data) -> Release? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = o["tag_name"] as? String, numbers(tag) != nil,
              let page = o["html_url"] as? String, page.hasPrefix(pages), let url = URL(string: page) else { return nil }
        if o["draft"] as? Bool == true || o["prerelease"] as? Bool == true { return nil }
        let v = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        return Release(version: v, url: url, name: (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "lisorizon-MLX \(v)")
    }

    /// 最新の版を読む。送るのはアプリの名前と版だけ
    public static func latest(current: String) async throws -> Release? {
        var r = URLRequest(url: api, timeoutInterval: 15)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("lisorizon-MLX/\(current)", forHTTPHeaderField: "User-Agent")
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // まだリリースがない（404）ときは「新しい版はない」
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return parse(data)
    }
}
