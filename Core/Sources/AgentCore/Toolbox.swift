import Foundation

/// 会話の種類と設定から、使う道具を選ぶ
public enum Toolbox {
    /// 設定の画面に出す道具（名前・日本語・英語・どの会話で使うか）
    public struct Entry: Sendable, Identifiable {
        public var name: String, ja: String, en: String
        public var modes: Set<ConversationMode>
        public var id: String { name }
    }
    public static let entries: [Entry] = [
        Entry(name: "current_time", ja: "時刻を見る", en: "Check the time", modes: [.chat, .work]),
        Entry(name: "calculate", ja: "計算する", en: "Calculate", modes: [.chat, .work]),
        Entry(name: "list_files", ja: "ファイルの一覧を見る", en: "List files", modes: [.chat, .work]),
        Entry(name: "read_file", ja: "ファイルを読む", en: "Read files", modes: [.chat, .work]),
        Entry(name: "search_files", ja: "ファイルを探す", en: "Search files", modes: [.chat, .work]),
        Entry(name: "write_file", ja: "ファイルを書く", en: "Write files", modes: [.chat, .work]),
        Entry(name: "edit_file", ja: "ファイルを書き換える", en: "Edit files", modes: [.chat, .work]),
        Entry(name: "move_file", ja: "ファイルを動かす・名前を変える", en: "Move and rename files", modes: [.chat, .work]),
        Entry(name: "make_folder", ja: "フォルダを作る", en: "Make folders", modes: [.chat, .work]),
        Entry(name: "run_command", ja: "コマンドを動かす（作業モード）", en: "Run commands (work mode)", modes: [.work]),
        Entry(name: "generate_image", ja: "画像をつくる", en: "Make images", modes: [.chat, .work]),
        Entry(name: "generate_video", ja: "動画をつくる", en: "Make videos", modes: [.chat, .work]),
        Entry(name: "search_library", ja: "資料から探す", en: "Search your documents", modes: [.chat, .work]),
        Entry(name: "web_search", ja: "Web で調べる", en: "Search the web", modes: [.chat, .work]),
        Entry(name: "web_fetch", ja: "Web のページを読む", en: "Read web pages", modes: [.chat, .work]),
        Entry(name: "remember", ja: "覚えておく", en: "Remember things", modes: [.chat]),
        Entry(name: "clipboard_read", ja: "クリップボードを読む", en: "Read the clipboard", modes: [.chat, .work]),
        Entry(name: "clipboard_write", ja: "クリップボードに入れる", en: "Copy to the clipboard", modes: [.chat, .work]),
        Entry(name: "calendar_events", ja: "カレンダーを見る", en: "Read the calendar", modes: [.chat]),
        Entry(name: "calendar_add", ja: "カレンダーに予定を足す", en: "Add calendar events", modes: [.chat]),
        Entry(name: "reminders_list", ja: "リマインダーを見る", en: "Read reminders", modes: [.chat]),
        Entry(name: "reminders_add", ja: "リマインダーを足す", en: "Add reminders", modes: [.chat]),
        Entry(name: "use_skill", ja: "スキルを使う", en: "Use skills", modes: [.chat, .work]),
        Entry(name: "update_plan", ja: "計画を立てて進める（作業モード）", en: "Plan and track steps (work mode)", modes: [.work]),
    ]
    static let fileTools: Set<String> = ["list_files", "read_file", "search_files", "write_file", "edit_file", "move_file", "make_folder"]

    public static func builtIn() -> [any AgentTool] {
        [TimeTool(), CalculateTool(), ListFilesTool(), ReadFileTool(), SearchFilesTool(), WriteFileTool(), EditFileTool(),
         MoveFileTool(), MakeFolderTool(), RunCommandTool(), WebSearchTool(), WebFetchTool(), RememberTool(),
         ClipboardReadTool(), ClipboardWriteTool(), UseSkillTool(), ReadSkillFileTool(), UpdatePlanTool()]
    }

    /// - extra: アプリだけの道具（カレンダーなど）
    /// - mcp: MCP の道具
    public static func tools(for ctx: ToolContext, extra: [any AgentTool] = [], mcp: [any AgentTool] = []) -> [any AgentTool] {
        let cfg = ctx.config
        func on(_ t: any AgentTool) -> Bool {
            let name = t.spec.name
            if let entry = entries.first(where: { $0.name == name }), !entry.modes.contains(ctx.mode) { return false }
            if fileTools.contains(name), ctx.roots.isEmpty { return false }
            if name == "run_command", ctx.mode != .work || ctx.workspace == nil { return false }
            if name.hasPrefix("web_"), !cfg.web.enabled { return false }
            if name == "remember", !cfg.chat.memory || ctx.memory == nil { return false }
            if name == "use_skill" || name == "read_skill_file", ctx.skills.isEmpty { return false }
            if name == "update_plan", ctx.mode != .work { return false }
            // スキルのファイルを読む道具は「スキルを使う」と一緒にオン・オフする
            if name == "read_skill_file" { return cfg.agent.enabled["use_skill"] ?? true }
            return cfg.agent.enabled[name] ?? true
        }
        return (builtIn() + extra).filter(on) + mcp.filter { cfg.agent.enabled[$0.spec.name] ?? true }
    }
}
