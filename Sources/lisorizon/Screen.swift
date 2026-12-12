import Darwin
import Foundation

/// 会話の画面：入力欄をいつも端末のいちばん下に出しておく（Windows 版 screen.rs と同じ動き）
///
/// 端末の画面全体を受け持つ（別の画面に切り替える）。上に会話、下に「欄」：
///   考え中の印・順番待ち・許す範囲・線・入力・線・モード
/// 端末のスクロールでは欄ごと流れてしまうので、会話のスクロールはここでする（ホイール・PgUp・PgDn）。
/// 終わるときに、会話をふつうの画面に書き戻す（端末の履歴に残る）。
/// 答えている間も入力欄は出たまま。打った言葉は順番待ちに入り、答え終わったら送る。
/// Esc か Ctrl-C で答えを止める。許可や添付の問いも、この欄で答える。
final class Screen: @unchecked Sendable {
    /// 欄から会話の流れへの知らせ
    enum Action: Sendable {
        case submit(String)
        case toggle
        case quit
    }

    /// 入力欄の下と上に出すこと
    struct View {
        var work: Bool
        var approval: String
    }

    static let shared = Screen()
    private let lock = NSLock()
    private var s: State?
    private var oldTermios = termios()

    fileprivate struct State {
        /// 会話の行（改行ずつ、色つき）
        var lines: [String] = []
        /// lines を画面の幅で折り返したもの
        var rows: [String] = []
        var rowsW = 0
        /// いちばん下から何行さかのぼっているか（0 なら最新を見ている）
        var scroll = 0
        /// 流れてきた返事の、まだ改行の来ていない行
        var pending = ""
        var spinner: String?
        var since: Date?
        var frame = 0
        var queued: [String] = []
        var view: View
        var buf: [Character] = []
        var pos = 0
        var history: [String] = []
        var hist = 0
        var saved = ""
        var choice: (options: [String], selected: Int, reply: CheckedContinuation<Int?, Never>)?
        var ask: (prompt: String, reply: CheckedContinuation<String?, Never>)?
        /// 空で Ctrl-C を 1 回押した時刻（もう一度で終わる）
        var quitArmed: Date?
        /// 答えている（Session が立てる）
        var generating = false
        var stop: (() -> Void)?
        let actions: AsyncStream<Action>.Continuation
    }

    // MARK: 出す・しまう

    /// 欄を出しているか（出しているあいだ、Terminal.out・err はここを通る）
    static var active: Bool { shared.lock.withLock { shared.s != nil } }

    /// 欄を出す。キーを読む糸と、印を回す糸を動かす
    static func start(_ view: View) -> AsyncStream<Action> {
        let (stream, cont) = AsyncStream<Action>.makeStream()
        let me = shared
        var raw = termios()
        tcgetattr(0, &me.oldTermios)
        raw = me.oldTermios
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        withUnsafeMutableBytes(of: &raw.c_cc) { p in
            p[Int(VMIN)] = 1
            p[Int(VTIME)] = 0
        }
        tcsetattr(0, TCSANOW, &raw)
        // 別の画面に切り替え、ホイール（SGR の形）と貼り付けを受け取る
        write("\u{1B}[?1049h\u{1B}[H\u{1B}[2J\u{1B}[?1000h\u{1B}[?1006h\u{1B}[?2004h")
        atexit { Screen.stop() }
        me.lock.withLock {
            me.s = State(view: view, actions: cont)
            me.render()
        }
        Thread.detachNewThread { me.keys() }
        Thread.detachNewThread {
            while Screen.active {
                Thread.sleep(forTimeInterval: 0.15)
                me.lock.withLock {
                    guard me.s != nil else { return }
                    if me.s!.spinner != nil || me.s!.generating {
                        me.s!.frame += 1
                        me.render()
                    } else if let t = me.s!.quitArmed, Date().timeIntervalSince(t) > 2 {
                        me.s!.quitArmed = nil
                        me.render()
                    }
                }
            }
        }
        // 窓の大きさが変わったら描きなおす
        signal(SIGWINCH, SIG_IGN)
        let w = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .global())
        w.setEventHandler { me.with { $0.rowsW = 0 } }
        w.resume()
        me.winch = w
        return stream
    }
    private var winch: DispatchSourceSignal?

    /// 欄を消して、ふつうの端末に戻す。会話をふつうの画面に書き戻す（端末の履歴に残る）
    static func stop() {
        let me = shared
        // 先に画面を取り上げる（ほかの糸がこのあと描かないように）。それから元の画面に戻す
        guard let taken = me.lock.withLock({ () -> State? in defer { me.s = nil }; return me.s }) else { return }
        me.winch?.cancel(); me.winch = nil
        taken.choice?.reply.resume(returning: nil)
        taken.ask?.reply.resume(returning: nil)
        taken.actions.finish()
        write("\u{1B}[?2004l\u{1B}[?1006l\u{1B}[?1000l\u{1B}[?2026l\u{1B}[?25h\u{1B}[?1049l")
        tcsetattr(0, TCSANOW, &me.oldTermios)
        var out = taken.lines.map { $0 + "\n" }.joined()
        if !taken.pending.isEmpty { out += taken.pending + "\n" }
        write(out + "\n")
    }

    private func with(_ f: (inout State) -> Void) {
        lock.withLock {
            guard s != nil else { return }
            f(&s!)
            render()
        }
    }

    // MARK: 会話の流れから

    /// 会話の流れに文を足す（改行までの分は上に残し、残りは書きかけの行として欄に出す）
    static func print(_ text: String) {
        let me = shared
        me.lock.withLock {
            guard me.s != nil else { return }
            me.s!.pending += text
            var committed = ""
            if let i = me.s!.pending.lastIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
                committed = String(me.s!.pending[...i])
                me.s!.pending = String(me.s!.pending[me.s!.pending.index(after: i)...])
            }
            me.render(committed)
        }
    }

    static func setView(_ v: View) { shared.with { $0.view = v } }

    /// 考え中の印の言葉（nil で消す。答えている間は言葉なしでも印は出る）
    static func spinner(_ label: String?) { shared.with { $0.spinner = label } }

    /// 答えている間：Esc・Ctrl-C で stop を呼ぶ
    static func generating(_ on: Bool, stop: (() -> Void)? = nil) {
        shared.with { $0.generating = on; $0.stop = on ? stop : nil }
    }

    /// 順番待ちの言葉を 1 つ取る
    static func popQueued() -> String? {
        shared.lock.withLock {
            guard shared.s != nil, !shared.s!.queued.isEmpty else { return nil }
            return shared.s!.queued.removeFirst()
        }
    }

    /// 欄の中で選んでもらう（Esc・Ctrl-C は nil）
    static func choose(_ options: [String]) async -> Int? {
        await withCheckedContinuation { (c: CheckedContinuation<Int?, Never>) in
            let ok = shared.lock.withLock { () -> Bool in
                guard shared.s != nil else { return false }
                shared.s!.choice = (options, 0, c)
                shared.render()
                return true
            }
            if !ok { c.resume(returning: nil) }
        }
    }

    /// 欄の中で 1 行聞く（Esc・Ctrl-C は nil）
    static func ask(_ prompt: String) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            let ok = shared.lock.withLock { () -> Bool in
                guard shared.s != nil else { return false }
                shared.s!.ask = (prompt, c)
                shared.s!.buf = []; shared.s!.pos = 0
                shared.render()
                return true
            }
            if !ok { c.resume(returning: nil) }
        }
    }

    /// 送った言葉を、濃い紺の帯で上に残す（前後に 1 行あける）
    static func echo(_ text: String) {
        let w = max(Terminal.width - 1, 1)
        var out = "\n"
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            let head = i == 0 ? " " + Terminal.bold(Terminal.accent("♪")) + "  " : "    "
            let used = 4 + Terminal.cols(line)
            let pad = used < w ? String(repeating: " ", count: w - used) : ""
            out += Terminal.band((head + Terminal.gold(line) + pad).replacingOccurrences(of: "\u{1B}[0m", with: "\u{1B}[0m\u{1B}[48;2;20;34;56m")) + "\n"
        }
        print(out + "\n")
    }

    /// 答え終わり：かかった時間と時刻を薄く残す
    static func done(since: Date) {
        let secs = Int(Date().timeIntervalSince(since))
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        let now = f.string(from: Date())
        print("\n" + Terminal.gray("♫  " + L("\(secs) 秒で答えました · \(now)", "answered in \(secs)s · \(now)")) + "\n")
    }

    // MARK: キー

    enum Key: Equatable {
        case text(String), paste(String)
        case ctrl(UInt8)
        case enter, newline, backspace, esc, backTab
        case up, down, left, right, home, end, delete
        case pageUp, pageDown, ctrlHome, ctrlEnd
        case wheel(Int)
        case none
    }

    private func keys() {
        while Screen.active {
            var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 100) > 0 else { continue }
            guard let b = Self.byte() else { lock.withLock { _ = s?.actions.yield(.quit) }; return }
            let k = Self.parse(b)
            // Enter のすぐ後に次の文字がもう来ていれば、貼り付けの途中：改行として入れる
            let pastedEnter = k == .enter && Self.pendingInput
            with { $0.key(pastedEnter ? .newline : k) }
        }
    }

    /// 1 バイト読む（timeout ミリ秒のあいだ来なければ nil。-1 は待ち続ける）
    private static func byte(timeout: Int32 = -1) -> UInt8? {
        if timeout >= 0 {
            var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
            if poll(&p, 1, timeout) <= 0 { return nil }
        }
        var b: UInt8 = 0
        return Darwin.read(0, &b, 1) == 1 ? b : nil
    }

    private static var pendingInput: Bool {
        var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, 0) > 0
    }

    /// バイトの並びからキー 1 つを読む
    static func parse(_ b: UInt8) -> Key {
        switch b {
        case 0x0D: return .enter
        case 0x0A: return .newline  // Ctrl-J
        case 0x7F, 0x08: return .backspace
        case 0x09: return .none
        case 0x1B: return escape()
        case 0x00..<0x20: return .ctrl(b)
        default:
            // UTF-8 の 1 文字の残り
            let n = b >= 0xF0 ? 3 : b >= 0xE0 ? 2 : b >= 0xC0 ? 1 : 0
            var bytes = [b]
            for _ in 0..<n { if let c = byte(timeout: 50) { bytes.append(c) } }
            return .text(String(decoding: bytes, as: UTF8.self))
        }
    }

    /// ESC で始まる並び。ESC だけなら Esc
    private static func escape() -> Key {
        guard let b = byte(timeout: 30) else { return .esc }
        if b == 0x0D { return .newline }  // Option+Enter
        if b == UInt8(ascii: "O") {
            switch byte(timeout: 50).map({ Character(UnicodeScalar($0)) }) {
            case "A": return .up
            case "B": return .down
            case "C": return .right
            case "D": return .left
            case "H": return .home
            case "F": return .end
            default: return .none
            }
        }
        guard b == UInt8(ascii: "[") else { return .none }
        var params = "", final: Character = " "
        while let c = byte(timeout: 50) {
            if (0x40...0x7E).contains(c) { final = Character(UnicodeScalar(c)); break }
            params.append(Character(UnicodeScalar(c)))
        }
        return csi(params, final)
    }

    static func csi(_ params: String, _ final: Character) -> Key {
        // ホイール（SGR）：<64;x;y で上、<65;x;y で下
        if params.hasPrefix("<") {
            guard final == "M", let b = params.dropFirst().split(separator: ";").first.flatMap({ Int($0) }) else { return .none }
            return b == 64 ? .wheel(3) : b == 65 ? .wheel(-3) : .none
        }
        switch (final, params) {
        case ("A", _): return .up
        case ("B", _): return .down
        case ("C", _): return .right
        case ("D", _): return .left
        case ("H", "1;5"): return .ctrlHome
        case ("F", "1;5"): return .ctrlEnd
        case ("H", _), ("~", "1"), ("~", "7"): return .home
        case ("F", _), ("~", "4"), ("~", "8"): return .end
        case ("~", "3"): return .delete
        case ("~", "5"): return .pageUp
        case ("~", "6"): return .pageDown
        case ("Z", _): return .backTab
        case ("u", "13;2"), ("~", "27;2;13"): return .newline  // Shift+Enter（kitty・xterm の形）
        case ("~", "200"): return .paste(pasted())
        default: return .none
        }
    }

    /// 貼り付けの終わり（ESC [201~）まで読む
    private static func pasted() -> String {
        let end = Array("\u{1B}[201~".utf8)
        var bytes: [UInt8] = []
        while let b = byte(timeout: 2000) {
            bytes.append(b)
            if bytes.count >= end.count, Array(bytes.suffix(end.count)) == end { bytes.removeLast(end.count); break }
        }
        return String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    // MARK: 描く

    /// committed を会話に足してから、画面全体を描きなおす（lock の中で呼ぶ）。
    /// ちらつかないように、1 回の書き出しにまとめ、カーソルを隠し、端末の「まとめて描く」（同期出力）を使う
    private func render(_ committed: String = "") {
        guard s != nil else { return }
        if !committed.isEmpty { s!.commit(committed) }
        Self.write(s!.frame(width: Terminal.width, height: Terminal.height))
    }

    static func write(_ str: String) { FileHandle.standardError.write(Data(str.utf8)) }

    /// 入力の頭の「♪  」の幅（♪ は字体によって幅広に描かれるので、2 マスあける）
    static let lead = 3

    static func show(_ c: Character) -> Character { c == "\n" || c == "\r\n" ? "↵" : c }

    /// 文を幅 w で折り返したとき：(行の数, カーソルの行, カーソルの列)
    static func layout(_ buf: [Character], _ pos: Int, _ w: Int) -> (rows: Int, row: Int, col: Int) {
        var row = 0, col = lead, cur = (0, lead)
        for (i, c) in buf.enumerated() {
            let cw = Terminal.cols(String(show(c)))
            if col + cw > w { row += 1; col = 0 }
            if i == pos { cur = (row, col) }
            col += cw
        }
        if pos >= buf.count { cur = col >= w ? (row + 1, 0) : (row, col) }
        return (col >= w ? row + 2 : row + 1, cur.0, cur.1)
    }

    /// 色つきの 1 行を、幅 w の行に分ける（折り返した先にも色を引き継ぐ）
    static func splitRows(_ line: String, _ w: Int) -> [String] {
        var out: [String] = [], row = "", col = 0, sgr = ""
        var it = line.makeIterator()
        while let c = it.next() {
            if c == "\u{1B}" {
                var seq = String(c)
                while let d = it.next() {
                    seq.append(d)
                    if d.isASCII, d.isLetter { break }
                }
                if seq.hasSuffix("m") {
                    if seq == "\u{1B}[0m" || seq == "\u{1B}[m" { sgr = "" } else { sgr += seq }
                }
                row += seq
                continue
            }
            if c == "\r" || c == "\n" || c == "\r\n" { continue }
            let cw = Terminal.cols(String(c))
            if col + cw > w {
                out.append(row + "\u{1B}[0m")
                row = sgr; col = 0
            }
            row.append(c); col += cw
        }
        out.append(row)
        return out
    }

    /// 色の印を取りのぞく
    static func strip(_ s: String) -> String {
        var out = "", esc = false
        for c in s {
            if esc { if c.isASCII, c.isLetter { esc = false } }
            else if c == "\u{1B}" { esc = true }
            else { out.append(c) }
        }
        return out
    }

    /// 行の後ろの余りを消す印をつける（ちょうど幅いっぱいの行は、最後の字を消してしまうのでつけない）
    static func ended(_ line: String, _ w: Int) -> String {
        let c = Terminal.cols(strip(line))
        return c > 0 && c % w == 0 ? line : line + "\u{1B}[K"
    }
}

private extension Screen.State {
    var text: String { String(buf) }

    mutating func insert(_ str: String) {
        for c in str where c == "\n" || !(c.unicodeScalars.first.map { CharacterSet.controlCharacters.contains($0) } ?? false) {
            buf.insert(c, at: pos); pos += 1
        }
    }

    mutating func set(_ str: String) { buf = Array(str); pos = buf.count }

    mutating func scrollBy(_ n: Int) { scroll = max(0, scroll + n) }

    mutating func key(_ k: Screen.Key) {
        let isCtrlC = k == .ctrl(0x03)
        if !isCtrlC { quitArmed = nil }
        // 許可などを選んでいるとき
        if let c = choice {
            var pick: Int?? = nil
            switch k {
            case .up: choice!.selected = max(0, c.selected - 1)
            case .down: choice!.selected = min(c.options.count - 1, c.selected + 1)
            case .enter: pick = .some(c.selected)
            case .esc, .ctrl(0x03): pick = .some(nil)
            case .text(let t):
                if let n = Int(t), (1...c.options.count).contains(n) { pick = .some(n - 1) }
            default: break
            }
            if let p = pick { choice = nil; c.reply.resume(returning: p) }
            return
        }
        switch k {
        case .ctrl(0x03):
            if let a = ask { ask = nil; set(""); a.reply.resume(returning: nil) }
            else if generating { stop?() }
            else if !buf.isEmpty { set("") }
            else if quitArmed != nil { actions.yield(.quit) }
            else { quitArmed = Date() }
        case .ctrl(0x04): if buf.isEmpty, !generating { actions.yield(.quit) }
        case .ctrl(0x1A): if buf.isEmpty, !generating { actions.yield(.quit) }  // Ctrl-Z
        case .ctrl(0x01): pos = 0
        case .ctrl(0x05): pos = buf.count
        case .ctrl(0x15): buf.removeSubrange(0..<pos); pos = 0
        case .ctrl: break
        case .text(let t): insert(t)
        case .paste(let t): insert(t)
        case .newline: insert("\n")
        case .esc:
            if let a = ask { ask = nil; set(""); a.reply.resume(returning: nil) }
            else if generating { stop?() }
            else { set("") }
        case .enter:
            if pos == buf.count, buf.last == "\\" {
                // 「\」で終わる行は、次の行に続ける
                buf.removeLast(); pos -= 1; insert("\n")
            } else if let a = ask {
                ask = nil
                let t = text
                set("")
                a.reply.resume(returning: t)
            } else {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                if history.last != t { history.append(t) }
                hist = history.count
                set(""); scroll = 0
                if generating { queued.append(t) } else { actions.yield(.submit(t)) }
            }
        case .pageUp: scrollBy(max(Terminal.height / 2, 1))
        case .pageDown: scrollBy(-max(Terminal.height / 2, 1))
        case .wheel(let n): scrollBy(n)
        case .ctrlEnd: scroll = 0
        case .ctrlHome: scroll = Int.max / 2
        case .backTab:
            view.work.toggle()
            actions.yield(.toggle)
        case .backspace: if pos > 0 { pos -= 1; buf.remove(at: pos) }
        case .delete: if pos < buf.count { buf.remove(at: pos) }
        case .left: if pos > 0 { pos -= 1 }
        case .right: if pos < buf.count { pos += 1 }
        case .home: pos = 0
        case .end: pos = buf.count
        case .up:
            if hist > 0 {
                if hist == history.count { saved = text }
                hist -= 1; set(history[hist])
            }
        case .down:
            if hist < history.count {
                hist += 1; set(hist == history.count ? saved : history[hist])
            }
        case .none: break
        }
    }

    /// 会話に確定した行を足す
    mutating func commit(_ text: String) {
        var parts = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        parts.removeLast()
        let w = Terminal.width
        for l in parts {
            lines.append(l)
            if rowsW == w {
                let r = Screen.splitRows(l, w)
                // さかのぼって読んでいる間は、見ている所を動かさない
                if scroll > 0 { scroll += r.count }
                rows += r
            }
        }
    }

    /// 画面全体の書き出し
    mutating func frame(width w: Int, height h: Int) -> String {
        if rowsW != w {
            rows = lines.flatMap { Screen.splitRows($0, w) }
            rowsW = w
        }
        // 下の欄（上から）
        var bottom: [String] = []
        if (generating || spinner != nil), choice == nil {
            let t0 = since ?? Date()
            since = t0
            let (l, r) = Spinner.frames[frame % Spinner.frames.count]
            let label = spinner ?? L("書いています…", "Writing…")
            bottom.append("")
            bottom.append(Terminal.accent(l) + "🔔" + Terminal.accent(r) + " " + Terminal.sky(label) + "  "
                + Terminal.gray("\(Int(Date().timeIntervalSince(t0)))s · " + L("Esc で止める", "esc to interrupt")))
        } else {
            since = nil
        }
        for q in queued {
            bottom.append(Terminal.gray(Terminal.fit("  ↳ \(q)  (" + L("答え終わったら送ります", "queued") + ")", max(w - 1, 1))))
        }
        // 右寄せ：許す範囲（さかのぼっている間は、左にその知らせ）
        let plain = "◉ " + L("許す範囲: ", "approval: ") + view.approval + " · /approval"
        let right = Terminal.sky("◉") + " " + Terminal.gray(L("許す範囲:", "approval:")) + Terminal.gold(" " + view.approval) + " " + Terminal.gray("· /approval")
        let leftPlain = Terminal.fit(scroll > 0 ? L("↑ さかのぼっています · PgDn・ホイールで戻る · Ctrl+End でいちばん下", "↑ scrolled up · PgDn / wheel to go back · Ctrl+End for latest") : "",
                                     max(w - 4 - Terminal.cols(plain), 1))
        let pad = max(0, w - 2 - Terminal.cols(plain) - Terminal.cols(leftPlain))
        bottom.append("")
        bottom.append(Terminal.sky(leftPlain) + String(repeating: " ", count: pad) + right + " ")
        bottom.append(Terminal.rule)

        // 入力（または選ぶ欄）
        let inputTop = bottom.count
        var crow = 0, ccol = 0
        if let c = choice {
            for (i, o) in c.options.enumerated() {
                let line = "\(i + 1). \(o)"
                bottom.append(i == c.selected ? Terminal.bold(Terminal.accent("❯")) + "  " + Terminal.bold(Terminal.gold(line)) : "   " + Terminal.gray(line))
            }
            crow = c.selected
        } else {
            var input = Terminal.bold(Terminal.accent("♪")) + "  "
            let (n, cr, cc) = Screen.layout(buf, pos, w)
            crow = cr; ccol = cc
            if buf.isEmpty {
                let hint = ask?.prompt ?? (generating ? L("答えている間も打てます（Enter で順番待ち）", "Type ahead (Enter queues it)")
                    : L("話しかけてみてね（例：「README を要約して」）", "Say something (e.g. \"summarize the README\")"))
                input += Terminal.rgb(Terminal.fit(hint, max(w - Screen.lead - 2, 1)), 94, 107, 132)
            } else {
                input += Terminal.gold(String(buf.map(Screen.show)))
            }
            var r = Screen.splitRows(input, w)
            while r.count < max(n, 1) { r.append("") }
            bottom += r.prefix(max(n, 1))
        }
        bottom.append(Terminal.rule)

        // 下：モードと使い方
        if choice != nil {
            bottom.append(Terminal.gray(L("↑↓ で選ぶ · Enter で決める · Esc でいいえ", "↑↓ to choose · Enter to confirm · Esc for no")))
        } else if ask != nil {
            bottom.append(Terminal.gray(L("Enter で送る · Esc でやめる", "Enter to send · Esc to cancel")))
        } else if quitArmed != nil {
            bottom.append(Terminal.gray(L("もう一度 Ctrl-C で終わります", "Press Ctrl-C again to exit")))
        } else {
            let now = view.work ? L("作業モード", "work mode") : L("会話モード", "chat mode")
            let next = view.work ? L("で会話モードへ", "to switch to chat") : L("で作業モードへ", "to switch to work")
            let tail = generating ? " (shift+tab \(next)) · Esc " + L("で止める", "to interrupt") : " (shift+tab \(next)) · /help " + L("使い方", "commands")
            bottom.append(Terminal.sky("♪  " + now) + Terminal.gray(Terminal.fit(tail, max(w - 5 - Terminal.cols(now), 1))))
        }

        // 上：会話（さかのぼっていなければ最新の行。足りなければ上から詰める）
        let avail = max(h - bottom.count, 1)
        let pendingRows = pending.isEmpty ? [] : Screen.splitRows(pending, w)
        let total = rows.count + pendingRows.count
        scroll = min(scroll, max(total - avail, 0))
        let end = total - scroll, begin = max(end - avail, 0)
        var screenRows = (begin..<end).map { $0 < rows.count ? rows[$0] : pendingRows[$0 - rows.count] }
        while screenRows.count < avail { screenRows.append("") }
        let all = screenRows + bottom
        let shown = min(all.count, h)
        var out = "\u{1B}[?2026h\u{1B}[?25l\u{1B}[H"
        for (i, line) in all.prefix(shown).enumerated() {
            out += "\u{1B}[0m" + Screen.ended(line, w)
            if i + 1 < shown { out += "\r\n" }
        }
        // カーソルを入力の場所へ
        let row = min(avail + inputTop + crow + 1, h)
        out += "\u{1B}[\(row);\(ccol + 1)H\u{1B}[?25h\u{1B}[?2026l"
        return out
    }
}

/// 返事を端末の幅で折り返し、続きの行をその行の頭の空白にそろえる（色の印は幅に数えない。Windows 版 term::Wrap と同じ）
struct Wrap {
    var col: Int
    var indent: Int
    var width: Int
    private var esc = false
    /// いまの行の頭の空白の数（続きの行はここまで下げる）
    private var lead: Int
    private var leading = true

    /// start：いまの列（「❀  」のあとなら 3）
    init(start: Int, indent: Int, width: Int = Terminal.width) {
        col = start; self.indent = indent; self.width = max(width, indent + 10); lead = start
    }

    mutating func feed(_ s: String) -> String {
        var out = ""
        for c in s {
            if esc {
                out.append(c)
                if c.isASCII, c.isLetter { esc = false }
                continue
            }
            if c == "\u{1B}" { esc = true; out.append(c); continue }
            if c == "\n" || c == "\r\n" { col = 0; lead = 0; leading = true; out.append(c); continue }
            if leading { if c == " " { lead += 1 } else { leading = false } }
            let cw = Terminal.cols(String(c))
            if col + cw > width {
                let pad = min(max(lead, indent), width / 2)
                out += "\n" + String(repeating: " ", count: pad)
                col = pad
                if c == " " { continue }
            }
            out.append(c); col += cw
        }
        return out
    }
}
