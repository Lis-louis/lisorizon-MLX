import Foundation
import ServerCore

/// 会話の種類
public enum ConversationMode: String, Codable, Sendable, CaseIterable {
    /// ふだんの会話（対話と日常の処理）
    case chat
    /// 作業モード（作業フォルダのファイルとコマンドを使う）
    case work
}

/// 会話に添えたもの
public struct Attachment: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case text, image }
    public var id = UUID()
    public var name: String
    public var kind: Kind
    /// 文の中身（文・PDF から取り出したもの）
    public var text: String?
    /// 画像の中身（data: URL）
    public var dataURL: String?
    public init(name: String, kind: Kind, text: String? = nil, dataURL: String? = nil) {
        self.name = name; self.kind = kind; self.text = text; self.dataURL = dataURL
    }
}

/// 道具を使った記録
public struct ToolUse: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case done, denied, failed }
    public var status: Status
    /// 人が読む短い説明（「ファイルを読む：notes.txt」など）
    public var summary: String
    /// 書き換えの差分（あれば）
    public var diff: String?
    /// 作った画像のファイル（あれば）
    public var images: [String]?
    public init(status: Status, summary: String, diff: String? = nil, images: [String]? = nil) {
        self.status = status; self.summary = summary; self.diff = diff; self.images = images
    }
}

/// 会話の 1 つの発言
public struct StoredMessage: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    /// user・assistant・tool
    public var role: String
    public var text: String
    public var thinking = ""
    public var toolCalls: [FunctionCall] = []
    public var toolCallID: String?
    public var toolName: String?
    public var toolUse: ToolUse?
    public var attachments: [Attachment] = []
    /// 要約に入れたので、モデルには渡さない
    public var compacted = false
    /// 「/名前」で呼んだスキル（利用者の発言だけ）
    public var skill: SkillUse?
    public var date = Date()

    public init(role: String, text: String, thinking: String = "", toolCalls: [FunctionCall] = [], toolCallID: String? = nil,
                toolName: String? = nil, toolUse: ToolUse? = nil, attachments: [Attachment] = []) {
        self.role = role; self.text = text; self.thinking = thinking; self.toolCalls = toolCalls; self.toolCallID = toolCallID
        self.toolName = toolName; self.toolUse = toolUse; self.attachments = attachments
    }
}

extension FunctionCall: Codable {
    enum CodingKeys: String, CodingKey { case id, name, arguments }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name), arguments: try c.decode(String.self, forKey: .arguments))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(arguments, forKey: .arguments)
    }
}

public struct Conversation: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var title: String
    public var created = Date()
    public var updated = Date()
    public var model: String?
    public var mode: ConversationMode
    /// 作業モードの作業フォルダ
    public var workspace: String?
    /// 道具を使うか（nil なら設定に従う）
    public var tools: Bool?
    /// 許す範囲（nil なら設定に従う）
    public var approval: ApprovalMode?
    /// 縮めた部分の要約
    public var summary: String?
    /// 入っているプロジェクト
    public var project: UUID?
    public var messages: [StoredMessage] = []

    public init(title: String = "", mode: ConversationMode = .chat, model: String? = nil, workspace: String? = nil) {
        self.title = title; self.mode = mode; self.model = model; self.workspace = workspace
    }

    /// Markdown に書き出す（考えた過程は入れない）
    public func markdown() -> String {
        let say = AgentRunner.say
        var s = "# \(title.isEmpty ? say("（無題）", "(Untitled)") : title)\n\n"
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        s += "- \(say("日時", "Date")): \(f.string(from: created))\n"
        if let m = model { s += "- \(say("モデル", "Model")): \(m)\n" }
        if mode == .work { s += "- \(say("作業フォルダ", "Work folder")): \(workspace ?? "")\n" }
        if let sum = summary, !sum.isEmpty {
            s += "\n> \(say("ここより前の会話の要約：", "Summary of earlier messages:"))\n>\n> \(sum.replacingOccurrences(of: "\n", with: "\n> "))\n"
        }
        for m in messages where !m.compacted {
            switch m.role {
            case "user":
                s += "\n---\n\n**\(say("あなた", "You"))**"
                if let k = m.skill { s += " `/\(k.name)`" }
                s += "\n\n"
                for a in m.attachments { s += "📎 \(a.name)\n\n" }
                s += m.text + "\n"
            case "assistant":
                guard !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                s += "\n**lisorizon**\n\n\(m.text)\n"
            case "tool":
                let sum = m.toolUse?.summary ?? m.toolName ?? ""
                let mark: String
                switch m.toolUse?.status ?? .done {
                case .done: mark = "✓"
                case .denied: mark = say("（断った）", "(denied)")
                case .failed: mark = say("（失敗）", "(failed)")
                }
                s += "\n> 🔧 \(sum) \(mark)\n"
            default: break
            }
        }
        return s
    }

    /// 最初の発言から題を作る
    public static func title(from text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.count > 40 ? String(t.prefix(40)) + "…" : t
    }
}

/// 一覧に出す分
public struct ConversationHeader: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var updated: Date
    public var mode: ConversationMode
    public var project: UUID? = nil
}

/// 会話を 1 つずつ JSON のファイルにして保存する
public final class ConversationStore: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()
    public init(directory: URL = Paths.conversations) { self.directory = directory }

    private func file(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    public func save(_ c: Conversation) throws {
        let data = try Self.encoder.encode(c)
        try lock.withLock { try Paths.writePrivate(data, to: file(c.id)) }
    }
    public func load(_ id: UUID) -> Conversation? {
        lock.withLock { (try? Data(contentsOf: file(id))).flatMap { try? Self.decoder.decode(Conversation.self, from: $0) } }
    }
    public func delete(_ id: UUID) { lock.withLock { try? FileManager.default.removeItem(at: file(id)) } }

    /// 新しい順。query があれば、題か中身にそれを含むものだけ
    public func list(query: String = "") -> [ConversationHeader] {
        let files = lock.withLock { (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] }
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [ConversationHeader] = []
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f), let c = try? Self.decoder.decode(Conversation.self, from: d) else { continue }
            if !q.isEmpty, !c.title.localizedCaseInsensitiveContains(q), !c.messages.contains(where: { $0.text.localizedCaseInsensitiveContains(q) }) { continue }
            out.append(ConversationHeader(id: c.id, title: c.title, updated: c.updated, mode: c.mode, project: c.project))
        }
        return out.sorted { $0.updated > $1.updated }
    }

    /// id の頭の数文字からも探す（CLI 用）
    public func find(_ prefix: String) -> Conversation? {
        let p = prefix.lowercased()
        let hits = list().filter { $0.id.uuidString.lowercased().hasPrefix(p) }
        return hits.count == 1 ? load(hits[0].id) : nil
    }
}

/// 覚えておくこと 1 つ
public struct MemoryItem: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var text: String
    public var created = Date()
    public init(text: String) { self.text = text }
}

/// 利用者が許したことだけを覚える
public final class MemoryStore: @unchecked Sendable {
    public let file: URL
    private let lock = NSLock()
    public init(file: URL = Paths.memory) { self.file = file }

    public var items: [MemoryItem] {
        lock.withLock { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([MemoryItem].self, from: $0) } ?? [] }
    }
    public func add(_ text: String) throws {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var all = items
        guard !all.contains(where: { $0.text == t }) else { return }
        all.append(MemoryItem(text: String(t.prefix(500))))
        try write(all)
    }
    public func remove(_ id: UUID) throws { try write(items.filter { $0.id != id }) }
    public func removeAll() throws { try write([]) }
    private func write(_ all: [MemoryItem]) throws {
        let d = try JSONEncoder().encode(all)
        try lock.withLock { try Paths.writePrivate(d, to: file) }
    }
}
