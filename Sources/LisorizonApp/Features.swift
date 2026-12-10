import AgentCore
import AppKit
import Foundation
import ServerCore
import UniformTypeIdentifiers
import UserNotifications

// Windows 版 0.1.10 から移した機能の、画面の側（スキル・書き直し・チェックポイント・プロジェクト・書き出し・定期実行）

extension AppState {
    // MARK: スキル

    /// スキルを探し直す（利用者のものと、いまの作業フォルダのもの）
    func refreshSkills() {
        let w = current.mode == .work ? current.workspace.map { URL(fileURLWithPath: $0) } : nil
        skills = Skills.scan(workspace: w)
    }

    func setSkill(_ name: String, on: Bool) {
        if on { config.agent.skills[name] = nil } else { config.agent.skills[name] = false }
    }

    func importSkill(_ url: URL) {
        do { _ = try Skills.importSkill(url) } catch { self.error = L("スキルを入れられませんでした：", "Could not add the skill: ") + "\(error)" }
        refreshSkills()
    }

    func createSkill(name: String, description: String, body: String) -> Bool {
        do { _ = try Skills.create(name: name.trimmingCharacters(in: .whitespaces), description: description, body: body) }
        catch { self.error = "\(error)"; return false }
        refreshSkills()
        return true
    }

    func deleteSkill(_ name: String) {
        do { try Skills.delete(name); config.agent.skills[name] = nil } catch { self.error = L("消せませんでした：", "Could not delete: ") + "\(error)" }
        refreshSkills()
    }

    // MARK: 書き直す・もう一度・ファイルを戻す

    /// 利用者の発言 id から後ろを消し、その頼みからやり直す。
    /// - text: 書き直した文（nil なら同じ頼みをもう一度）
    /// - restore: その頼みから後に道具で変えたファイルも戻す
    func rewind(_ id: UUID, text: String?, restore: Bool) {
        guard !generating, let i = current.messages.firstIndex(where: { $0.id == id && $0.role == "user" && !$0.compacted }) else { return }
        let conv = current.id
        let turns = current.messages[i...].filter { $0.role == "user" }.map(\.id)
        if restore {
            let r = Checkpoints.restore(conv, turns: turns)
            if !r.failed.isEmpty { error = L("戻せなかったファイルがあります：\n", "Some files could not be restored:\n") + r.failed.joined(separator: "\n") }
        } else {
            Checkpoints.discard(conv, turns: turns)
        }
        let old = current.messages[i]
        current.messages.removeSubrange(i...)
        usage = nil
        checkpointTurns = Set(Checkpoints.turns(conv))
        var message: StoredMessage?
        if let t = text?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if !t.isEmpty || !old.attachments.isEmpty {
                var m = StoredMessage(role: "user", text: t, attachments: old.attachments)
                do { if try !Skills.attach(&m, toolContext(current).skills) { m.skill = old.skill } } catch { self.error = "\(error)" }
                message = m
            }
        } else {
            var m = old
            m.id = UUID(); m.date = Date()
            message = m
        }
        save(current)
        if let m = message { run(m) }
    }

    /// 会話はそのままで、利用者の発言 id の頼みより前の状態にファイルを戻す
    func restoreFiles(_ id: UUID) {
        guard !generating, let i = current.messages.firstIndex(where: { $0.id == id && $0.role == "user" }) else { return }
        let conv = current.id
        let turns = current.messages[i...].filter { $0.role == "user" }.map(\.id)
        let r = Checkpoints.restore(conv, turns: turns)
        if !r.failed.isEmpty { error = L("戻せなかったファイルがあります：\n", "Some files could not be restored:\n") + r.failed.joined(separator: "\n") }
        // AI にも分かるよう、会話に書いておく
        let t = Conversation.title(from: current.messages[i].text)
        current.messages.append(StoredMessage(role: "assistant", text: L("（ファイルを「\(t)」の頼みの前の状態に戻しました。変えたファイル・フォルダ：\(r.changed) 件）",
                                                                        "(Files were restored to how they were before the request “\(t)”. Restored: \(r.changed))")))
        checkpointTurns = Set(Checkpoints.turns(conv))
        save(current)
    }

    /// この発言から後に、戻せるファイルの変更があるか
    func hasCheckpoints(from id: UUID) -> Bool {
        guard let i = current.messages.firstIndex(where: { $0.id == id }) else { return false }
        return current.messages[i...].contains { $0.role == "user" && checkpointTurns.contains($0.id) }
    }

    // MARK: プロジェクト

    func project(_ id: UUID?) -> Project? { id.flatMap { id in config.projects.first { $0.id == id } } }

    func addProject(_ name: String) -> UUID? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        let p = Project(name: n)
        config.projects.append(p)
        return p.id
    }

    func updateProject(_ p: Project) { if let i = config.projects.firstIndex(where: { $0.id == p.id }) { config.projects[i] = p } }

    /// プロジェクトを消す（会話は消さず、まとまりから外す）
    func deleteProject(_ id: UUID) {
        config.projects.removeAll { $0.id == id }
        for h in conversations where h.project == id {
            if var c = store.load(h.id) { c.project = nil; try? store.save(c) }
        }
        if current.project == id { current.project = nil }
        reloadList()
    }

    /// 会話をプロジェクトに入れる・外す
    func move(_ id: UUID, to project: UUID?) {
        if current.id == id { current.project = project; save(current) }
        else if var c = store.load(id) { c.project = project; try? store.save(c); reloadList() }
    }

    // MARK: 書き出し

    func exportMarkdown() {
        guard !current.messages.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let name = current.title.isEmpty ? "conversation" : current.title
        panel.nameFieldStringValue = String(name.map { "/:\\".contains($0) ? "-" : $0 }.prefix(80)) + ".md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(current.markdown().utf8).write(to: url, options: .atomic) }
        catch { self.error = L("書き出せませんでした：", "Could not export: ") + error.localizedDescription }
    }

    func copyMarkdown() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(current.markdown(), forType: .string)
    }

    // MARK: 定期実行

    private static let runsKey = "scheduleRuns"

    /// 時刻になった定期実行を始める（20 秒ごとに呼ぶ）
    func checkSchedules() {
        guard !config.schedules.isEmpty else { return }
        let d = UserDefaults.standard
        var runs = (d.dictionary(forKey: Self.runsKey) as? [String: String]) ?? [:]
        let now = Date(), today = Schedule.day(now)
        let due = config.schedules.filter { $0.due(now: now, lastDay: runs[$0.id.uuidString]) }
        guard !due.isEmpty else { return }
        for s in due { runs[s.id.uuidString] = today }
        let ids = Set(config.schedules.map(\.id.uuidString))
        runs = runs.filter { ids.contains($0.key) }
        d.set(runs, forKey: Self.runsKey)
        for s in due { runSchedule(s) }
    }

    /// 今すぐ動かす（設定の「今すぐ試す」）
    func runScheduleNow(_ id: UUID) {
        if let s = config.schedules.first(where: { $0.id == id }) { runSchedule(s) }
    }

    private func runSchedule(_ s: Schedule) {
        scheduleNote[s.id] = L("動いています…", "Running…")
        Task {
            let title: String, body: String
            do {
                let text = try await scheduleJob(s)
                title = "⏰ \(s.name)"; body = String(text.prefix(180))
                scheduleNote[s.id] = L("終わりました", "Done") + " " + Date().formatted(date: .omitted, time: .shortened)
            } catch {
                title = L("⏰ \(s.name) を実行できませんでした", "⏰ \(s.name) could not run")
                body = (error as? APIError)?.message ?? "\(error)"
                scheduleNote[s.id] = body
            }
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body; c.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "schedule-\(s.id)-\(Date().timeIntervalSince1970)", content: c, trigger: nil))
        }
    }

    /// 1 回の実行（新しい会話で。見ている人がいないので、たずねる道具は断る）
    private func scheduleJob(_ s: Schedule) async throws -> String {
        let ready: (String) -> Bool = { m in self.loaded.contains { $0.name == m && !$0.loading } }
        let model = [project(s.project)?.model, chatModel, config.chat.model].compactMap { $0 }.first(where: ready)
        guard let model else { throw ToolError(L("モデルが読み込まれていません。", "No model is loaded.")) }
        var workspace: String?
        if s.mode == .work {
            var isDir: ObjCBool = false
            guard let w = s.workspace, FileManager.default.fileExists(atPath: w, isDirectory: &isDir), isDir.boolValue else {
                throw ToolError(L("作業フォルダが見つかりません。", "The work folder was not found."))
            }
            workspace = w
        }
        var conv = Conversation(mode: s.mode, model: model, workspace: workspace)
        conv.title = "⏰ \(s.name)"
        conv.project = s.project
        let message = StoredMessage(role: "user", text: s.prompt.trimmingCharacters(in: .whitespacesAndNewlines))
        let cfg = config
        var ctx = toolContext(conv)
        ctx.checkpoint = Checkpoints.Recorder(conversation: conv.id, turn: message.id)
        let mcpTools = cfg.agent.tools ? await mcp.tools(for: cfg.agent.mcp) : []
        let tools = cfg.agent.tools ? Toolbox.tools(for: ctx, extra: AppTools.all, mcp: mcpTools) : []
        let runner = AgentRunner(client: client, tools: tools, context: ctx, host: Unattended())
        let done = try await Self.within(30 * 60, runner, message, conv)
        save(done)
        return done.messages.last { $0.role == "assistant" && !$0.text.isEmpty }?.text ?? ""
    }
}

extension AppState {
    /// 時間の上限つきで頼む
    nonisolated static func within(_ seconds: Int, _ runner: AgentRunner, _ message: StoredMessage, _ conv: Conversation) async throws -> Conversation {
        let timeout = L("時間がかかりすぎたので止めました。", "Stopped: it took too long.")
        return try await withThrowingTaskGroup(of: Conversation.self) { g in
            g.addTask { try await runner.send(message, in: conv) }
            g.addTask { try await Task.sleep(for: .seconds(seconds)); throw ToolError(timeout) }
            let r = try await g.next()!
            g.cancelAll()
            return r
        }
    }
}

/// 見ている人がいないので、たずねる道具は断る
final class Unattended: AgentHost, @unchecked Sendable {
    func approve(_ r: ApprovalRequest) async -> ApprovalDecision { .deny }
    func handle(_ e: AgentEvent) async {}
}
