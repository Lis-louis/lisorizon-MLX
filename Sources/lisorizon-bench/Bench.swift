// 保護の効果を測る。使い方：lisorizon-bench <モデルのフォルダ> <on|on75|gentle|off|halt|close> <秒> <出力.csv>
// off でも、95℃・スワップ 4GB・macOS「かなり熱い」のどれかで必ず終わる。
import Foundation
import LisorizonEngine
import MacSensors
import ProtectionCore
import ServerCore

final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var value: Bool { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}
final class Counter: @unchecked Sendable {
    let lock = NSLock(); var tokens = 0; var peak = 0.0; var loaded = false; var rows = ["sec,chip_c,swap_gb,duty,halted,tokens"]
}

@main struct Bench {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, ["on", "on75", "gentle", "off", "halt", "close"].contains(args[2]), let seconds = Double(args[3]) else {
            print("usage: lisorizon-bench <model> <on|on75|gentle|off|halt|close> <seconds> <out.csv>"); exit(2)
        }
        let sensors = MacSensorReader()
        var settings = args[2] == "gentle" ? ProtectionSettings.gentle : .balanced
        if args[2] == "on75" { settings.startC = 75; settings.slowestC = 85 }
        // halt：低い温度で止め、停止・再開・停止中に閉じることを確かめる
        if args[2] == "halt" { settings = ProtectionSettings(startC: 58, slowestC: 61, haltC: 62, resumeC: 55, minDuty: 0.5, maxRise: 0.1, swapHaltGB: 4, cooldownSeconds: 30, batteryFloorPercent: 10) }
        let fake = Flag()   // close：温度の値だけを 99℃ に見せかける（実際には熱くしない）
        let governor = Governor(settings: settings, read: { var r = sensors.read(); if fake.value { r.chipC = 99 }; return r })
        governor.start()
        defer { governor.stop() }
        let counter = Counter()
        let pacer: any Pacer = args[2] == "off" ? NoPacer() : GovernorPacer(governor)
        @Sendable func save() { let rows = counter.lock.withLock { counter.rows }; try? (rows.joined(separator: "\n") + "\n").write(toFile: args[4], atomically: true, encoding: .utf8) }
        let began = ProcessInfo.processInfo.systemUptime
        let monitor = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        monitor.schedule(deadline: .now(), repeating: 1)
        monitor.setEventHandler { @Sendable in
            let (d, r) = governor.status
            let t = ProcessInfo.processInfo.systemUptime - began
            counter.lock.withLock {
                counter.peak = max(counter.peak, r.chipC ?? 0)
                counter.rows.append(String(format: "%.0f,%.1f,%.2f,%.2f,%d,%d", t, r.chipC ?? -1, r.swapGB ?? -1, d.duty, d.isHalted ? 1 : 0, counter.tokens))
            }
            if (!fake.value && (r.chipC ?? 0) >= 95) || (r.swapGB ?? 0) >= 4 || r.thermal.rawValue >= ThermalLevel.serious.rawValue || r.memory == .critical {
                save(); print("ABORT chip=\(r.chipC ?? -1) swap=\(r.swapGB ?? -1) thermal=\(r.thermal)"); exit(75)
            }
            if t > seconds + 300 { save(); print("TIMEOUT"); exit(76) }
        }
        monitor.resume()
        let engine = try await Engine(name: "bench", directory: URL(fileURLWithPath: args[1]))
        let body = #"{"messages":[{"role":"user","content":"日本の四季について、とても長い文章を書いてください。"}],"max_tokens":4000}"#
        let request = try ChatRequest(json: Data(body.utf8))
        let start = ProcessInfo.processInfo.systemUptime
        var sample = ""
        outer: while ProcessInfo.processInfo.systemUptime - start < seconds {
            for try await event in engine.generate(request, pacer: pacer) {
                switch event {
                case .text(let t), .reasoning(let t):
                    counter.lock.withLock { counter.tokens += 1 }
                    if sample.count < 80 { sample += t }
                case .finished, .toolCalls: break
                }
                if ProcessInfo.processInfo.systemUptime - start >= seconds { break outer }
            }
        }
        if args[2] == "close" {
            // 停止中に、実行中と順番待ちの生成があっても閉じられるか
            let job = Task { for try await _ in engine.generate(request, pacer: pacer) {} }
            let waiting = Task { for try await _ in engine.generate(request, pacer: pacer) {} }
            try await Task.sleep(for: .seconds(3))
            fake.value = true
            try await Task.sleep(for: .seconds(3))
            let halted = governor.decision.isHalted, t = ProcessInfo.processInfo.systemUptime
            await engine.close()
            print(String(format: "closed while halted=%@ in %.1fs", halted ? "yes" : "no", ProcessInfo.processInfo.systemUptime - t))
            _ = try? await job.value; _ = try? await waiting.value
            print("all generations ended")
        }
        await engine.drain()
        let took = ProcessInfo.processInfo.systemUptime - start
        save()
        print(String(format: "protection=%@ chunks=%d chunks/s=%.1f peak=%.1fC", args[2], counter.tokens, Double(counter.tokens) / took, counter.peak))
        print("sample:", sample.replacingOccurrences(of: "\n", with: " "))
    }
}
