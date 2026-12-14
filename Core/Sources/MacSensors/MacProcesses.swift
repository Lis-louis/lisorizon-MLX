import Darwin
import Foundation
import IOKit.pwr_mgt
import ProtectionCore

/// この Mac で動いているプログラムの一覧と、それぞれが使っているメモリ（アクティビティモニタの「メモリ」と同じ数え方）。
/// 管理者の権限は使わない。ほかの利用者のプログラムは、メモリが読めないので 0 になり、閉じる候補にもならない
public enum MacProcesses {
    public static func list() -> [MemoryReclaim.Process] {
        let uid = getuid()
        var pids = [Int32](repeating: 0, count: 4096)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return [] }
        return pids.prefix(Int(n)).compactMap { pid -> MemoryReclaim.Process? in
            guard pid > 0 else { return nil }
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }
            let name = withUnsafeBytes(of: bsd.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let comm = withUnsafeBytes(of: bsd.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let mine = bsd.pbi_uid == uid
            return MemoryReclaim.Process(pid: pid, parent: Int32(bsd.pbi_ppid), name: name.isEmpty ? comm : name, path: path(pid) ?? "",
                                         ownedByUser: mine, footprintGB: mine ? footprintGB(pid) : 0)
        }
    }

    public static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return n > 0 ? String(cString: buffer) : nil
    }

    /// このプログラムだけが使っているメモリ（phys_footprint）
    public static func footprintGB(_ pid: Int32) -> Double {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? Double(info.ri_phys_footprint) / 1_073_741_824 : 0
    }

    /// 使った CPU の時間（秒。同じ利用者のものだけ読める）
    static func cpuSeconds(_ pid: Int32) -> Double? {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        var base = mach_timebase_info_data_t()
        guard r == 0, mach_timebase_info(&base) == KERN_SUCCESS, base.denom > 0 else { return nil }
        return Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1e9
    }

    /// Mac や画面を眠らせないようにしているもの（音楽・動画の再生、通話、書き出し、録画など）
    public static func awakePIDs() -> Set<Int32> {
        var ref: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess, let all = ref?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        var found: Set<Int32> = []
        for (pid, list) in all {
            for a in list where (a[kIOPMAssertionLevelKey as String] as? Int ?? 0) != 0 {
                // 音は coreaudiod が代わりに出しているので、頼んだほうを数える
                found.insert((a["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value ?? pid.int32Value)
            }
        }
        return found
    }

    /// 裏で働いているもの：眠らせないようにしているもの ＋ 1 秒のあいだに CPU を 1 つの 20% 以上使ったもの
    public static func workingPIDs() async -> Set<Int32> {
        func times() -> [Int32: Double] {
            var t: [Int32: Double] = [:]
            for p in list() where p.ownedByUser { t[p.pid] = cpuSeconds(p.pid) }
            return t
        }
        let before = times(), start = ProcessInfo.processInfo.systemUptime
        try? await Task.sleep(for: .seconds(1))
        let after = times(), took = max(0.5, ProcessInfo.processInfo.systemUptime - start)
        let busy = after.filter { pid, t in before[pid].map { (t - $0) / took >= 0.2 } ?? false }
        return awakePIDs().union(busy.keys)
    }

    /// 起動のときの引数（同じ利用者のものだけ読める）
    public static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        while i < size, buffer[i] != 0 { i += 1 }   // 実行ファイルの場所
        while i < size, buffer[i] == 0 { i += 1 }   // 区切りの 0
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buffer[i] != 0 { i += 1 }
            args.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    /// まだ動いているか（同じ番号が別のプログラムに使い回されていないかは、場所で確かめる）
    public static func isRunning(_ pid: Int32, path expected: String) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        return path(pid) == expected
    }

    /// pid ファイルに書かれた番号（読めなければ nil）
    public static func pid(file: String) -> Int32? {
        let p = (file as NSString).expandingTildeInPath
        guard let text = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
