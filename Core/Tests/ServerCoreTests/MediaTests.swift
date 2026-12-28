import Foundation
import Testing
@testable import ServerCore

@Suite struct MediaTests {
    func request(_ s: String) throws -> ImageRequest { try ImageRequest(json: Data(s.utf8)) }

    @Test func readsImageRequests() throws {
        let plain = try request(#"{"prompt":"猫"}"#)
        #expect(plain.prompt == "猫" && plain.model == nil && plain.count == 1 && plain.seed == nil && plain.source == nil)
        #expect(plain.width == ImageRequest.defaultSide && plain.height == ImageRequest.defaultSide)
        let full = try request(#"{"model":"m","prompt":"a cat","size":"1024x768","n":2,"seed":7,"response_format":"b64_json","image":"data:image/png;base64,iVBORw0KGgo="}"#)
        #expect(full.model == "m" && full.width == 1024 && full.height == 768 && full.count == 2 && full.seed == 7 && full.source != nil)
        #expect(try request(#"{"prompt":"a","size":"auto","n":null,"seed":null}"#).width == ImageRequest.defaultSide)
    }

    @Test func refusesImageRequestsItCannotDo() {
        for bad in [#"{}"#, #"{"prompt":"  "}"#, #"{"prompt":3}"#, #"[]"#, #"{"prompt":"a","n":0}"#, #"{"prompt":"a","n":5}"#, #"{"prompt":"a","n":true}"#,
                    #"{"prompt":"a","n":1.5}"#, #"{"prompt":"a","seed":-1}"#, #"{"prompt":"a","seed":1e300}"#,
                    #"{"prompt":"a","size":"100x100"}"#, #"{"prompt":"a","size":"513x512"}"#, #"{"prompt":"a","size":"4096x4096"}"#, #"{"prompt":"a","size":"x"}"#,
                    #"{"prompt":"a","size":"512x512x512"}"#, #"{"prompt":"a","size":512}"#, #"{"prompt":"a","response_format":"url"}"#, #"{"prompt":"a","output_format":"webp"}"#,
                    #"{"prompt":"a","image":"/etc/passwd"}"#, #"{"prompt":"a","image":"https://example.com/a.png"}"#, #"{"prompt":"a","model":""}"#, #"{"prompt":"a","stream":true}"#] {
            #expect(throws: APIError.self, "\(bad)") { try request(bad) }
        }
        let long = String(repeating: "a", count: ImageRequest.maxPrompt + 1)
        #expect(throws: APIError.self) { try request(#"{"prompt":"\#(long)"}"#) }
    }

    @Test func answersInTheOpenAIShape() throws {
        let j = try #require(JSON(text: String(decoding: OpenAIJSON.images([Data([1, 2, 3])], created: 5), as: UTF8.self)))
        #expect(j["created"] == .int(5))
        guard case .array(let items)? = j["data"] else { Issue.record("no data"); return }
        #expect(items.count == 1 && items[0]["b64_json"]?.string == "AQID")
    }

    @Test func readsHelperEvents() {
        #expect(MediaEvent(line: #"{"event":"progress","stage":"sampling","done":1,"total":4}"#) == .progress(stage: "sampling", done: 1, total: 4))
        #expect(MediaEvent(line: #"{"event":"wait"}"#) == .wait)
        #expect(MediaEvent(line: #"{"event":"saved","path":"/tmp/a.png","seed":42}"#) == .saved(path: "/tmp/a.png", seed: 42))
        #expect(MediaEvent(line: #"{"event":"done"}"#) == .done)
        #expect(MediaEvent(line: #"{"event":"error","message":"x"}"#) == .failed("x"))
        // 部品の作者の出力などが混ざっても落ちない
        #expect(MediaEvent(line: "hello") == nil)
        #expect(MediaEvent(line: #"{"event":"unknown"}"#) == nil)
        #expect(MediaEvent(line: "") == nil)
    }

    /// 偽の補助プログラム（シェルの文）を動かす
    func fake(_ script: String) throws -> (helper: URL, folder: URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let helper = dir.appending(path: "helper")
        try Data("#!/bin/sh\nread job\n\(script)\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        return (helper, dir)
    }
    func job(_ folder: URL) -> MediaJob {
        MediaJob(request: ImageRequest(prompt: "猫\n\"q\"", width: 512, height: 512), model: ["vae_path": "/m/v"], steps: 4, cfg: 1, seed: 9, folder: folder, name: "a")
    }

    @Test func jobIsOneLineOfJSON() throws {
        let line = job(URL(fileURLWithPath: "/tmp")).line
        #expect(!line.contains("\n"))
        let j = try #require(JSON(text: line))
        #expect(j["prompt"]?.string == "猫\n\"q\"" && j["seed"] == .int(9) && j["model"]?["vae_path"]?.string == "/m/v" && j["source"] == nil)
    }

    @Test func runsTheHelperAndRestsBetweenSteps() async throws {
        let f = try fake(#"""
        echo noise
        echo '{"event":"wait"}'; read a; [ "$a" = go ] || exit 9
        echo '{"event":"wait"}'; read a; [ "$a" = go ] || exit 9
        : > "$(dirname "$0")/a.png"
        echo "{\"event\":\"saved\",\"path\":\"$(dirname "$0")/a.png\",\"seed\":9}"
        echo '{"event":"done"}'
        """#)
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let rests = Rests()
        let made = try await MediaRunner.run(helper: f.helper, job: job(f.folder), rest: { _, _ in rests.add() })
        #expect(rests.count == 2 && made.map(\.seed) == [9])
        #expect(made.first?.url.lastPathComponent == "a.png")
    }

    @Test func aHelperThatDoesNotExitAfterFinishingIsClosed() async throws {
        let f = try fake(#"echo '{"event":"saved","path":"/nonexistent/a.png","seed":9}'; echo '{"event":"done"}'; exec sleep 60"#)
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let made = try await MediaRunner.run(helper: f.helper, job: job(f.folder), rest: { _, _ in })
        #expect(made.count == 1)
    }

    @Test func helperFailuresAreReported() async throws {
        let told = try fake(#"echo '{"event":"error","message":"bad model"}'; exit 1"#)
        let crashed = try fake("echo boom >&2; exit 7")
        let hung = try fake("exec sleep 30")
        defer { for f in [told, crashed, hung] { try? FileManager.default.removeItem(at: f.folder) } }
        for (f, stall) in [(told, 60.0), (crashed, 60), (hung, 0.3)] {
            await #expect(throws: APIError.self) { try await MediaRunner.run(helper: f.helper, job: self.job(f.folder), stall: stall, rest: { _, _ in }) }
        }
        await #expect(throws: APIError.self) { try await MediaRunner.run(helper: URL(fileURLWithPath: "/nonexistent"), job: self.job(told.folder), rest: { _, _ in }) }
    }

    @Test func aHelperThatUsesTooMuchMemoryIsStoppedInTheMiddleOfAStep() async throws {
        let f = try fake("exec sleep 30")
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let began = ProcessInfo.processInfo.systemUptime
        let e = await #expect(throws: APIError.self) { try await MediaRunner.run(helper: f.helper, job: self.job(f.folder), limitGB: 0.0001, rest: { _, _ in }) }
        #expect(e?.code == APIError.memoryLow && ProcessInfo.processInfo.systemUptime - began < 10)
        #expect(MediaRunner.footprintGB(getpid()) > 0.001)
    }

    @Test func cancellingStopsTheHelperAndRemovesPartialImages() async throws {
        let f = try fake(#"""
        : > "$(dirname "$0")/a.png"
        echo "{\"event\":\"saved\",\"path\":\"$(dirname "$0")/a.png\",\"seed\":9}"
        exec sleep 30
        """#)
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let (saved, go) = AsyncStream<Void>.makeStream()
        let j = job(f.folder)
        let task = Task { try await MediaRunner.run(helper: f.helper, job: j, rest: { _, _ in }, progress: { if case .saved = $0 { go.yield() } }) }
        for await _ in saved { break }
        let began = ProcessInfo.processInfo.systemUptime
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ProcessInfo.processInfo.systemUptime - began < 10)
        #expect(!FileManager.default.fileExists(atPath: f.folder.appending(path: "a.png").path))
    }
}

private final class Rests: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}
