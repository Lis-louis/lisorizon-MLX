import Foundation
import Testing
@testable import ServerCore

@Suite struct VideoTests {
    func request(_ s: String) throws -> VideoRequest { try VideoRequest(json: Data(s.utf8)) }

    @Test func readsVideoRequests() throws {
        let plain = try request(#"{"prompt":" 猫 "}"#)
        #expect(plain == VideoRequest(prompt: "猫") && plain.size == VideoRequest.defaultSize && plain.frames == 49)
        let full = try request(#"{"model":"m","prompt":"a","size":"704x1280","seconds":"4","seed":7}"#)
        #expect(full.model == "m" && full.width == 704 && full.height == 1280 && full.seconds == 4 && full.seed == 7 && full.frames == 97)
        #expect(try request(#"{"prompt":"a","seconds":3}"#).seconds == 3)
        for s in VideoRequest.sizes { let r = VideoRequest(prompt: "a", size: s); #expect(r.width % 32 == 0 && r.height % 32 == 0) }
    }

    @Test func refusesVideoRequestsItCannotDo() {
        for bad in ["[]", "{}", #"{"prompt":" "}"#, #"{"prompt":"a","size":"1920x1080"}"#, #"{"prompt":"a","size":"640x368"}"#, #"{"prompt":"a","size":480}"#, #"{"prompt":"a","seconds":0}"#, #"{"prompt":"a","seconds":"60"}"#,
                    #"{"prompt":"a","seconds":1.5}"#, #"{"prompt":"a","seconds":true}"#, #"{"prompt":"a","seed":-1}"#, #"{"prompt":"a","model":""}"#, #"{"prompt":"a","input_reference":"x"}"#] {
            #expect(throws: APIError.self, "\(bad)") { try request(bad) }
        }
    }

    @Test func readsAStartingImage() throws {
        let png = "data:image/png;base64," + Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]).base64EncodedString()
        #expect(try request(#"{"prompt":"a","input_reference":"\#(png)"}"#).source?.count == 9)
        #expect(try request(#"{"prompt":"a","input_reference":{"image_url":"\#(png)"}}"#).source?.count == 9)
        #expect(throws: APIError.self) { try request(#"{"prompt":"a","input_reference":{"file_id":"x"}}"#) }
    }

    @Test func estimatesFollowWhatWasMeasured() {
        for (w, h, f, step) in [(832, 480, 33, 14.1), (1280, 704, 33, 27.0), (832, 480, 81, 28.6), (1280, 704, 81, 85.6)] {
            let got = (VideoEstimate.seconds(width: w, height: h, frames: f, steps: 3) - 24) / 3
            #expect(abs(got - step) / step < 0.15, "\(w)x\(h) \(f): \(got)")
        }
    }

    @Test func videoJobsTellTheHelperTheFrames() throws {
        let r = VideoRequest(prompt: "a")
        let j = MediaJob(request: ImageRequest(prompt: r.prompt, width: r.width, height: r.height), model: [:], steps: 3, cfg: 1, seed: 1, folder: URL(fileURLWithPath: "/tmp"), name: "v",
                         video: .init(frames: r.frames, fps: VideoRequest.fps, method: "lcm", sigmas: [1, 0.5, 0]))
        let o = try #require(JSON(text: j.line))
        #expect(o["frames"] == .int(49) && o["fps"] == .int(24) && o["method"]?.string == "lcm" && o["sigmas"] == .array([.int(1), .double(0.5), .int(0)]))
    }

    func wait(_ jobs: VideoJobs, _ id: String, _ owner: String) async throws -> VideoJob {
        for _ in 0..<500 { let j = try await jobs.get(id, owner: owner); if j.finished != nil { return j }; try await Task.sleep(for: .milliseconds(10)) }
        throw APIError(500, "did not finish")
    }

    @Test func aJobRunsInTheBackgroundAndOnlyItsOwnerSeesIt() async throws {
        let jobs = VideoJobs()
        let j = try await jobs.start(VideoRequest(prompt: "a"), model: "m", owner: "A") { _, folder, tell in
            tell(40)
            let u = folder.appending(path: "video.mp4"); try Data([1]).write(to: u); return u
        }
        #expect(j.status == .queued && j.id.hasPrefix("video_"))
        let done = try await wait(jobs, j.id, "A")
        #expect(done.status == .completed && done.progress == 100)
        let file = try #require(done.file)
        #expect(FileManager.default.fileExists(atPath: file.path))
        let o = try #require(JSON(text: String(decoding: done.json(keep: 60), as: UTF8.self)))
        #expect(o["object"]?.string == "video" && o["seconds"]?.string == "2" && o["status"]?.string == "completed")
        await #expect(throws: APIError.self) { try await jobs.get(j.id, owner: "B") }
        await #expect(throws: APIError.self) { try await jobs.remove(j.id, owner: "B") }
        #expect(await jobs.list(owner: "B").isEmpty)
        try await jobs.remove(j.id, owner: "A")
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func failuresAndLimitsAndExpiry() async throws {
        let jobs = VideoJobs(keep: 0)
        let failing = VideoJobs()
        let f = try await failing.start(VideoRequest(prompt: "a"), model: "m", owner: "A") { _, _, _ in throw APIError(503, "no memory") }
        let r = try await wait(failing, f.id, "A")
        #expect(r.status == .failed && r.error == "no memory")
        for _ in 0..<VideoJobs.maxPerOwner { _ = try await jobs.start(VideoRequest(prompt: "a"), model: "m", owner: "A") { _, f, _ in try await Task.sleep(for: .seconds(60)); return f } }
        await #expect(throws: APIError.self) { try await jobs.start(VideoRequest(prompt: "a"), model: "m", owner: "A") { _, f, _ in f } }
        let other = try await jobs.start(VideoRequest(prompt: "a"), model: "m", owner: "B") { _, f, _ in f }   // ほかのアプリは待たされない
        try await Task.sleep(for: .milliseconds(200))
        await #expect(throws: APIError.self) { try await jobs.get(other.id, owner: "B") }   // 期限が過ぎた
        let began = ProcessInfo.processInfo.systemUptime
        await jobs.removeAll()   // 作っている途中のものも止まる
        #expect(ProcessInfo.processInfo.systemUptime - began < 10)
    }
}

/// 音つきの動画（MiniMax H3）は、使える大きさ・長さ・コマ数がちがう
@Suite struct TrialVideoTests {
    let h3 = MediaCatalog.model("MiniMax-H3")!, wan = MediaCatalog.models(.video)[0]
    func request(_ s: String) throws -> VideoRequest { try VideoRequest(json: Data(s.utf8)) }

    @Test func isNeverTheDefaultAndNeedsTerms() {
        #expect(wan.id != h3.id && wan.terms == nil && h3.terms != nil)
        #expect(MediaCatalog.models(.video).map(\.id).sorted().first == wan.id)   // 名前を言わない頼みは、名前順で最初のものを使う
    }
    @Test func framesFitEachModel() {
        #expect(h3.frames(1) == 22 && h3.frames(2) == 56 && wan.frames(2) == 49)
    }
    @Test func fitsWhatWasNotAskedFor() throws {
        let r = try request(#"{"prompt":"a"}"#).fitted(to: h3, explicit: true)
        #expect(r.size == "960x544" && r.seconds == 1)
        #expect(try VideoRequest(prompt: "a", size: "480x832").fitted(to: h3).size == "544x960")
        #expect(try request(#"{"prompt":"a"}"#).fitted(to: wan, explicit: true).size == VideoRequest.defaultSize)
    }
    @Test func refusesWhatTheModelCannotMake() throws {
        for (body, m) in [(#"{"prompt":"a","size":"832x480"}"#, h3), (#"{"prompt":"a","seconds":5}"#, h3), (#"{"prompt":"a","size":"960x544"}"#, wan)] {
            #expect(throws: APIError.self) { try request(body).fitted(to: m, explicit: true) }
        }
        #expect(throws: APIError.self) { try VideoRequest(prompt: "a", source: Data([1])).fitted(to: h3) }
    }
}
