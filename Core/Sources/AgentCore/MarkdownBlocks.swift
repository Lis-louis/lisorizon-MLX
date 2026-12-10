import Foundation

/// 返事の Markdown を、画面で描き分ける塊に分ける（文・見出し・コード・表・区切り線）。
/// 文の中の太字やリンクは、画面の側で 1 行ずつ読む
public enum MarkdownBlock: Equatable, Sendable {
    case text(String)
    case heading(level: Int, text: String)
    /// 書きかけ（閉じる ``` がまだ来ていない）も、コードとして出す
    case code(language: String, code: String)
    /// 1 行目が見出しの行
    case table([[String]])
    case rule

    public static func parse(_ s: String) -> [MarkdownBlock] {
        let lines = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [MarkdownBlock] = []
        var para: [String] = []
        func flush() {
            while para.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { para.removeLast() }
            while para.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { para.removeFirst() }
            if !para.isEmpty { out.append(.text(para.joined(separator: "\n"))) }
            para = []
        }
        var i = 0
        while i < lines.count {
            let line = lines[i], t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                let fence = String(t.prefix(3))
                let lang = t.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { code.append(lines[i]); i += 1 }
                out.append(.code(language: lang, code: code.joined(separator: "\n")))
                i += 1
                continue
            }
            if t.hasPrefix("|"), i + 1 < lines.count, isSeparator(lines[i + 1]) {
                flush()
                var rows = [cells(t)]
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(lines[i])); i += 1 }
                let width = rows.map(\.count).max() ?? 0
                out.append(.table(rows.map { $0 + Array(repeating: "", count: width - $0.count) }))
                continue
            }
            if let h = heading(t) { flush(); out.append(h); i += 1; continue }
            if t.count >= 3, Set(t.replacingOccurrences(of: " ", with: "")).count == 1, let c = t.first, "-*_".contains(c),
               t.replacingOccurrences(of: " ", with: "").count >= 3 {
                // 「---」は、文のすぐ下なら見出しの下線にもなるが、ここでは区切り線として扱う
                flush(); out.append(.rule); i += 1; continue
            }
            if t.isEmpty, !para.isEmpty, para.last?.trimmingCharacters(in: .whitespaces).isEmpty == false { flush(); i += 1; continue }
            para.append(line)
            i += 1
        }
        flush()
        return out
    }

    static func heading(_ t: String) -> MarkdownBlock? {
        let hashes = t.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), t.count > hashes, t[t.index(t.startIndex, offsetBy: hashes)] == " " else { return nil }
        return .heading(level: hashes, text: t.dropFirst(hashes).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces))
    }

    static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix("-") else { return false }
        let parts = cells(t)
        return !parts.isEmpty && parts.allSatisfy { p in
            let x = p.trimmingCharacters(in: .whitespaces)
            return x.count >= 1 && x.allSatisfy { "-:".contains($0) } && x.contains("-")
        }
    }

    /// 「| a | b |」を [a, b] に（\| は文字の | として扱う）
    static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        var out: [String] = [], cur = "", escaped = false
        for ch in t {
            if escaped { cur.append(ch); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "|" { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; continue }
            cur.append(ch)
        }
        if escaped { cur.append("\\") }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }
}
