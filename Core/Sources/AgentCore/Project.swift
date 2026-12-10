import Foundation

/// プロジェクト：会話のまとまり。まとまりごとに、AI への指示・資料・モデルを決めておく（Windows 版と同じ形）
public struct Project: Codable, Sendable, Equatable, Identifiable {
    /// 資料として AI に渡す文の長さの上限（文字。すべての資料の合計）
    public static let maxDocs = 40_000

    public var id: UUID
    public var name: String
    /// このプロジェクトの会話で、いつも AI に渡す指示
    public var instructions: String
    /// 資料（文・PDF のファイルの場所）
    public var files: [String]
    /// 使うモデル（読み込んであれば、会話を始めるときに切り替える）
    public var model: String?

    public init(name: String) {
        id = UUID(); self.name = name.trimmingCharacters(in: .whitespaces); instructions = ""; files = []; model = nil
    }

    enum CodingKeys: String, CodingKey { case id, name, instructions, files, model }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
        model = try c.decodeIfPresent(String.self, forKey: .model)
    }

    /// はじめの指示に足す文（指示と資料）
    public func prompt() -> String {
        var s = "\n\nThis conversation belongs to the project “\(name)”."
        let ins = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ins.isEmpty { s += "\nProject instructions:\n\(ins)" }
        var left = Self.maxDocs
        var docs: [String] = []
        for f in files {
            let name = URL(fileURLWithPath: f).lastPathComponent
            if left < 200 { docs.append("[File: \(name)] (left out: the project files are too long)"); continue }
            guard let a = try? Attachments.load(URL(fileURLWithPath: f)) else { docs.append("[File: \(name)] (could not be read)"); continue }
            guard let text = a.text else { continue }
            let cut = String(text.prefix(left))
            left -= cut.count
            docs.append("[File: \(a.name)]\n```\n\(cut)\(cut.count < text.count ? "\n…(cut)" : "")\n```")
        }
        if !docs.isEmpty { s += "\nProject reference files. Use them when they help:\n" + docs.joined(separator: "\n\n") }
        return s
    }
}
