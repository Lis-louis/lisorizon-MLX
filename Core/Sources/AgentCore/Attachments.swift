import Foundation
import ServerCore

/// ファイルを会話に添える形にする
public enum Attachments {
    static let images = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp", "gif": "image/gif"]
    /// 文として添える長さの上限（文字）
    public static let maxText = 200_000

    public static func load(_ url: URL) throws -> Attachment {
        let ext = url.pathExtension.lowercased()
        if let type = images[ext] {
            let d = try Data(contentsOf: url)
            guard d.count <= ChatRequest.maxImageBytes else { throw ToolError(AgentRunner.say("画像が大きすぎます（20 MB まで）。", "The image is too large (up to 20 MB).")) }
            return Attachment(name: url.lastPathComponent, kind: .image, dataURL: "data:\(type);base64,\(d.base64EncodedString())")
        }
        var text = try FileAccess.readText(url)
        if text.count > maxText { text = String(text.prefix(maxText)) + "\n…(truncated)" }
        return Attachment(name: url.lastPathComponent, kind: .text, text: text)
    }
}

/// 作業フォルダの変更を点検してもらう（Codex の /review）
public enum Review {
    public static func message(workspace: URL, focus: String = "") async -> StoredMessage {
        let cmd = "git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo NOT_GIT; exit 0; }; git status --short; echo ---; git diff HEAD --stat; echo ---; git diff HEAD"
        let r = try? await Sandbox.run(cmd, in: workspace, network: false, timeout: 30, maxOutput: 150_000)
        let out = r?.output ?? ""
        let ask = AgentRunner.say("このフォルダの、まだコミットしていない変更を点検してください。不具合・抜け・危ないところを、重い順に、ファイルと行を添えて挙げてください。直す必要がなければ、そう言ってください。",
                                  "Review the uncommitted changes in this folder. List bugs, gaps and risky parts, most serious first, with file and line. If nothing needs fixing, say so.")
        let extra = focus.trimmingCharacters(in: .whitespaces).isEmpty ? "" : "\n" + focus
        if out.hasPrefix("NOT_GIT") || out.isEmpty {
            return StoredMessage(role: "user", text: ask + extra + "\n" + AgentRunner.say("（git の管理下ではないので、必要なファイルを読んで点検してください）", "(This folder is not a git repository; read the relevant files to review.)"))
        }
        if out.trimmingCharacters(in: .whitespacesAndNewlines) == "---\n---" || out.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("---") && !out.contains("diff --git") {
            return StoredMessage(role: "user", text: ask + extra + "\n" + AgentRunner.say("（変更は見つかりませんでした）", "(No changes were found.)"))
        }
        return StoredMessage(role: "user", text: ask + extra, attachments: [Attachment(name: "git diff", kind: .text, text: out)])
    }
}
