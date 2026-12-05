import CryptoKit
import Foundation

/// アプリごとの鍵。鍵そのものは保存せず、SHA-256 だけを持つ（作ったときに一度だけ見せる）。
public struct APIKey: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// どのアプリの鍵か（利用者が付ける名前）
    public var name: String
    public var hash: String
    /// 鍵の終わりの 4 文字（見分ける用）
    public var hint: String
    public var priority: Priority
    /// モデルの読み込み・降ろすを頼めるか
    public var canManage: Bool
    public var created: Date

    public init(id: UUID = UUID(), name: String, hash: String, hint: String, priority: Priority = .normal, canManage: Bool = false, created: Date = Date()) {
        self.id = id; self.name = name; self.hash = hash; self.hint = hint; self.priority = priority; self.canManage = canManage; self.created = created
    }

    /// 新しい鍵を作る。secret は利用者に一度だけ見せ、保存しない
    public static func make(name: String, priority: Priority = .normal, canManage: Bool = false) -> (key: APIKey, secret: String) {
        var random = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &random) }
        let secret = "lsk-" + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return (APIKey(name: name, hash: digest(secret), hint: String(secret.suffix(4)), priority: priority, canManage: canManage), secret)
    }

    public static func digest(_ secret: String) -> String {
        SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// 頼んできた相手
public struct Caller: Sendable, Equatable {
    /// 鍵の名前（鍵なしなら nil）
    public var name: String?
    public var priority: Priority
    public var canManage: Bool
    public init(name: String?, priority: Priority, canManage: Bool) { self.name = name; self.priority = priority; self.canManage = canManage }
}

public enum Access {
    /// Authorization の見出しから相手を決める。
    /// - required が false なら、鍵が無くても通す（正しい鍵があれば、その優先度を使う）。
    /// - required が true なら、正しい鍵が要る。
    public static func caller(authorization: String?, keys: [APIKey], required: Bool) throws -> Caller {
        let anonymous = Caller(name: nil, priority: .normal, canManage: !required)
        guard let header = authorization?.trimmingCharacters(in: .whitespaces), !header.isEmpty else {
            if required { throw APIError(401, "an API key is required (Authorization: Bearer <key>)") }
            return anonymous
        }
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else {
            if required { throw APIError(401, "use Authorization: Bearer <key>") }
            return anonymous
        }
        let hash = APIKey.digest(String(parts[1]).trimmingCharacters(in: .whitespaces))
        if let k = keys.first(where: { $0.hash == hash }) { return Caller(name: k.name, priority: k.priority, canManage: k.canManage) }
        // 鍵の要らない設定でも、間違った鍵は断る（設定の誤りに気づけるように）
        throw APIError(401, "the API key is not valid")
    }
}

/// 管理の頼み（読み込む・降ろす）の本文
public struct ManageRequest: Sendable, Equatable {
    public var model: String?
    public init(json data: Data) throws {
        if data.isEmpty { model = nil; return }
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw APIError(400, "body must be a JSON object") }
        if let m = body["model"], !(m is NSNull) {
            guard let s = m as? String, !s.isEmpty else { throw APIError(400, "model must be a model id") }
            model = s
        } else { model = nil }
    }
}
