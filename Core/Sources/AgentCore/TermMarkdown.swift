import Foundation

/// 端末に流れてくる返事に色をつける（見出し・コード・太字・箇条書き・数字。Windows 版と同じ決まり）
public struct TermMarkdown: Sendable {
    /// 色をつけるか（false なら文はそのまま。箇条書きの印だけ「•」にする）
    public let color: Bool
    private var lineStart = true
    private var ticks = 0
    private var ticksAtStart = false
    private var fence = false
    private var inline = false
    private var heading = false
    private var stars = 0
    private var bold = false
    /// 行の頭の「-」か「*」（次が空白なら箇条書きの印）
    private var mark: Character?

    public init(color: Bool) { self.color = color }

    // りぞりぞんの鈴の色
    func rgb(_ s: String, _ r: Int, _ g: Int, _ b: Int, bold: Bool = false) -> String {
        color ? "\u{1B}[\(bold ? "1;" : "")38;2;\(r);\(g);\(b)m\(s)\u{1B}[0m" : s
    }
    func accent(_ s: String, bold: Bool = false) -> String { rgb(s, 77, 159, 255, bold: bold) }
    func gold(_ s: String, bold: Bool = false) -> String { rgb(s, 240, 245, 255, bold: bold) }  // 白×青：名前はそのまま、色は白
    func pink(_ s: String) -> String { rgb(s, 185, 218, 255) }  // とても薄い青
    func sky(_ s: String) -> String { rgb(s, 125, 184, 255) }
    func leaf(_ s: String) -> String { rgb(s, 158, 201, 255) }  // 氷のような青（コード）
    func gray(_ s: String) -> String { rgb(s, 125, 139, 166) }

    private func style(_ s: String) -> String {
        if fence { return leaf(s) }
        if inline { return pink(s) }
        if heading { return accent(s, bold: true) }
        if bold { return gold(s, bold: true) }
        return s
    }

    private mutating func flush() -> String {
        var out = ""
        if ticks > 0 {
            let t = String(repeating: "`", count: ticks)
            if ticks >= 3, ticksAtStart { fence.toggle(); out += gray(t) }
            else if !fence { inline.toggle(); if !color { out += t } }
            else { out += leaf(t) }
            ticks = 0
        }
        if stars > 0 {
            let t = String(repeating: "*", count: stars)
            if stars >= 2, !fence, !inline { bold.toggle(); if !color { out += t } } else { out += style(t) }
            stars = 0
        }
        return out
    }

    /// 1 かたまり分を色つきの文にする（改行のあとは 2 文字下げる）
    public mutating func feed(_ text: String) -> String {
        var out = ""
        for c in text {
            if let m = mark {
                mark = nil
                if c == " " { out += accent("•") } else if m == "*" { stars = 1 } else { out += style("-") }
            }
            if c == "`" {
                if stars > 0 { out += flush() }
                if ticks == 0 { ticksAtStart = lineStart }
                ticks += 1; lineStart = false
                continue
            }
            if c == "*", !fence, !inline {
                if ticks > 0 { out += flush() }
                if lineStart, stars == 0 { mark = "*"; lineStart = false; continue }
                stars += 1; lineStart = false
                continue
            }
            out += flush()
            if c == "\n" {
                out += "\n   "
                lineStart = true; heading = false; inline = false; bold = false
                continue
            }
            if lineStart, !fence {
                if c == "#" { heading = true; out += gray("#"); continue }
                if c == "-" { mark = "-"; lineStart = false; continue }
                if c.isASCII, c.isNumber { out += sky(String(c)); continue }
            }
            if c != " " || !lineStart { lineStart = false }
            out += style(String(c))
        }
        return out
    }

    /// 返事の終わり：残っている印を出して、はじめに戻す
    public mutating func finish() -> String {
        var out = ""
        if let m = mark { out = style(String(m)); mark = nil }
        out += flush()
        self = TermMarkdown(color: color)
        return out
    }
}
