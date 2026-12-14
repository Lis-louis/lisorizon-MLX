import Foundation
import Testing
@testable import ServerCore

/// 読み込みの待ち・降ろしの記録（2026-12-13：8081 は動いているのに、何を待っているのかが分からなかった）
@Suite struct ModelLogTests {
    func temp() -> URL { FileManager.default.temporaryDirectory.appending(path: "model-log-\(UUID().uuidString)/models.log") }

    @Test func lines() {
        #expect(ModelLog.waiting("gpt-oss", .memory, needGB: 14.88, freeGB: 14.5) == "wait model=gpt-oss reason=memory need_gb=14.9 free_gb=14.5")
        #expect(ModelLog.waiting("gpt-oss", .modelInUse, needGB: nil, freeGB: nil) == "wait model=gpt-oss reason=model_in_use")
        #expect(ModelLog.loaded("a", waited: 300.4, took: 10.9, freeGB: 2.04) == "load model=a waited_s=300 took_s=10 free_gb=2.0")
        #expect(ModelLog.unloaded(LastUnload(models: ["a", "b"], reason: .memoryPressure, detail: "free_gb=1.9", at: Date())) == "unload model=a,b reason=memory_pressure free_gb=1.9")
    }
    @Test func appendsAndKeepsOnePrevious() throws {
        let log = ModelLog(url: temp(), maxBytes: 120)
        defer { try? FileManager.default.removeItem(at: log.url.deletingLastPathComponent()) }
        for i in 0..<10 { log.write("line \(i)\nx") }
        log.flush()
        let now = try String(contentsOf: log.url, encoding: .utf8), old = try String(contentsOf: log.previous, encoding: .utf8)
        #expect(log.previous.lastPathComponent == "models.1.log")
        #expect(now.contains("line 9 x\n") && now.utf8.count <= 120 && old.utf8.count <= 120)
        let mode = try FileManager.default.attributesOfItem(atPath: log.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
    @Test func protectiveReasons() {
        for r in [UnloadReason.memoryPressure, .swapping, .swapGrew, .protection] { #expect(r.isProtective) }
        for r in [UnloadReason.idle, .replaced, .requested] { #expect(!r.isProtective) }
    }
}
