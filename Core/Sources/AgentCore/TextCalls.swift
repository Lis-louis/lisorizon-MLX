import Foundation
import ServerCore

/// 小さいモデルは、道具を正しく呼ばずに、文の中に JSON や `名前(引数)` を書いてしまうことがある。
/// その書き方から道具の呼び出しを拾う（本物の呼び出しが 1 つもなかったときだけ使う）。Windows 版 textcalls.rs と同じ
public enum TextCalls {
    /// 文から道具の呼び出しを拾う
    public static func salvage(_ text: String, tools: [ToolSpec]) -> [FunctionCall] {
        var out: [FunctionCall] = []
        for (before, body) in blocks(text) {
            if let c = fromBlock(before, body, tools) { out.append(c) }
        }
        if out.isEmpty { out = pythonCalls(text, tools) }
        for i in out.indices { out[i].id = "text_call_\(i)" }
        return out
    }

    /// 逆引用符 3 つで囲まれたところと、<tool_call>…</tool_call>。(その前の文, 中身)
    static func blocks(_ text: String) -> [(String, String)] {
        var out: [(String, String)] = []
        func before(_ i: String.Index) -> String {
            String(text[(text.index(i, offsetBy: -300, limitedBy: text.startIndex) ?? text.startIndex)..<i])
        }
        func wanted(_ lang: String) -> Bool { lang.isEmpty || lang.contains("json") || lang.contains("tool") }
        var rest = text.startIndex
        while let open = text.range(of: "```", range: rest..<text.endIndex) {
            guard let nl = text.range(of: "\n", range: open.upperBound..<text.endIndex) else { break }
            let lang = text[open.upperBound..<nl.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
            guard let close = text.range(of: "```", range: nl.upperBound..<text.endIndex) else {
                // 閉じていない（返事が途中で終わった）ときも、中身を見る
                if wanted(lang) { out.append((before(open.lowerBound), String(text[nl.upperBound...]))) }
                break
            }
            if wanted(lang) { out.append((before(open.lowerBound), String(text[nl.upperBound..<close.lowerBound]))) }
            rest = close.upperBound
        }
        rest = text.startIndex
        while let open = text.range(of: "<tool_call>", range: rest..<text.endIndex) {
            let close = text.range(of: "</tool_call>", range: open.upperBound..<text.endIndex)
            out.append((before(open.lowerBound), String(text[open.upperBound..<(close?.lowerBound ?? text.endIndex)])))
            rest = close?.upperBound ?? text.endIndex
        }
        return out
    }

    static func fromBlock(_ before: String, _ body: String, _ tools: [ToolSpec]) -> FunctionCall? {
        guard let v = lenient(body.trimmingCharacters(in: .whitespacesAndNewlines)), case .object(let o) = v else { return nil }
        let known = { (n: String) in tools.contains { $0.name == n } }
        // {"tool_name": "x", "parameters": {...}} などの形
        for key in ["tool_name", "name", "tool", "function", "action"] {
            switch o[key] {
            case .string(let name)? where known(name):
                let args = ["parameters", "arguments", "args", "input", "action_input"].lazy.compactMap { o[$0] }.first
                    ?? .object(o.filter { $0.key != key })
                return call(name, args)
            case .object(let f)?:
                if case .string(let name)? = f["name"], known(name) {
                    return call(name, f["arguments"] ?? f["parameters"] ?? .object([:]))
                }
            default: continue
            }
        }
        // 引数だけが書いてある：キーの合う道具を探す（前の文に名前があればそれ）
        let matching = tools.filter { fits($0, o) }
        if let t = matching.first(where: { before.contains($0.name) }) { return call(t.name, v) }
        if matching.count == 1 { return call(matching[0].name, v) }
        return nil
    }

    static func call(_ name: String, _ args: JSON) -> FunctionCall {
        if case .string(let s) = args { return FunctionCall(id: "", name: name, arguments: s) }
        return FunctionCall(id: "", name: name, arguments: args.text)
    }

    /// 引数のキーが、道具の決まり（必ず要るものがそろい、知らないキーがない）に合う
    static func fits(_ t: ToolSpec, _ o: [String: JSON]) -> Bool {
        guard case .object(let props)? = t.parameters["properties"], !o.isEmpty, !props.isEmpty else { return false }
        var required: [String] = []
        if case .array(let r)? = t.parameters["required"] { required = r.compactMap(\.string) }
        return required.allSatisfy { o[$0] != nil } && o.keys.allSatisfy { props[$0] != nil }
    }

    /// JSON を、ゆるく読む（文字列の中のそのままの改行やタブを許す。後ろの余計な字も許す）
    static func lenient(_ s: String) -> JSON? {
        if let v = JSON(text: s), isContainer(v) { return v }
        var fixed = "", inStr = false, esc = false
        for c in s {
            if inStr {
                if esc { esc = false; fixed.append(c); continue }
                switch c {
                case "\\": esc = true; fixed.append(c)
                case "\"": inStr = false; fixed.append(c)
                case "\n", "\r\n": fixed += "\\n"
                case "\r": break
                case "\t": fixed += "\\t"
                default: fixed.append(c)
                }
            } else {
                if c == "\"" { inStr = true }
                fixed.append(c)
            }
        }
        if let v = JSON(text: fixed), isContainer(v) { return v }
        // 最初の { から、釣り合う } まで
        let chars = Array(fixed)
        guard let start = chars.firstIndex(of: "{"), let end = matching(chars, from: start) else { return nil }
        return JSON(text: String(chars[start...end]))
    }

    private static func isContainer(_ v: JSON) -> Bool {
        switch v { case .object, .array: true; default: false }
    }

    /// chars[from] の括弧に釣り合う閉じ括弧の位置
    static func matching(_ chars: [Character], from: Int) -> Int? {
        let pairs: [Character: Character] = ["{": "}", "(": ")", "[": "]"]
        guard from < chars.count, let close = pairs[chars[from]] else { return nil }
        var depth = 0, inStr: Character? = nil, esc = false
        for i in from..<chars.count {
            let c = chars[i]
            if let q = inStr {
                if esc { esc = false } else if c == "\\" { esc = true } else if c == q { inStr = nil }
                continue
            }
            switch c {
            case "\"", "'": inStr = c
            case "{", "[", "(": depth += 1
            case "}", "]", ")":
                depth -= 1
                if depth == 0 { return c == close ? i : nil }
            default: break
            }
        }
        return nil
    }

    /// `update_plan(steps=[...])` や `write_file({"path": ...})` のような書き方
    static func pythonCalls(_ text: String, _ tools: [ToolSpec]) -> [FunctionCall] {
        let chars = Array(text)
        var out: [FunctionCall] = []
        for t in tools {
            let pat = Array(t.name + "(")
            var i = 0
            while i + pat.count <= chars.count {
                guard Array(chars[i..<(i + pat.count)]) == pat else { i += 1; continue }
                let open = i + pat.count - 1
                let prev = i > 0 ? chars[i - 1] : nil
                i += pat.count
                // 名前の途中でないこと
                if let p = prev, p.isLetter || p.isNumber || p == "_" { continue }
                guard let end = matching(chars, from: open) else { continue }
                let inner = String(chars[(open + 1)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                let args = inner.hasPrefix("{") ? lenient(inner) : kwargs(inner)
                if let a = args, case .object = a { out.append(call(t.name, a)) }
            }
        }
        return out
    }

    /// key=value, key2=value2 を JSON に（値は Python の書き方でもよい）
    static func kwargs(_ s: String) -> JSON? {
        var m: [String: JSON] = [:]
        var rest = Array(s.trimmingCharacters(in: .whitespacesAndNewlines))
        func trimLead() { while let f = rest.first, f == "," || f.isWhitespace { rest.removeFirst() } }
        while !rest.isEmpty {
            guard let eq = rest.firstIndex(of: "=") else { return nil }
            let key = String(rest[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
            var vs = Array(rest[(eq + 1)...])
            while let f = vs.first, f.isWhitespace { vs.removeFirst() }
            let len = valueLength(vs)
            guard let v = pyValue(String(vs[..<len]).trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            m[key] = v
            rest = Array(vs[len...])
            trimLead()
        }
        return m.isEmpty ? nil : .object(m)
    }

    /// 値の終わり：釣り合う括弧か、次の最上位のカンマ
    static func valueLength(_ s: [Character]) -> Int {
        if let e = matching(s, from: 0) { return e + 1 }
        var inStr: Character? = nil, esc = false
        for (i, c) in s.enumerated() {
            if let q = inStr {
                if esc { esc = false } else if c == "\\" { esc = true } else if c == q { inStr = nil }
                continue
            }
            if c == "\"" || c == "'" { inStr = c } else if c == "," { return i }
        }
        return s.count
    }

    /// Python の値（'文字列'、True、None など）を JSON にする
    static func pyValue(_ s: String) -> JSON? {
        if let v = lenient(s) ?? JSON(text: s) { return v }
        let chars = Array(s)
        var j = "", inStr: Character? = nil, esc = false, i = 0
        while i < chars.count {
            let c = chars[i]
            if let q = inStr {
                if esc {
                    esc = false
                    if c == "'" { j.removeLast() }
                    j.append(c)
                } else if c == "\\" { esc = true; j.append(c) }
                else if c == q { inStr = nil; j += "\"" }
                else if c == "\"" { j += "\\\"" }
                else if c == "\n" { j += "\\n" }
                else { j.append(c) }
            } else if c == "'" || c == "\"" {
                inStr = c; j += "\""
            } else {
                let word = String(chars[i...].prefix { $0.isLetter })
                switch word {
                case "True": j += "true"; i += 4; continue
                case "False": j += "false"; i += 5; continue
                case "None": j += "null"; i += 4; continue
                default: j.append(c)
                }
            }
            i += 1
        }
        return JSON(text: j)
    }
}
