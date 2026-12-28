import Foundation
import ServerCore

/// Web で調べる。設定でオンにしたときだけ道具として出す
public enum Web {
    /// この Mac の中・家のネットワークの機械には行かせない（lisorizon の API を動かされないように）
    public static func isPublic(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal") || !host.contains(".") && !host.contains(":") { return false }
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h.contains(":") {   // IPv6
            return !(h == "::1" || h == "::" || h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("fe80") || h.hasPrefix("::ffff:"))
        }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 || h.allSatisfy({ $0.isNumber || $0 == "." }) {
            guard parts.count == 4 else { return false }
            let (a, b) = (parts[0], parts[1])
            if a == 0 || a == 10 || a == 127 || a >= 224 { return false }
            if a == 169 && b == 254 { return false }
            if a == 172 && (16...31).contains(b) { return false }
            if a == 192 && b == 168 { return false }
            if a == 100 && (64...127).contains(b) { return false }
        }
        return true
    }

    /// 名前を引いた先も公か（名前を引くと 127.0.0.1 になる住所で、中に入られないように）
    static func resolvesPublic(_ url: URL) async -> Bool {
        guard let host = url.host else { return false }
        return await withCheckedContinuation { c in
            DispatchQueue.global().async {
                var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
                hints.ai_socktype = SOCK_STREAM
                guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { c.resume(returning: false); return }
                defer { freeaddrinfo(first) }
                var ok = true, p: UnsafeMutablePointer<addrinfo>? = first
                while let a = p {
                    var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        let literal = ip.contains(":") ? "[\(ip)]" : ip
                        if let u = URL(string: "https://\(literal)/"), !isPublic(u) { ok = false }
                    }
                    p = a.pointee.ai_next
                }
                c.resume(returning: ok)
            }
        }
    }

    /// つなぐ先が公でないなら、たどらない
    final class Guard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? {
            guard let u = newRequest.url, Web.isPublic(u), await Web.resolvesPublic(u) else { return nil }
            return newRequest
        }
    }
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20; c.timeoutIntervalForResource = 40
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh) lisorizon-MLX", "Accept-Language": Locale.preferredLanguages.first ?? "en"]
        return URLSession(configuration: c, delegate: Guard(), delegateQueue: nil)
    }()

    static func get(_ url: URL, headers: [String: String] = [:], maxBytes: Int = 3 * 1024 * 1024) async throws -> (Data, String) {
        guard isPublic(url), await resolvesPublic(url) else { throw ToolError("Only public http(s) addresses can be opened.") }
        var r = URLRequest(url: url)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let (bytes, response) = try await session.bytes(for: r)
        guard let http = response as? HTTPURLResponse else { throw ToolError("No response.") }
        guard (200..<300).contains(http.statusCode) else { throw ToolError("The site answered \(http.statusCode).") }
        var data = Data()
        for try await b in bytes { data.append(b); if data.count >= maxBytes { break } }
        return (data, http.value(forHTTPHeaderField: "Content-Type") ?? "")
    }

    /// HTML から読める文を取り出す
    public static func text(fromHTML html: String) -> String {
        var s = html
        for tag in ["script", "style", "noscript", "svg", "head", "nav", "footer"] {
            s = s.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<(br|/p|/div|/li|/h[1-6]|/tr)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        s = decodeEntities(s)
        let lines = s.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "[ \\t\\u00a0]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        for l in lines where !l.isEmpty || out.last?.isEmpty == false { out.append(l) }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ s: String) -> String {
        var s = s
        for (k, v) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&#x27;": "'", "&#x2F;": "/"] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        // 数の形（&#12354; &#x3042;）
        if let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = s as NSString
            var out = "", last = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let hex = ns.substring(with: m.range(at: 1)) == "x"
                if let n = UInt32(ns.substring(with: m.range(at: 2)), radix: hex ? 16 : 10), let u = Unicode.Scalar(n) { out.unicodeScalars.append(u) }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            s = out
        }
        return s.replacingOccurrences(of: "&amp;", with: "&")
    }

    public struct Hit: Sendable, Equatable { public var title: String, url: String, snippet: String }

    /// DuckDuckGo の HTML 版の結果を読む
    public static func parseDuckDuckGo(_ html: String) -> [Hit] {
        func first(_ pattern: String, in text: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
        var hits: [Hit] = []
        for block in html.components(separatedBy: "result__body").dropFirst() {
            guard let tag = first(#"(<a[^>]*class="result__a"[^>]*>)"#, in: block),
                  var link = first(#"href="([^"]*)""#, in: tag).map(decodeEntities),
                  let title = first(#"class="result__a"[^>]*>([\s\S]*?)</a>"#, in: block).map({ text(fromHTML: $0) }), !title.isEmpty else { continue }
            // //duckduckgo.com/l/?uddg=<本当の先>
            if let r = link.range(of: "uddg="), let real = link[r.upperBound...].split(separator: "&").first?.removingPercentEncoding { link = real }
            if link.hasPrefix("//") { link = "https:" + link }
            guard !link.contains("duckduckgo.com/y.js") else { continue }
            let snippet = first(#"class="result__snippet"[^>]*>([\s\S]*?)</(?:a|div)>"#, in: block).map { text(fromHTML: $0) } ?? ""
            hits.append(Hit(title: title, url: link, snippet: snippet))
            if hits.count >= 8 { break }
        }
        return hits
    }

    public static func search(_ q: String, _ cfg: AppConfig.Web) async throws -> [Hit] {
        switch cfg.provider {
        case .duckduckgo:
            var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
            c.queryItems = [URLQueryItem(name: "q", value: q)]
            let (d, _) = try await get(c.url!)
            return parseDuckDuckGo(String(decoding: d, as: UTF8.self))
        case .brave:
            guard !cfg.braveKey.isEmpty else { throw ToolError("Set a Brave Search API key in Settings → Agent.") }
            var c = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")!
            c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "count", value: "8")]
            let (d, _) = try await get(c.url!, headers: ["X-Subscription-Token": cfg.braveKey, "Accept": "application/json"])
            let results = JSON(text: String(decoding: d, as: UTF8.self))?["web"]?["results"]
            guard case .array(let list)? = results else { return [] }
            return list.compactMap { r in
                guard let t = r["title"]?.string, let u = r["url"]?.string else { return nil }
                return Hit(title: text(fromHTML: t), url: u, snippet: text(fromHTML: r["description"]?.string ?? ""))
            }
        case .searxng:
            guard var c = URLComponents(string: cfg.searxngURL.trimmingCharacters(in: .whitespaces)), c.host != nil else { throw ToolError("Set a SearXNG address in Settings → Agent.") }
            c.path = (c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path) + "/search"
            c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "format", value: "json")]
            // SearXNG は自分で立てることが多いので、家のネットワークも許す（この Mac の中は許さない）
            guard let url = c.url, let host = url.host, !["localhost", "127.0.0.1", "::1"].contains(host) else { throw ToolError("The SearXNG address is not allowed.") }
            let (bytes, _) = try await session.data(from: url)
            guard case .array(let list)? = JSON(text: String(decoding: bytes, as: UTF8.self))?["results"] else { return [] }
            return list.prefix(8).compactMap { r in
                guard let t = r["title"]?.string, let u = r["url"]?.string else { return nil }
                return Hit(title: t, url: u, snippet: r["content"]?.string ?? "")
            }
        }
    }
}

extension Web {
    /// ページの文字。役所などのページには Shift_JIS・EUC-JP のものがあるので、書いてある文字コードで読む
    static func decode(_ d: Data, _ contentType: String) -> String {
        if let s = String(data: d, encoding: .utf8) { return s }
        let head = contentType + "\n" + String(decoding: d.prefix(2048), as: UTF8.self)
        if let r = head.range(of: #"charset\s*=\s*["']?[A-Za-z0-9_\-]+"#, options: [.regularExpression, .caseInsensitive]) {
            let name = head[r].split(separator: "=", maxSplits: 1)[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            // 世の中の「Shift_JIS」は、Windows の拡張（CP932）を含むことが多い
            let cf = ["shift_jis", "shift-jis", "sjis", "x-sjis"].contains(name.lowercased()) ? CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
                : CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId, let s = String(data: d, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) { return s }
        }
        return String(decoding: d, as: UTF8.self)
    }

    /// ページの、読める文
    static func page(_ url: URL) async throws -> String {
        let (d, type) = try await get(url)
        let body = decode(d, type)
        let text = type.contains("html") || body.prefix(500).lowercased().contains("<html") ? text(fromHTML: body) : body
        return String(text.prefix(20_000))
    }

    /// API からの頼みに答える。アプリの中の道具と同じ設定（切ってあれば断る）・同じ住所の検査を使う
    public static func answer(_ r: WebRequest, _ cfg: AppConfig.Web) async throws -> JSON {
        guard cfg.enabled else { throw APIError(403, "web access is turned off in lisorizon settings", code: APIError.webDisabled) }
        do {
            switch r {
            case .search(let q):
                return .object(["results": .array(try await search(q, cfg).map { .object(["title": .string($0.title), "url": .string($0.url), "snippet": .string($0.snippet)]) })])
            case .fetch(let s):
                guard let url = URL(string: s) else { throw APIError(400, "url must be an http(s) address") }
                guard isPublic(url) else { throw APIError(400, "only public http(s) addresses can be opened") }
                return .object(["url": .string(s), "text": .string(try await page(url))])
            }
        } catch let e as ToolError { throw APIError(502, e.message) } catch is URLError { throw APIError(502, "the site could not be reached") }
    }
}

public struct WebSearchTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "web_search", description: "Search the web. Returns titles, addresses and short snippets. Use web_fetch to read a page.",
                               parameters: .object(["type": .string("object"),
                                                    "properties": .object(["query": .object(["type": .string("string"), "description": .string("What to search for.")])]),
                                                    "required": .array([.string("query")])]), risk: .network)
    public func summary(_ a: JSON) -> String { AgentRunner.say("Web で調べる", "Search the web") + "：" + (a["query"]?.string ?? "") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let q = a["query"]?.string, !q.isEmpty else { throw ToolError("query is required.") }
        let hits = try await Web.search(q, ctx.config.web)
        guard !hits.isEmpty else { return ToolOutput("No results.") }
        return ToolOutput(hits.enumerated().map { "\($0 + 1). \($1.title)\n   \($1.url)\n   \($1.snippet)" }.joined(separator: "\n"))
    }
}

public struct WebFetchTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "web_fetch", description: "Read a public web page and return its text.",
                               parameters: .object(["type": .string("object"),
                                                    "properties": .object(["url": .object(["type": .string("string"), "description": .string("The http(s) address.")])]),
                                                    "required": .array([.string("url")])]), risk: .network)
    public func summary(_ a: JSON) -> String { AgentRunner.say("Web のページを読む", "Read a web page") + "：" + (a["url"]?.string ?? "") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let s = a["url"]?.string, let url = URL(string: s) else { throw ToolError("url is required.") }
        return ToolOutput(try await Web.page(url))
    }
}
