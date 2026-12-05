import AgentCore
@preconcurrency import EventKit
import Foundation
import ServerCore

/// アプリだけの道具（カレンダー・リマインダー）。macOS の許可がいる
enum AppTools {
    static let all: [any AgentTool] = [CalendarEventsTool(), CalendarAddTool(), RemindersListTool(), RemindersAddTool()]
    /// EKEventStore はどの列からも使える（Apple の説明による）
    nonisolated(unsafe) static let store = EKEventStore()

    static func access(_ type: EKEntityType) async throws {
        let ok = try await type == .event ? store.requestFullAccessToEvents() : store.requestFullAccessToReminders()
        guard ok else {
            throw ToolError(type == .event
                ? "No access to Calendar. The user can allow it in System Settings → Privacy & Security → Calendars."
                : "No access to Reminders. The user can allow it in System Settings → Privacy & Security → Reminders.")
        }
    }

    /// "2026-12-05" や "2026-12-05 14:30" を読む
    static func date(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        for f in ["yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = .current; d.dateFormat = f
            if let v = d.date(from: s) { return v }
        }
        return nil
    }
    static func show(_ d: Date, allDay: Bool = false) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = allDay ? "yyyy-MM-dd EEE" : "yyyy-MM-dd EEE HH:mm"
        return f.string(from: d)
    }
    static func schema(_ props: [String: (String, String)], required: [String]) -> JSON {
        .object(["type": .string("object"),
                 "properties": .object(props.mapValues { .object(["type": .string($0.0), "description": .string($0.1)]) }),
                 "required": .array(required.map { .string($0) })])
    }
}

struct CalendarEventsTool: AgentTool {
    let spec = ToolSpec(name: "calendar_events", description: "List calendar events between two dates (default: today and the next 7 days).",
                        parameters: AppTools.schema(["from": ("string", "Start date, YYYY-MM-DD."), "to": ("string", "End date, YYYY-MM-DD (inclusive).")], required: []),
                        risk: .personal)
    func summary(_ a: JSON) -> String { L("カレンダーを見る", "Read the calendar") + "：\(a["from"]?.string ?? L("今日", "today"))〜\(a["to"]?.string ?? "")" }
    func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        try await AppTools.access(.event)
        let cal = Calendar.current
        let from = AppTools.date(a["from"]?.string).map { cal.startOfDay(for: $0) } ?? cal.startOfDay(for: Date())
        let toDay = AppTools.date(a["to"]?.string) ?? cal.date(byAdding: .day, value: 7, to: from)!
        let to = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: toDay))!
        guard to > from, to.timeIntervalSince(from) <= 400 * 86400 else { throw ToolError("Use a range of up to about a year.") }
        let events = AppTools.store.events(matching: AppTools.store.predicateForEvents(withStart: from, end: to, calendars: nil))
            .sorted { $0.startDate < $1.startDate }.prefix(200)
        guard !events.isEmpty else { return ToolOutput("No events.") }
        return ToolOutput(events.map { e in
            var line = e.isAllDay ? "\(AppTools.show(e.startDate, allDay: true)) (all day)" : "\(AppTools.show(e.startDate))–\(AppTools.show(e.endDate).suffix(5))"
            line += "  \(e.title ?? "")"
            if let l = e.location, !l.isEmpty { line += " @ \(l)" }
            line += "  [\(e.calendar.title)]"
            return line
        }.joined(separator: "\n"))
    }
}

struct CalendarAddTool: AgentTool {
    let spec = ToolSpec(name: "calendar_add", description: "Add an event to the default calendar.",
                        parameters: AppTools.schema(["title": ("string", "Event title."), "start": ("string", "Start, YYYY-MM-DD HH:mm (or YYYY-MM-DD for all day)."),
                                                     "end": ("string", "End, YYYY-MM-DD HH:mm (default: one hour later)."), "location": ("string", "Place (optional)."),
                                                     "notes": ("string", "Notes (optional).")], required: ["title", "start"]),
                        risk: .write)
    func summary(_ a: JSON) -> String { L("予定を足す", "Add an event") + "：\(a["title"]?.string ?? "")（\(a["start"]?.string ?? "")）" }
    func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let title = a["title"]?.string, !title.isEmpty, let raw = a["start"]?.string, let start = AppTools.date(raw) else {
            throw ToolError("title and start (YYYY-MM-DD HH:mm) are required.")
        }
        try await AppTools.access(.event)
        let e = EKEvent(eventStore: AppTools.store)
        e.title = title
        e.isAllDay = !raw.contains(":")
        e.startDate = start
        e.endDate = AppTools.date(a["end"]?.string) ?? start.addingTimeInterval(e.isAllDay ? 86400 : 3600)
        e.location = a["location"]?.string
        e.notes = a["notes"]?.string
        guard let cal = AppTools.store.defaultCalendarForNewEvents else { throw ToolError("There is no default calendar.") }
        e.calendar = cal
        try AppTools.store.save(e, span: .thisEvent)
        return ToolOutput("Added \"\(title)\" on \(AppTools.show(start, allDay: e.isAllDay)) to \(cal.title).")
    }
}

struct RemindersListTool: AgentTool {
    let spec = ToolSpec(name: "reminders_list", description: "List reminders that are not completed yet.",
                        parameters: AppTools.schema([:], required: []), risk: .personal)
    func summary(_ a: JSON) -> String { L("リマインダーを見る", "Read reminders") }
    func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        try await AppTools.access(.reminder)
        let pred = AppTools.store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let items: [(String, String)] = await withCheckedContinuation { c in
            AppTools.store.fetchReminders(matching: pred) { list in
                c.resume(returning: (list ?? []).prefix(200).map { r in
                    let due = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { " (due \(AppTools.show($0)))" } ?? ""
                    return ("\(r.title ?? "")\(due)", r.calendar.title)
                })
            }
        }
        guard !items.isEmpty else { return ToolOutput("No reminders.") }
        return ToolOutput(items.map { "- \($0.0)  [\($0.1)]" }.joined(separator: "\n"))
    }
}

struct RemindersAddTool: AgentTool {
    let spec = ToolSpec(name: "reminders_add", description: "Add a reminder to the default list.",
                        parameters: AppTools.schema(["title": ("string", "What to remember."), "due": ("string", "Due date, YYYY-MM-DD HH:mm (optional)."),
                                                     "notes": ("string", "Notes (optional).")], required: ["title"]), risk: .write)
    func summary(_ a: JSON) -> String { L("リマインダーを足す", "Add a reminder") + "：\(a["title"]?.string ?? "")" }
    func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let title = a["title"]?.string, !title.isEmpty else { throw ToolError("title is required.") }
        try await AppTools.access(.reminder)
        let r = EKReminder(eventStore: AppTools.store)
        r.title = title
        r.notes = a["notes"]?.string
        if let due = AppTools.date(a["due"]?.string) {
            r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            r.addAlarm(EKAlarm(absoluteDate: due))
        }
        guard let list = AppTools.store.defaultCalendarForNewReminders() else { throw ToolError("There is no default reminders list.") }
        r.calendar = list
        try AppTools.store.save(r, commit: true)
        return ToolOutput("Added the reminder \"\(title)\".")
    }
}
