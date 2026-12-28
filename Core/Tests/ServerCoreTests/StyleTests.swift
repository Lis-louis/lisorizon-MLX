import Foundation
import Testing
@testable import ServerCore

@Suite struct StyleTests {
    @Test func stepsFollowTheNumberOfImagesWithinLimits() {
        #expect(StylePlan.steps(10, .normal) == 200)
        #expect(StylePlan.steps(5, .light) == 100)
        #expect(StylePlan.steps(100, .strong) == 1_500)
    }
    @Test func triggerWordsAreMadeUpWords() {
        for ok in ["lzstyle", "kirie01"] { #expect(StylePlan.validTrigger(ok)) }
        for bad in ["", "ab", "1abc", "two words", "切り絵", String(repeating: "a", count: 25)] { #expect(!StylePlan.validTrigger(bad)) }
    }
    @Test func theTriggerIsAddedOnlyOnce() {
        let i = StyleInfo(name: "切り絵", trigger: "kirie01", model: "m", images: 10, steps: 200)
        #expect(i.prompt("a cat") == "kirie01 style, a cat")
        #expect(i.prompt("a cat, Kirie01") == "a cat, Kirie01")
        let j = StyleJob(parts: "/p", images: [], output: "/o", trigger: "kirie01", steps: 1)
        #expect(j.caption(StyleImage(path: "", caption: " a cat ")) == "kirie01 style, a cat" && j.caption(StyleImage(path: "", caption: " ")) == "kirie01 style")
        // ほかの学習ソフトの目印は、文に混ぜない
        #expect(j.caption(StyleImage(path: "", caption: "[trigger], a bird\n")) == "kirie01 style, a bird")
    }
    @Test func theTwoKindsOfJobsAreNotMixedUp() throws {
        let s = StyleJob(parts: "/p", images: [StyleImage(path: "/a.png", caption: "a")], output: "/o", trigger: "abc", steps: 3)
        let t = TrainingJob(model: "/m", train: "/t", check: "/c", output: "/o", steps: 1, layers: 1, rank: 1, maxTokens: 1, rate: 1)
        #expect(try JSONDecoder().decode(StyleJob.self, from: Data(s.line.utf8)) == s)
        #expect((try? JSONDecoder().decode(TrainingJob.self, from: Data(s.line.utf8))) == nil && (try? JSONDecoder().decode(StyleJob.self, from: Data(t.line.utf8))) == nil)
    }
    @Test func requestsCanNameAStyle() throws {
        let r = try ImageRequest(json: Data(#"{"prompt":"a","style":"切り絵","style_strength":0.8}"#.utf8))
        #expect(r.style == "切り絵" && r.styleStrength == 0.8)
        #expect(try ImageRequest(json: Data(#"{"prompt":"a"}"#.utf8)).style == nil)
        for bad in [#""style":3"#, #""style":"""#, #""style_strength":3"#, #""style_strength":"x""#] {
            #expect(throws: APIError.self) { try ImageRequest(json: Data("{\"prompt\":\"a\",\(bad)}".utf8)) }
        }
        var job = MediaJob(request: r, model: [:], steps: 4, cfg: 1, seed: 1, folder: URL(fileURLWithPath: "/f"), name: "n")
        #expect(!job.line.contains("styles"))
        job.style = URL(fileURLWithPath: "/s.safetensors")
        #expect(job.line.contains("styles") && job.line.contains("0.8"))
    }
    @Test func onlyFinishedStylesAreListed() throws {
        let f = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), fm = FileManager.default
        defer { try? fm.removeItem(at: f) }
        for n in ["done", "half"] { try fm.createDirectory(at: f.appending(path: n), withIntermediateDirectories: true); try Data().write(to: f.appending(path: "\(n)/style.safetensors")) }
        try JSONEncoder().encode(StyleInfo(name: "x", trigger: "abc", model: "m", images: 5, steps: 100)).write(to: f.appending(path: "done/style.json"))
        #expect(StyleInfo.all(in: f).map(\.info.name) == ["x"])
    }
    @Test func theTrainingPartsAreKeptApartFromTheModels() {
        #expect(MediaCatalog.models(.style).count == 1 && MediaCatalog.models(.image).allSatisfy { $0.kind == .image })
        #expect(MediaCatalog.models(.style)[0].files.allSatisfy { $0.sha256.count == 64 && !$0.name.contains("..") })
    }
}
