import Foundation
import ServerCore

/// スキル：SKILL.md（Claude の Agent Skills と同じ形）の手順書。
/// はじめは名前と説明だけを AI に渡し、use_skill の道具で本文を読む。入力欄で「/名前」と打つとはっきり呼べる（Windows 版と同じ）
public struct Skill: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable { case user, workspace }
    /// 本文の長さの上限（バイト）
    public static let maxBody = 32 * 1024
    /// 一覧に載せる説明の長さの上限（文字）
    static let maxDescription = 200
    /// はじめの指示に載せる一覧の長さの上限（文字）
    static let maxList = 2_000
    /// 付属ファイルの一覧に出す数
    static let maxFiles = 50

    public var name: String
    public var description: String
    public var dir: URL
    public var source: Source
    /// スクリプト（.py・.sh など）が入っている
    public var hasScripts: Bool
    public var id: String { name }

    public init(name: String, description: String, dir: URL, source: Source, hasScripts: Bool) {
        self.name = name; self.description = description; self.dir = dir; self.source = source; self.hasScripts = hasScripts
    }

    /// 名前に使える字（英数字・-・_。日本語の名前も許す）
    public static func validName(_ n: String) -> Bool {
        !n.isEmpty && n.count <= 64 && n.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    /// フォルダから読む（SKILL.md が無ければ nil）
    public static func load(_ dir: URL, source: Source) -> Skill? {
        guard let text = try? String(contentsOf: dir.appending(path: "SKILL.md"), encoding: .utf8) else { return nil }
        let (front, body) = splitFront(text)
        let folder = dir.lastPathComponent
        let name = front.flatMap { frontValue($0, "name") }.flatMap { validName($0) ? $0 : nil } ?? folder
        guard validName(name) else { return nil }
        let description = front.flatMap { frontValue($0, "description") }
            ?? body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("#") }
            ?? ""
        return Skill(name: name, description: clip(description.trimmingCharacters(in: .whitespacesAndNewlines), maxDescription),
                     dir: dir, source: source, hasScripts: scripts(in: dir))
    }

    /// SKILL.md の本文（頭を除く）
    public func body() throws -> String {
        let text = try String(contentsOf: dir.appending(path: "SKILL.md"), encoding: .utf8)
        let b = Self.splitFront(text).1.trimmingCharacters(in: .whitespacesAndNewlines)
        guard b.utf8.count > Self.maxBody else { return b }
        var cut = String(decoding: Array(b.utf8.prefix(Self.maxBody)), as: UTF8.self)
        if cut.hasSuffix("\u{FFFD}") { cut.removeLast() }
        return cut + "\n\n[The skill was cut here because it is long.]"
    }

    /// 付属ファイル（SKILL.md のほか。フォルダからの道すじ、/ で区切る）
    public func files() -> [String] {
        var out: [String] = []
        let base = dir.standardizedFileURL.path
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        for case let u as URL in e {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            var rel = u.standardizedFileURL.path
            if rel.hasPrefix(base + "/") { rel = String(rel.dropFirst(base.count + 1)) }
            if rel != "SKILL.md" { out.append(rel) }
            if out.count >= Self.maxFiles { break }
        }
        return out.sorted()
    }

    /// 付属ファイルの場所（スキルのフォルダの外は許さない）
    public func filePath(_ raw: String) throws -> URL {
        let rel = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if rel.isEmpty || rel.split(separator: "/").contains("..") { throw ToolError("The path must be inside the skill folder.") }
        let base = dir.resolvingSymlinksInPath().standardizedFileURL.path
        let real = dir.appending(path: rel).resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.fileExists(atPath: real.path) else { throw ToolError("\(rel) is not in this skill.") }
        guard real.path.hasPrefix(base + "/") else { throw ToolError("The path must be inside the skill folder.") }
        return real
    }

    /// 呼ばれたときにモデルに渡す文
    public func instructions() throws -> String {
        var s = "# Skill: \(name)\n\n\(try body())"
        let f = files()
        if !f.isEmpty { s += "\n\n---\nFiles in this skill (read them with read_skill_file if the steps need them): " + f.joined(separator: ", ") }
        return s
    }

    // MARK: 頭（--- で囲んだところ）を読む

    static func splitFront(_ text: String) -> (String?, String) {
        var t = Substring(text)
        if t.hasPrefix("\u{FEFF}") { t = t.dropFirst() }
        guard t.hasPrefix("---") else { return (nil, String(t)) }
        var lines = t.split(separator: "\n", omittingEmptySubsequences: false).map { $0.hasSuffix("\r") ? $0.dropLast() : $0 }
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return (nil, String(t)) }
        lines.removeFirst()
        guard let end = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return (nil, String(t)) }
        return (lines[..<end].joined(separator: "\n"), lines[(end + 1)...].joined(separator: "\n"))
    }

    /// 頭から 1 つの項目を読む（YAML のうち、よく使う書き方だけ：ふつう・引用符・| と > の複数行）
    static func frontValue(_ front: String, _ key: String) -> String? {
        let lines = front.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (i, line) in lines.enumerated() {
            if line.hasPrefix(" ") || line.hasPrefix("\t") { continue }
            guard let colon = line.firstIndex(of: ":"), line[..<colon].trimmingCharacters(in: .whitespaces) == key else { continue }
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if v.hasPrefix("|") || v.hasPrefix(">") || v.isEmpty {
                let folded = v.hasPrefix(">") || v.isEmpty
                let block = lines[(i + 1)...].prefix { $0.trimmingCharacters(in: .whitespaces).isEmpty || $0.hasPrefix(" ") || $0.hasPrefix("\t") }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                let s = (folded ? block.joined(separator: " ") : block.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
            if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") {
                return String(v.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
            }
            if v.count >= 2, v.hasPrefix("'"), v.hasSuffix("'") { return String(v.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") }
            return v
        }
        return nil
    }

    static func clip(_ s: String, _ n: Int) -> String { s.count <= n ? s : String(s.prefix(n)) + "…" }

    static func scripts(in dir: URL) -> Bool {
        let ext: Set<String> = ["py", "sh", "zsh", "bash", "js", "mjs", "ts", "rb", "pl", "command"]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return false }
        var seen = 0
        for case let u as URL in e {
            seen += 1
            if seen > 500 { return false }
            if ext.contains(u.pathExtension.lowercased()) { return true }
        }
        return false
    }
}

public enum Skills {
    /// 利用者のスキルの置き場所
    public static var userDir: URL { Paths.skills }
    /// 作業フォルダの中のスキルの置き場所（先にあるほうを優先）
    public static func workspaceDirs(_ w: URL) -> [URL] { [w.appending(path: ".lisorizon/skills"), w.appending(path: ".claude/skills")] }

    private static func scan(_ dir: URL, _ source: Skill.Source, into out: inout [Skill]) {
        let dirs = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for d in dirs {
            if let s = Skill.load(d, source: source), !out.contains(where: { $0.name == s.name }) { out.append(s) }
        }
    }

    /// アプリに入っているスキル（名前, SKILL.md）
    static let builtin: [(String, String)] = [("build", buildSkill)]

    /// 入っているスキルを、利用者のスキルの置き場所に 1 回だけ置く
    /// （消されたら、もう置かない。手順書が新しくなったら、まだあるものだけ置きなおす）
    static func installBuiltin(into root: URL = userDir) {
        let fm = FileManager.default
        for (name, text) in builtin {
            let mark = root.appending(path: ".builtin-\(name)")
            let bytes = Array(text.utf8)
            let version = String(UInt64(bytes.count) &* 31 &+ bytes.reduce(UInt64(0)) { $0 &+ UInt64($1) }, radix: 16)
            let old = try? String(contentsOf: mark, encoding: .utf8)
            if old == version { continue }
            let dir = root.appending(path: name), file = dir.appending(path: "SKILL.md")
            if old == nil || fm.fileExists(atPath: file.path) {
                if (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil {
                    try? text.write(to: file, atomically: true, encoding: .utf8)
                }
            }
            try? version.write(to: mark, atomically: true, encoding: .utf8)
        }
    }

    /// 見つかるスキルすべて（作業フォルダのものを先に。同じ名前は先のものを使う）
    public static func scan(workspace: URL?) -> [Skill] {
        installBuiltin()
        var out: [Skill] = []
        if let w = workspace { for d in workspaceDirs(w) { scan(d, .workspace, into: &out) } }
        scan(userDir, .user, into: &out)
        return out
    }

    /// 設定でオンになっているもの
    public static func enabled(_ config: AppConfig, workspace: URL?) -> [Skill] {
        scan(workspace: workspace).filter { config.agent.skills[$0.name] ?? true }
    }

    /// はじめの指示に足す一覧
    public static func promptList(_ skills: [Skill]) -> String {
        guard !skills.isEmpty else { return "" }
        var s = "\n\nSkills (step-by-step guides). When a request matches one, call use_skill with its name first, then follow the guide:"
        for k in skills {
            let line = "\n- \(k.name): \(k.description)"
            if s.count + line.count > Skill.maxList { s += "\n- …"; break }
            s += line
        }
        return s
    }

    /// 「/名前 頼み」なら、そのスキルと残りの文を返す
    public static func invoked(_ text: String, _ skills: [Skill]) -> (Skill, String)? {
        let t = text.drop { $0.isWhitespace }
        guard t.hasPrefix("/") else { return nil }
        let rest = t.dropFirst()
        let name = rest.prefix { !$0.isWhitespace }
        let after = rest.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let k = skills.first(where: { $0.name == name }) else { return nil }
        return (k, after)
    }

    /// 発言が「/名前」で始まっていれば、スキルの手順書を添えて、残りの文を発言にする。添えたら true
    public static func attach(_ m: inout StoredMessage, _ skills: [Skill]) throws -> Bool {
        guard let (k, rest) = invoked(m.text, skills) else { return false }
        let instructions = try k.instructions()
        m.text = rest
        m.skill = SkillUse(name: k.name, instructions: instructions)
        return true
    }

    /// フォルダ（SKILL.md を含む）・SKILL.md・.zip から、利用者のスキルとして入れる
    public static func importSkill(_ src: URL) throws -> Skill {
        let fm = FileManager.default
        try fm.createDirectory(at: userDir, withIntermediateDirectories: true)
        let ext = src.pathExtension.lowercased()
        if ext == "zip" || ext == "skill" { return try importZip(src) }
        var isDir: ObjCBool = false
        fm.fileExists(atPath: src.path, isDirectory: &isDir)
        let dir: URL
        if isDir.boolValue { dir = src }
        else {
            guard src.lastPathComponent.lowercased() == "skill.md" else {
                throw ToolError(AgentRunner.say("SKILL.md・スキルのフォルダ・.zip を選んでください。", "Choose a SKILL.md, a skill folder or a .zip."))
            }
            dir = src.deletingLastPathComponent()
        }
        guard let skill = Skill.load(dir, source: .user) else { throw ToolError(AgentRunner.say("SKILL.md が見つかりません。", "No SKILL.md found.")) }
        let target = userDir.appending(path: skill.name)
        if dir.resolvingSymlinksInPath().standardizedFileURL == target.resolvingSymlinksInPath().standardizedFileURL { return skill }
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try copy(dir, to: target, depth: 0)
        guard let s = Skill.load(target, source: .user) else { throw ToolError("copy failed") }
        return s
    }

    private static func copy(_ from: URL, to: URL, depth: Int) throws {
        guard depth <= 8 else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        for u in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]) {
            let v = try u.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if v.isSymbolicLink == true { continue }
            let dest = to.appending(path: u.lastPathComponent)
            if v.isDirectory == true { try copy(u, to: dest, depth: depth + 1) } else { try fm.copyItem(at: u, to: dest) }
        }
    }

    private static func importZip(_ src: URL) throws -> Skill {
        let fm = FileManager.default
        let tmp = userDir.appending(path: ".import-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", src.path, tmp.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ToolError(AgentRunner.say("zip を開けませんでした。", "Could not open the zip.")) }
        // いちばん浅い SKILL.md のフォルダを使う
        var best: URL?
        if let e = fm.enumerator(at: tmp, includingPropertiesForKeys: nil) {
            for case let u as URL in e where u.lastPathComponent == "SKILL.md" && !u.path.contains("/__MACOSX/") {
                if best == nil || u.pathComponents.count < best!.pathComponents.count { best = u }
            }
        }
        guard let skillFile = best else { throw ToolError(AgentRunner.say("zip の中に SKILL.md が見つかりません。", "No SKILL.md in the zip.")) }
        let dir = skillFile.deletingLastPathComponent()
        guard let loaded = Skill.load(dir, source: .user) else { throw ToolError(AgentRunner.say("SKILL.md が読めません。", "Could not read SKILL.md.")) }
        // 名前が決まらない（フォルダ名が一時の名前）ときは zip の名前を使う
        var name = loaded.name
        if name.hasPrefix(".import-") || !Skill.validName(name) {
            name = src.deletingPathExtension().lastPathComponent
            guard Skill.validName(name) else { throw ToolError("bad name") }
        }
        let target = userDir.appending(path: name)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try copy(dir, to: target, depth: 0)
        guard let s = Skill.load(target, source: .user) else { throw ToolError("import failed") }
        return s
    }

    /// 利用者のスキルを消す
    public static func delete(_ name: String) throws {
        guard Skill.validName(name), let s = scan(workspace: nil).first(where: { $0.name == name }) else { throw ToolError("not found") }
        try FileManager.default.removeItem(at: s.dir)
    }

    /// 新しいスキルのひな形を作る
    public static func create(name: String, description: String, body: String) throws -> Skill {
        guard Skill.validName(name) else { throw ToolError(AgentRunner.say("名前には英数字・-・_ だけを使えます。", "Use only letters, digits, - and _ in the name.")) }
        let dir = userDir.appending(path: name)
        guard !FileManager.default.fileExists(atPath: dir.path) else { throw ToolError(AgentRunner.say("同じ名前のスキルがあります。", "A skill with that name exists.")) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let desc = description.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let quoted = "\"" + desc.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        let text = "---\nname: \(name)\ndescription: \(quoted)\n---\n\n\(body.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        try Data(text.utf8).write(to: dir.appending(path: "SKILL.md"), options: .atomic)
        guard let s = Skill.load(dir, source: .user) else { throw ToolError("create failed") }
        return s
    }
}

/// 発言で呼んだスキル。呼んだときの手順書を残す（あとでスキルが変わっても会話は同じに読める）
public struct SkillUse: Codable, Sendable, Equatable {
    public var name: String
    public var instructions: String
    public init(name: String, instructions: String) { self.name = name; self.instructions = instructions }
}

// MARK: 道具

private func skillSchema(_ props: [(String, String)]) -> JSON {
    .object(["type": .string("object"),
             "properties": .object(Dictionary(uniqueKeysWithValues: props.map { ($0.0, JSON.object(["type": .string("string"), "description": .string($0.1)])) })),
             "required": .array(props.map { .string($0.0) })])
}

private func findSkill(_ ctx: ToolContext, _ raw: String?) throws -> Skill {
    guard let n = raw?.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/")), !n.isEmpty else { throw ToolError("name is required.") }
    guard let k = ctx.skills.first(where: { $0.name == n || $0.name.caseInsensitiveCompare(n) == .orderedSame }) else {
        throw ToolError("There is no skill named \(n). Skills: " + ctx.skills.map(\.name).joined(separator: ", "))
    }
    return k
}

public struct UseSkillTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "use_skill", description: "Read a skill (a step-by-step guide from the list in your instructions). Call it before doing a task that matches the skill, then follow the guide.",
                               parameters: skillSchema([("name", "The skill's name.")]), risk: .read)
    public func summary(_ a: JSON) -> String { AgentRunner.say("スキルを使う", "Use skill") + "：" + (a["name"]?.string ?? "") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let k = try findSkill(ctx, a["name"]?.string)
        var text = try k.instructions()
        if k.hasScripts {
            text += ctx.mode == .work
                ? "\n\nThis skill's folder is \(k.dir.path). You may run its scripts with run_command using full paths."
                : "\n\nScripts in this skill can run only in work mode. Here, do the steps yourself without running them."
        }
        return ToolOutput(text)
    }
}

public struct ReadSkillFileTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "read_skill_file", description: "Read a file that comes with a skill (a template, reference or example listed by use_skill).",
                               parameters: skillSchema([("name", "The skill's name."), ("path", "The file, as use_skill listed it.")]), risk: .read)
    public func summary(_ a: JSON) -> String { AgentRunner.say("スキルのファイルを読む", "Read skill file") + "：\(a["name"]?.string ?? "") / \(a["path"]?.string ?? "")" }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let k = try findSkill(ctx, a["name"]?.string)
        guard let rel = a["path"]?.string else { throw ToolError("path is required.") }
        let p = try k.filePath(rel)
        var text = try FileAccess.readText(p)
        if text.count > 100_000 { text = String(text.prefix(100_000)) + "\n…(truncated)" }
        // 作業モードでスクリプトを動かすときのために、本当の場所を知らせる
        if ctx.mode == .work { text = "(Full path: \(p.path))\n" + text }
        return ToolOutput(text)
    }
}

/// 最初から入るスキル：作るものを最後まで仕上げる手順（Windows 版 builtin_skills/build.md の Mac 版）
let buildSkill = """
---
name: build
description: Guide for making a program, app, game or set of files from start to finish (作る・完成まで). Read it with use_skill when the user asks to create or build something in the work folder.
---
# Build it to the end

Do every step yourself with tools. Never paste code into the reply instead of saving it.

1. Plan: call update_plan with 3-6 short steps.
2. Folder: if the user named a folder (for example "make a folder X and put it inside"), call make_folder for it. Put all files inside it.
3. Write: call write_file with the WHOLE file (path relative to the work folder, e.g. "X/main.py"). One file per call.
4. Check: call run_command to run or test it.
   - Python: `python3 X/main.py`. If the program waits for keyboard input, test it by piping input, e.g. `printf '1\\nno\\n' | python3 X/main.py`, or run `python3 -m py_compile X/main.py`.
   - Read the output. If there is an error, fix the file with edit_file or write_file, then run it again.
5. After each step, call update_plan to mark it done.
6. Do not stop to ask "shall I continue?". Keep going until it runs without errors.
7. Finish with a short reply: the files you made, how to run it, and what you checked.

"""
