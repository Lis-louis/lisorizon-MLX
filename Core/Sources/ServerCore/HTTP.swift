import Foundation

public struct HTTPRequest: Sendable, Equatable {
    public var method: String, path: String
    public var headers: [String: String]
    public var body: Data
    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.headers = headers; self.body = body
    }
}

public enum HTTPParse: Sendable, Equatable { case needMore, done(HTTPRequest), bad(Int, String) }

public enum HTTPParser {
    public static func parse(_ data: Data, maxHead: Int = 64 * 1024, maxBody: Int = 8 * 1024 * 1024) -> HTTPParse {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > maxHead ? .bad(431, "headers too large") : .needMore
        }
        guard data.distance(from: data.startIndex, to: end.lowerBound) <= maxHead else { return .bad(431, "headers too large") }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .bad(400, "invalid request line") }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .bad(400, "invalid header") }
            let name = line[..<colon].lowercased()
            // 同じ大事な見出しが 2 つあると、読み方が分かれて危ない
            if ["host", "content-length", "origin"].contains(name), headers[name] != nil { return .bad(400, "duplicate header") }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .bad(411, "Content-Length is required") }
        var length = 0
        if let text = headers["content-length"] {
            guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(text) else { return .bad(400, "invalid Content-Length") }
            length = n
        }
        guard length <= maxBody else { return .bad(413, "body too large") }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .needMore }
        let path = String(first[1].prefix { $0 != "?" })
        return .done(HTTPRequest(method: String(first[0]), path: path, headers: headers, body: Data(body.prefix(length))))
    }
}

/// ブラウザで開いた悪いサイトから AI を動かされないようにする
public enum RequestGuard {
    public static func rejection(_ r: HTTPRequest, port: UInt16) -> String? {
        let hosts = ["127.0.0.1", "localhost", "[::1]"].flatMap { [$0, "\($0):\(port)"] }
        guard let host = r.headers["host"]?.lowercased(), hosts.contains(host) else { return "host not allowed" }
        if r.headers["origin"] != nil { return "browser origins are not allowed" }
        if let site = r.headers["sec-fetch-site"], site != "none" { return "browser requests are not allowed" }
        if r.method == "POST" {
            let type = r.headers["content-type"]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
            guard type == "application/json" else { return "Content-Type must be application/json" }
        }
        return nil
    }
}
