import Foundation
import PDFKit
import ServerCore

/// 道具がファイルに触れてよいかを決める
public enum FileAccess {
    /// 道具に渡された道すじを、許した場所の中の URL にする。外なら失敗
    public static func resolve(_ raw: String?, _ ctx: ToolContext, mustExist: Bool = false) throws -> URL {
        let roots = ctx.roots.map(canonical)
        guard let base = roots.first else {
            throw ToolError(ctx.mode == .work ? "No work folder is set." : "No folders are allowed. Ask the user to add a folder in Settings → Agent.")
        }
        var path = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty || path == "." { path = base.path }
        if path.hasPrefix("~") { path = (path as NSString).expandingTildeInPath }
        let url = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appending(path: path)).standardizedFileURL
        // 在るところまで実体をたどる（リンクで外へ出られないように）
        let real = realPath(url)
        guard roots.contains(where: { inside(real, $0) }) else {
            throw ToolError("\(raw ?? "") is outside the allowed folders (\(roots.map(\.path).joined(separator: ", "))).")
        }
        if mustExist, !FileManager.default.fileExists(atPath: real.path) { throw ToolError("\(raw ?? "") does not exist.") }
        return real
    }

    static func inside(_ url: URL, _ root: URL) -> Bool {
        let u = url.path, r = root.path
        return u == r || u.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// 実体の道すじ（OS の realpath。/var と /private/var のような違いを無くす）
    public static func canonical(_ url: URL) -> URL {
        guard let p = realpath(url.standardizedFileURL.path, nil) else { return url.standardizedFileURL }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    /// 在る親までリンクをたどり、残りをつなぐ
    static func realPath(_ url: URL) -> URL {
        var head = url.standardizedFileURL, tail: [String] = []
        while !FileManager.default.fileExists(atPath: head.path), head.path != "/" {
            tail.insert(head.lastPathComponent, at: 0)
            head = head.deletingLastPathComponent()
        }
        // standardizedFileURL は /private を外すことがあるので、ここでは使わない
        var path = canonical(head).path
        for t in tail { path += (path.hasSuffix("/") ? "" : "/") + t }
        return URL(fileURLWithPath: path)
    }

    /// 見せるための道すじ（許した場所からの相対）
    public static func show(_ url: URL, _ ctx: ToolContext) -> String {
        let url = realPath(url)
        for r in ctx.roots.map(canonical) where inside(url, r) {
            let rel = String(url.path.dropFirst(r.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return rel.isEmpty ? "." : rel
        }
        return url.path
    }

    /// 文として読む。PDF は文を取り出す
    public static func readText(_ url: URL, maxBytes: Int = 4 * 1024 * 1024) throws -> String {
        if url.pathExtension.lowercased() == "pdf" {
            guard let doc = PDFDocument(url: url) else { throw ToolError("Could not open the PDF.") }
            return doc.string ?? ""
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes else { throw ToolError("The file is too large to read (\(size / 1024) KB).") }
        let data = try Data(contentsOf: url)
        guard !data.prefix(8000).contains(0) else { throw ToolError("This looks like a binary file, not text.") }
        return String(decoding: data, as: UTF8.self)
    }
}

/// 2 つの文の違い（同じ頭と終わりを除いた、真ん中の 1 かたまり）
public enum Diff {
    public static func make(_ before: String, _ after: String, path: String, context: Int = 3) -> String {
        let a = before.components(separatedBy: "\n"), b = after.components(separatedBy: "\n")
        if a == b { return "" }
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let from = max(0, head - context)
        let aEnd = a.count - tail, bEnd = b.count - tail
        var out = ["--- \(path)", "+++ \(path)", "@@ -\(from + 1),\(min(a.count, aEnd + context) - from) +\(from + 1),\(min(b.count, bEnd + context) - from) @@"]
        for l in a[from..<head] { out.append(" " + l) }
        for l in a[head..<aEnd] { out.append("-" + l) }
        for l in b[head..<bEnd] { out.append("+" + l) }
        for l in a[aEnd..<min(a.count, aEnd + context)] { out.append(" " + l) }
        let lines = out.count
        if lines > 400 { out = Array(out.prefix(400)) + ["… (\(lines - 400) more lines)"] }
        return out.joined(separator: "\n")
    }
}

private func schema(_ props: [String: (String, String)], required: [String]) -> JSON {
    .object(["type": .string("object"),
             "properties": .object(props.mapValues { .object(["type": .string($0.0), "description": .string($0.1)]) }),
             "required": .array(required.map { .string($0) })])
}
private func str(_ a: JSON, _ k: String) -> String? { a[k]?.string }
private func int(_ a: JSON, _ k: String) -> Int? {
    switch a[k] { case .int(let v): v; case .double(let v): Int(v); case .string(let s): Int(s); default: nil }
}
private func bool(_ a: JSON, _ k: String) -> Bool? {
    switch a[k] { case .bool(let v): v; case .string(let s): s == "true"; default: nil }
}

public struct ListFilesTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "list_files", description: "List files and folders in a folder.",
                               parameters: schema(["path": ("string", "Folder to list. Default: the main folder."),
                                                   "recursive": ("boolean", "Also list subfolders (up to 500 entries).")], required: []), risk: .read)
    public func summary(_ a: JSON) -> String { Self.say("一覧を見る", "List") + "：" + (str(a, "path") ?? ".") }
    static func say(_ j: String, _ e: String) -> String { AgentRunner.say(j, e) }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let dir = try FileAccess.resolve(str(a, "path"), ctx, mustExist: true)
        let fm = FileManager.default
        var out: [String] = []
        if bool(a, "recursive") == true {
            let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let u = e?.nextObject() as? URL, out.count < 500 {
                if ["node_modules", ".build", "build", ".git"].contains(u.lastPathComponent) { e?.skipDescendants() }
                let d = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                out.append(FileAccess.show(u, ctx) + (d ? "/" : ""))
            }
        } else {
            let items = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles])
            for u in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(500) {
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                out.append(v?.isDirectory == true ? u.lastPathComponent + "/" : "\(u.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)))")
            }
        }
        return ToolOutput(out.isEmpty ? "(empty)" : out.joined(separator: "\n"))
    }
}

public struct ReadFileTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "read_file", description: "Read a text or PDF file. Long files can be read in parts with offset and limit (line numbers).",
                               parameters: schema(["path": ("string", "File to read."), "offset": ("integer", "First line (1-based)."),
                                                   "limit": ("integer", "Number of lines (default 400).")], required: ["path"]), risk: .read)
    public func summary(_ a: JSON) -> String { AgentRunner.say("読む", "Read") + "：" + (str(a, "path") ?? "") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let url = try FileAccess.resolve(str(a, "path"), ctx, mustExist: true)
        let lines = try FileAccess.readText(url).components(separatedBy: "\n")
        let start = max(1, int(a, "offset") ?? 1), count = min(max(1, int(a, "limit") ?? 400), 2000)
        guard start <= lines.count else { return ToolOutput("(the file has \(lines.count) lines)") }
        let end = min(lines.count, start - 1 + count)
        var out = (start...end).map { "\($0)\t\(lines[$0 - 1])" }.joined(separator: "\n")
        if end < lines.count { out += "\n…(\(lines.count - end) more lines; use offset \(end + 1))" }
        return ToolOutput(out)
    }
}

public struct SearchFilesTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "search_files", description: "Find files whose name contains a text, or (with content: true) whose contents contain it.",
                               parameters: schema(["query": ("string", "Text to look for (case-insensitive)."), "path": ("string", "Folder to search."),
                                                   "content": ("boolean", "Search inside text files instead of names.")], required: ["query"]), risk: .read)
    public func summary(_ a: JSON) -> String { AgentRunner.say("探す", "Search") + "：" + (str(a, "query") ?? "") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let q = str(a, "query"), !q.isEmpty else { throw ToolError("query is required.") }
        let dir = try FileAccess.resolve(str(a, "path"), ctx, mustExist: true)
        let inside = bool(a, "content") == true
        var hits: [String] = [], seen = 0
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let u = e?.nextObject() as? URL, hits.count < 100, seen < 20_000 {
            try Task.checkCancellation()
            seen += 1
            if ["node_modules", ".build", "build", ".git"].contains(u.lastPathComponent) { e?.skipDescendants(); continue }
            if !inside {
                if u.lastPathComponent.localizedCaseInsensitiveContains(q) { hits.append(FileAccess.show(u, ctx)) }
                continue
            }
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true, (v?.fileSize ?? 0) < 1_000_000, let d = try? Data(contentsOf: u), !d.prefix(4000).contains(0) else { continue }
            for (i, line) in String(decoding: d, as: UTF8.self).components(separatedBy: "\n").enumerated() where line.localizedCaseInsensitiveContains(q) {
                hits.append("\(FileAccess.show(u, ctx)):\(i + 1): \(line.trimmingCharacters(in: .whitespaces).prefix(200))")
                if hits.count >= 100 { break }
            }
        }
        return ToolOutput(hits.isEmpty ? "No matches." : hits.joined(separator: "\n"))
    }
}

public struct WriteFileTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "write_file", description: "Create a file, or replace a whole file, with the given text.",
                               parameters: schema(["path": ("string", "File to write."), "content": ("string", "The full new text.")], required: ["path", "content"]), risk: .write)
    public func summary(_ a: JSON) -> String { AgentRunner.say("書く", "Write") + "：" + (str(a, "path") ?? "") }
    public func preview(_ a: JSON, _ ctx: ToolContext) async -> String? {
        guard let url = try? FileAccess.resolve(str(a, "path"), ctx) else { return nil }
        return Diff.make((try? FileAccess.readText(url)) ?? "", str(a, "content") ?? "", path: FileAccess.show(url, ctx))
    }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let url = try FileAccess.resolve(str(a, "path"), ctx)
        guard let content = str(a, "content") else { throw ToolError("content is required.") }
        let before = (try? FileAccess.readText(url)) ?? ""
        ctx.checkpoint?.beforeWrite(url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .atomic)
        return ToolOutput("Wrote \(FileAccess.show(url, ctx)) (\(content.components(separatedBy: "\n").count) lines).",
                          diff: Diff.make(before, content, path: FileAccess.show(url, ctx)))
    }
}

public struct EditFileTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "edit_file", description: "Change part of a file: replace old_text (must appear exactly once) with new_text.",
                               parameters: schema(["path": ("string", "File to change."), "old_text": ("string", "The exact text to replace."),
                                                   "new_text": ("string", "The text to put in its place.")], required: ["path", "old_text", "new_text"]), risk: .write)
    public func summary(_ a: JSON) -> String { AgentRunner.say("書き換える", "Edit") + "：" + (str(a, "path") ?? "") }
    func apply(_ a: JSON, _ ctx: ToolContext) throws -> (URL, String, String) {
        let url = try FileAccess.resolve(str(a, "path"), ctx, mustExist: true)
        guard let old = str(a, "old_text"), !old.isEmpty, let new = str(a, "new_text") else { throw ToolError("old_text and new_text are required.") }
        let before = try FileAccess.readText(url)
        let n = before.components(separatedBy: old).count - 1
        guard n == 1 else { throw ToolError(n == 0 ? "old_text was not found. Read the file again and copy the text exactly." : "old_text appears \(n) times. Include more surrounding text.") }
        return (url, before, before.replacingOccurrences(of: old, with: new))
    }
    public func preview(_ a: JSON, _ ctx: ToolContext) async -> String? {
        guard let (url, b, c) = try? apply(a, ctx) else { return nil }
        return Diff.make(b, c, path: FileAccess.show(url, ctx))
    }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let (url, before, after) = try apply(a, ctx)
        ctx.checkpoint?.beforeWrite(url)
        try Data(after.utf8).write(to: url, options: .atomic)
        return ToolOutput("Edited \(FileAccess.show(url, ctx)).", diff: Diff.make(before, after, path: FileAccess.show(url, ctx)))
    }
}

public struct MoveFileTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "move_file", description: "Move or rename a file or folder. Missing folders on the way are created. Never overwrites.",
                               parameters: schema(["from": ("string", "What to move."), "to": ("string", "The new path.")], required: ["from", "to"]), risk: .write)
    public func summary(_ a: JSON) -> String { AgentRunner.say("動かす", "Move") + "：\(str(a, "from") ?? "") → \(str(a, "to") ?? "")" }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let from = try FileAccess.resolve(str(a, "from"), ctx, mustExist: true), to = try FileAccess.resolve(str(a, "to"), ctx)
        guard !FileManager.default.fileExists(atPath: to.path) else { throw ToolError("\(str(a, "to") ?? "") already exists.") }
        ctx.checkpoint?.beforeMove(from, to)
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: from, to: to)
        return ToolOutput("Moved \(FileAccess.show(from, ctx)) to \(FileAccess.show(to, ctx)).")
    }
}

public struct MakeFolderTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "make_folder", description: "Create a folder (and any missing parent folders).",
                               parameters: schema(["path": ("string", "Folder to create.")], required: ["path"]), risk: .write)
    public func summary(_ a: JSON) -> String { AgentRunner.say("フォルダを作る", "Make folder") + "：" + (str(a, "path") ?? "") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let url = try FileAccess.resolve(str(a, "path"), ctx)
        ctx.checkpoint?.beforeMakeDir(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return ToolOutput("Created \(FileAccess.show(url, ctx)).")
    }
}
