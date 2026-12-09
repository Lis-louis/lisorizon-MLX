import Foundation
import MacSensors
import ProtectionCore

// `sensor-check processes`：メモリを空ける候補の読み取りを確かめる（何も閉じない）
if CommandLine.arguments.dropFirst().first == "processes" {
    let list = MacProcesses.list()
    print("動いているプログラム \(list.count) 個・自分のもの \(list.filter(\.ownedByUser).count) 個")
    for p in list.filter(\.ownedByUser).sorted(by: { $0.footprintGB > $1.footprintGB }).prefix(12) {
        print(String(format: "%6d %6.2f GB  守る=%@  %@", p.pid, p.footprintGB,
                     MemoryReclaim.isProtected(p, selfPID: getpid(), protected: MemoryReclaim.Settings.defaultProtected) ? "はい" : "いいえ", p.path))
    }
    if let pid = list.first(where: { $0.name.hasPrefix("python") && $0.ownedByUser })?.pid { print("引数：", MacProcesses.arguments(pid) ?? []) }
    exit(0)
}
let sensors = MacSensorReader()
for _ in 0..<3 { print(sensors.read()); Thread.sleep(forTimeInterval: 1) }
