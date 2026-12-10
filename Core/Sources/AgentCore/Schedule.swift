import Foundation

/// 決まった時刻に AI に頼む（定期実行）。アプリが動いているあいだだけ動く（Windows 版と同じ形）
public struct Schedule: Codable, Sendable, Equatable, Identifiable {
    /// 時刻を過ぎてから、この分までなら動かす（Mac が眠っていた・アプリを開いたのが少し遅れたとき）
    public static let graceMinutes = 60

    public var id: UUID
    public var name: String
    /// AI への頼み
    public var prompt: String
    /// 時刻（"07:30"）
    public var time: String
    /// 曜日（0 が月曜、6 が日曜）。空なら毎日
    public var days: [Int]
    public var mode: ConversationMode
    /// 作業モードの作業フォルダ
    public var workspace: String?
    /// 入れるプロジェクト
    public var project: UUID?
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String, prompt: String, time: String, days: [Int] = [], mode: ConversationMode = .chat,
                workspace: String? = nil, project: UUID? = nil, enabled: Bool = true) {
        self.id = id; self.name = name; self.prompt = prompt; self.time = time; self.days = days; self.mode = mode
        self.workspace = workspace; self.project = project; self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case id, name, prompt, time, days, mode, workspace, project, enabled }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        time = try c.decodeIfPresent(String.self, forKey: .time) ?? ""
        days = try c.decodeIfPresent([Int].self, forKey: .days) ?? []
        mode = (try? c.decodeIfPresent(ConversationMode.self, forKey: .mode)) ?? .chat
        workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
        project = try c.decodeIfPresent(UUID.self, forKey: .project)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    /// 時刻（時・分）。読めなければ nil
    public var at: (hour: Int, minute: Int)? {
        let parts = time.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2, parts[1].count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return (h, m)
    }

    /// いま動かすときか。lastDay は前に動かした日（"yyyy-MM-dd"）
    public func due(now: Date, lastDay: String?, calendar: Calendar = .current) -> Bool {
        guard enabled, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let t = at else { return false }
        if lastDay == Self.day(now, calendar) { return false }
        // 月曜を 0 に（Calendar は日曜が 1）
        let wd = (calendar.component(.weekday, from: now) + 5) % 7
        if !days.isEmpty, !days.contains(wd) { return false }
        guard let start = calendar.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: now) else { return false }
        return now >= start && now < start.addingTimeInterval(Double(Self.graceMinutes) * 60)
    }

    public static func day(_ d: Date, _ calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
