import Darwin
import Foundation

/// 入力欄の下と上に出すこと
struct PromptView {
    var work: Bool
    var approval: String
}

enum PromptInput {
    case line(String)
    /// shift+tab：モードを切り替える（打ちかけの文を持ったまま）
    case toggle(String)
    case quit
}

/// 入力欄：青い線ではさんだ 1 行。薄い例の文字、shift+tab でモード切り替え、↑↓ で前の入力（Windows 版 prompt.rs と同じ）
final class LineEditor {
    private var history: [String] = []
    private var buf: [Character] = []
    private var pos = 0
    /// 欄のいちばん上から、カーソルのある行までの数
    private var up = 0
    private var hist = 0
    private var saved = ""
    private var view = PromptView(work: false, approval: "ask")

    func remember(_ line: String) {
        if history.last != line { history.append(line) }
    }

    /// 送った言葉を、濃い紺の帯で残す
    static func echo(_ text: String) {
        // ふつうの 1 行読みでは、打った文がもう画面に出ている
        guard Terminal.color, Terminal.interactive else { return }
        let w = max(Terminal.width - 1, 1)
        var out = ""
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            let head = i == 0 ? " " + Terminal.bold(Terminal.accent("♪")) + " " : "   "
            let used = 3 + Terminal.cols(line)
            let pad = used < w ? String(repeating: " ", count: w - used) : ""
            let inner = (head + Terminal.gold(line) + pad).replacingOccurrences(of: "\u{1B}[0m", with: "\u{1B}[0m\u{1B}[48;2;20;34;56m")
            out += Terminal.band(inner) + "\n"
        }
        Terminal.out(out)
    }

    /// 文を幅 w で折り返したとき：(行の数, カーソルの行, カーソルの列)
    static func layout(_ buf: [Character], _ pos: Int, _ w: Int) -> (rows: Int, row: Int, col: Int) {
        var row = 0, col = 2, cur = (0, 2)
        for (i, c) in buf.enumerated() {
            let cw = Terminal.cols(c == "\n" ? "↵" : String(c))
            if col + cw > w { row += 1; col = 0 }
            if i == pos { cur = (row, col) }
            col += cw
        }
        if pos >= buf.count { cur = col >= w ? (row + 1, 0) : (row, col) }
        return (col >= w ? row + 2 : row + 1, cur.0, cur.1)
    }

    /// 1 回分読む。端末でない・色なしなら、ふつうの 1 行読み
    func read(_ view: PromptView, start: String = "") -> PromptInput {
        func plain() -> PromptInput {
            Terminal.out((view.work ? "work ♪" : "♪") + " ")
            guard let l = readLine() else { return .quit }
            return .line(l)
        }
        guard Terminal.color, Terminal.interactive else { return plain() }
        var old = termios()
        guard tcgetattr(0, &old) == 0 else { return plain() }
        var raw = old
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        withUnsafeMutableBytes(of: &raw.c_cc) { p in
            p[Int(VMIN)] = 1
            p[Int(VTIME)] = 0
        }
        guard tcsetattr(0, TCSANOW, &raw) == 0 else { return plain() }
        // 貼り付けを 1 かたまりで受け取る
        Self.write("\u{1B}[?2004h")
        defer {
            Self.write("\u{1B}[?2004l")
            tcsetattr(0, TCSANOW, &old)
        }
        self.view = view
        buf = Array(start)
        pos = buf.count
        up = 0
        hist = history.count
        saved = ""
        draw()
        while true {
            guard let b = Self.byte() else { return finish(.quit) }
            if let done = key(b) { return done }
            draw()
        }
    }

    // MARK: キー

    /// 1 バイト読む（timeout ミリ秒のあいだ来なければ nil。-1 は待ち続ける。終わりも nil）
    private static func byte(timeout: Int32 = -1) -> UInt8? {
        if timeout >= 0 {
            var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
            if poll(&p, 1, timeout) <= 0 { return nil }
        }
        var b: UInt8 = 0
        return Darwin.read(0, &b, 1) == 1 ? b : nil
    }

    /// もう次の文字が届いているか（貼り付けの途中）
    private static var pending: Bool {
        var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, 0) > 0
    }

    /// UTF-8 の 1 文字の残りを読む
    private static func scalar(_ first: UInt8) -> String {
        let n = first >= 0xF0 ? 3 : first >= 0xE0 ? 2 : first >= 0xC0 ? 1 : 0
        var bytes = [first]
        for _ in 0..<n {
            guard let b = byte() else { break }
            bytes.append(b)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private var text: String { String(buf) }

    private func insert(_ s: String) {
        for c in s where c == "\n" || !(c.unicodeScalars.first.map { CharacterSet.controlCharacters.contains($0) } ?? false) {
            buf.insert(c, at: pos)
            pos += 1
        }
    }

    private func set(_ s: String) {
        buf = Array(s)
        pos = buf.count
    }

    /// キー 1 つ。終わるなら値を返す
    private func key(_ b: UInt8) -> PromptInput? {
        switch b {
        case 0x03:  // Ctrl-C：文があれば消す。空なら終わる
            if buf.isEmpty { return finish(.quit) }
            set("")
        case 0x04:  // Ctrl-D
            if buf.isEmpty { return finish(.quit) }
        case 0x01: pos = 0  // Ctrl-A
        case 0x05: pos = buf.count  // Ctrl-E
        case 0x15:  // Ctrl-U
            buf.removeSubrange(0..<pos)
            pos = 0
        case 0x0A: insert("\n")  // Ctrl-J
        case 0x0D:  // Enter
            if Self.pending {
                // 貼り付けの途中（すぐ次の文字が来ている）なら、改行として入れる
                insert("\n")
            } else if pos == buf.count, buf.last == "\\" {
                // 「\」で終わる行は、次の行に続ける
                buf.removeLast()
                pos -= 1
                insert("\n")
            } else {
                let t = text
                return finish(.line(t))
            }
        case 0x7F, 0x08:  // Backspace
            if pos > 0 {
                pos -= 1
                buf.remove(at: pos)
            }
        case 0x1B: return escape()
        case 0x00..<0x20: break
        default: insert(Self.scalar(b))
        }
        return nil
    }

    /// ESC で始まる並び（矢印・Home・End・Delete・shift+tab・貼り付け）。ESC だけなら全部消す
    private func escape() -> PromptInput? {
        guard let b = Self.byte(timeout: 50) else {
            set("")
            return nil
        }
        var final: UInt8 = 0, params = ""
        if b == UInt8(ascii: "[") {
            while let c = Self.byte(timeout: 50) {
                if (0x40...0x7E).contains(c) { final = c; break }
                params.append(Character(UnicodeScalar(c)))
            }
        } else if b == UInt8(ascii: "O") {
            final = Self.byte(timeout: 50) ?? 0
        } else {
            return nil
        }
        switch (Character(UnicodeScalar(final)), params) {
        case ("A", _): historyMove(-1)
        case ("B", _): historyMove(1)
        case ("C", _): if pos < buf.count { pos += 1 }
        case ("D", _): if pos > 0 { pos -= 1 }
        case ("H", _), ("~", "1"), ("~", "7"): pos = 0
        case ("F", _), ("~", "4"), ("~", "8"): pos = buf.count
        case ("~", "3"): if pos < buf.count { buf.remove(at: pos) }
        case ("Z", _):
            let t = text
            return finish(.toggle(t))
        case ("~", "200"): insert(pasted())
        default: break
        }
        return nil
    }

    /// 貼り付けの終わり（ESC [201~）まで読む
    private func pasted() -> String {
        let end: [UInt8] = Array("\u{1B}[201~".utf8)
        var bytes: [UInt8] = []
        while let b = Self.byte() {
            bytes.append(b)
            if bytes.count >= end.count, Array(bytes.suffix(end.count)) == end {
                bytes.removeLast(end.count)
                break
            }
        }
        return String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private func historyMove(_ d: Int) {
        if d < 0, hist > 0 {
            if hist == history.count { saved = text }
            hist -= 1
            set(history[hist])
        } else if d > 0, hist < history.count {
            hist += 1
            set(hist == history.count ? saved : history[hist])
        }
    }

    // MARK: 描く

    private static func write(_ s: String) {
        FileHandle.standardError.write(Data(s.utf8))
    }

    /// 欄を消して終わる（送った言葉は呼んだ側が帯で残す）
    private func finish(_ r: PromptInput) -> PromptInput {
        Self.write((up > 0 ? "\u{1B}[\(up)A" : "") + "\r\u{1B}[J")
        return r
    }

    private func draw() {
        let w = Terminal.width
        var s = (up > 0 ? "\u{1B}[\(up)A" : "") + "\r\u{1B}[J"
        // 右寄せ：許す範囲
        let plain = "◉ " + L("許す範囲: ", "approval: ") + view.approval + " · /approval"
        let pad = max(0, w - 2 - Terminal.cols(plain))
        s += String(repeating: " ", count: pad) + Terminal.sky("◉") + " " + Terminal.gray(L("許す範囲:", "approval:"))
            + Terminal.gold(" " + view.approval) + " " + Terminal.gray("· /approval") + "\r\n"
        s += Terminal.rule + "\r\n"
        // 入力
        s += Terminal.bold(Terminal.accent("♪")) + " "
        let (rows, crow, ccol) = Self.layout(buf, pos, w)
        if buf.isEmpty {
            let hint = L("話しかけてみてね（例：「README を要約して」）", "Say something (e.g. \"summarize the README\")")
            s += Terminal.rgb(Terminal.fit(hint, max(w - 4, 1)), 94, 107, 132)
        } else {
            s += Terminal.gold(String(buf.map { $0 == "\n" ? "↵" : $0 }))
            if rows > 1, Self.layout(buf, buf.count, w).col == 0 { s += "\r\n" }
        }
        s += "\r\n" + Terminal.rule + "\r\n"
        // 下：モードと使い方
        let now = view.work ? L("作業モード", "work mode") : L("会話モード", "chat mode")
        let next = view.work ? L("で会話モードへ", "to switch to chat") : L("で作業モードへ", "to switch to work")
        let tail = Terminal.fit(" (shift+tab \(next)) · /help " + L("使い方", "commands") + " · Ctrl-C " + L("終わる", "quit"), max(w - 5 - Terminal.cols(now), 1))
        s += Terminal.sky("♪♪ " + now) + Terminal.gray(tail)
        // カーソルを入力の場所へ戻す（いまは下の行にいる）
        let from = 2 + rows + 1, to = 2 + crow
        s += "\u{1B}[\(from - to)A\r"
        if ccol > 0 { s += "\u{1B}[\(ccol)C" }
        up = to
        Self.write(s)
    }
}
