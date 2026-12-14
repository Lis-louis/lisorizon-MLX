import CoreServices
import Foundation
import ProtectionCore

/// ブラウザ（Chrome と同じ操作の仕組みを持つもの）のタブを読む・閉じる。Mac の「オートメーション」の許可が要る
public enum BrowserControl {
    public enum Permission: Sendable, Equatable { case granted, denied, notAsked, notRunning }

    /// ask：まだ答えていなければ、許可の窓を出す（利用者が設定を入れたときだけ true にする）。窓が閉じるまで戻らない
    public static func permission(_ bundleID: String, ask: Bool) -> Permission {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .notRunning }
        switch AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        default: return .notRunning
        }
    }

    /// いま開いているタブ。読めなければ nil。動いていなければ起こさない
    public static func tabs(_ bundleID: String) async -> [BrowserTabs.Tab]? {
        guard let id = checked(bundleID) else { return nil }
        let script = """
        set f to character id 31
        set r to character id 30
        set out to ""
        if application id "\(id)" is running then
          with timeout of 15 seconds
            tell application id "\(id)"
              repeat with w in windows
                try
                  set wid to (id of w) as text
                  set m to (mode of w) as text
                  set a to (id of active tab of w) as text
                  set {ids, ls, us, ts} to {id, loading, URL, title} of tabs of w
                  repeat with i from 1 to count of ids
                    set out to out & wid & f & m & f & a & f & (item i of ids) & f & (item i of ls) & f & (item i of us) & f & (item i of ts) & r
                  end repeat
                end try
              end repeat
            end tell
          end timeout
        end if
        return out
        """
        return await run(script).map { BrowserTabs.parse($0, browser: id) }
    }

    /// タブを閉じる。直前に読み直して、いま選んでいる・別のページに変わったタブは閉じない。閉じたものを返す
    /// （「ページを離れますか？」と聞くページは、ブラウザが聞くので残ることがある。残ったものは返さない）
    public static func close(_ wanted: [BrowserTabs.Tab], in bundleID: String) async -> [BrowserTabs.Tab] {
        guard let id = checked(bundleID), let now = await tabs(id) else { return [] }
        let same = wanted.filter { w in now.contains { $0.tab == w.tab && $0.url == w.url && !$0.active && !$0.incognito } }
        guard !same.isEmpty else { return [] }
        let list = same.map { "\"\($0.tab)\"" }.joined(separator: ", ")
        let script = """
        if application id "\(id)" is running then
          with timeout of 30 seconds
            tell application id "\(id)"
              repeat with x in {\(list)}
                set x to x as text
                repeat with w in windows
                  try
                    if (mode of w) is "normal" and ((id of active tab of w) as text) is not x then
                      if (exists (first tab of w whose id is x)) then close (first tab of w whose id is x)
                    end if
                  end try
                end repeat
              end repeat
            end tell
          end timeout
        end if
        """
        guard await run(script) != nil else { return [] }
        try? await Task.sleep(for: .milliseconds(500))
        guard let after = await tabs(id) else { return [] }
        let left = Set(after.map(\.tab))
        return same.filter { !left.contains($0.tab) }
    }

    /// 対応するブラウザの名前だけを、命令に入れる
    private static func checked(_ id: String) -> String? { BrowserTabs.browsers.first { $0.id == id }?.id }

    /// osascript で動かす（ブラウザが固まっていても、アプリは止まらない）。失敗したら nil
    private static func run(_ script: String) async -> String? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", script]
                p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { done.resume(returning: nil); return }
                let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 40, execute: stop)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit(); stop.cancel()
                done.resume(returning: p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil)
            }
        }
    }
}
