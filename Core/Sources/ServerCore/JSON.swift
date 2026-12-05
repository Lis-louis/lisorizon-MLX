import Foundation

/// JSON の値。頼みの中の自由な形（道具の定義・テンプレートへの指定）を、型を保ったまま持ち運ぶ。
public indirect enum JSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    /// JSONSerialization が返した値から作る
    public init(_ value: Any) {
        switch value {
        case let v as [String: Any]: self = .object(v.mapValues { JSON($0) })
        case let v as [Any]: self = .array(v.map { JSON($0) })
        case let v as String: self = .string(v)
        case let v as NSNumber:
            if CFGetTypeID(v) == CFBooleanGetTypeID() { self = .bool(v.boolValue) }
            else if CFNumberIsFloatType(v) { self = .double(v.doubleValue) }
            else { self = .int(v.intValue) }
        default: self = .null
        }
    }

    /// JSON の文から作る。読めなければ nil
    public init?(text: String) {
        guard let v = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else { return nil }
        self.init(v)
    }

    /// JSONSerialization に渡せる値
    public var any: Any {
        switch self {
        case .null: NSNull()
        case .bool(let v): v
        case .int(let v): v
        // 8.8 が 8.8000000000000007 と書かれないよう、短い十進の形で渡す
        case .double(let v): v.isFinite ? NSDecimalNumber(string: "\(v)") : NSNull()
        case .string(let v): v
        case .array(let v): v.map(\.any)
        case .object(let v): v.mapValues(\.any)
        }
    }

    /// 詰めた JSON の文
    public var text: String {
        guard let d = try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed, .sortedKeys]) else { return "null" }
        return String(decoding: d, as: UTF8.self)
    }

    public subscript(key: String) -> JSON? { if case .object(let o) = self { o[key] } else { nil } }
    public var string: String? { if case .string(let s) = self { s } else { nil } }
}
