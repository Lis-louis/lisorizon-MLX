import Foundation
import Testing
@testable import ServerCore

@Suite struct TrainingTests {
    @Test func readsTheUsualFormats() {
        let s = TrainingSet(jsonl: """
        {"messages":[{"role":"system","content":"s"},{"role":"user","content":"a"},{"role":"assistant","content":"b"},{"role":"user","content":"c"},{"role":"assistant","content":"d"}]}
        {"prompt":"p","completion":"q"}

        {"instruction":"訳して","input":"cat","output":"猫"}
        {"prompt":"p","completion":"q"}
        not json
        {"messages":[{"role":"user","content":"答えが無い"}]}
        {"messages":[{"role":"robot","content":"x"}]}
        """)
        #expect(s.examples.count == 4 && s.duplicates == 1 && s.badLines == [6, 7, 8])
        #expect(s.examples[0].context.map(\.role) == ["system", "user"] && s.examples[0].answer == "b")
        #expect(s.examples[1].context.count == 4 && s.examples[1].answer == "d")
        #expect(s.examples[3].context[0].content == "訳して\n\ncat")
        let back = TrainingSet(jsonl: String(decoding: TrainingSet.jsonl([s.examples[3]]), as: UTF8.self))
        #expect(back.examples == [s.examples[3]])
    }

    @Test func splitsTheSameWayEveryTimeAndKeepsCheckExamplesOut() {
        let s = TrainingSet((0..<100).map { TrainingExample(context: [.init("user", "q\($0)")], answer: "a\($0)") })
        let a = s.split(), b = TrainingSet(s.examples.reversed()).split()
        #expect(a.check.count == 10 && a.train.count == 90 && Set(a.check).isDisjoint(with: a.train))
        #expect(Set(a.check) == Set(b.check))
        #expect(TrainingSet(Array(s.examples.prefix(5))).split().check.isEmpty)
    }

    @Test func warnsAboutPersonalData() {
        func one(_ t: String) -> Int { TrainingSet([TrainingExample(context: [.init("user", t)], answer: "a")]).personal }
        #expect(one("a.b@example.com に送って") == 1 && one("電話は 03-1234-5678") == 1 && one("1234 5678 1234 5678") == 1)
        #expect(one("2026-12-28 の 10-20 ページ") == 0 && one("こんにちは") == 0)
    }

    @Test func memoryEstimateFollowsWhatWasMeasured() {
        for (tokens, measured) in [(512, 3.76), (1024, 6.60)] {
            let e = TrainingMemory.estimate(modelGB: 0.97, hidden: 2048, vocabulary: 151_936, layers: 16, tokens: tokens)
            #expect(abs(e - measured) / measured < 0.15, "\(tokens): \(e)")
        }
    }

    @Test func adaptersBelongToOneModel() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "adapters-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = dir.appending(path: "base"), a = dir.appending(path: "all/one")
        for d in [base, a, dir.appending(path: "all/broken")] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("{}".utf8).write(to: base.appending(path: "config.json")); try Data(count: 10).write(to: base.appending(path: "model.safetensors"))
        let f = AdapterInfo.fingerprint(base)
        #expect(f == AdapterInfo.fingerprint(base) && f.count == 64)
        try Data(count: 11).write(to: base.appending(path: "model.safetensors"))
        #expect(f != AdapterInfo.fingerprint(base))
        let i = AdapterInfo(name: "one", base: "m", fingerprint: f, examples: 10, steps: 40)
        try JSONEncoder().encode(i).write(to: a.appending(path: AdapterInfo.file))
        #expect(AdapterInfo.all(in: dir.appending(path: "all")).isEmpty)   // 重みが無い
        try Data([1]).write(to: a.appending(path: "adapters.safetensors"))
        #expect(AdapterInfo.all(in: dir.appending(path: "all")).map(\.info.model) == ["m+one"])
        #expect(AdapterInfo.validName("武士 口調-1") && !AdapterInfo.validName("../x") && !AdapterInfo.validName("") && !AdapterInfo.validName(".a") && !AdapterInfo.validName("a/b"))
    }

    @Test func readsTrainingEvents() {
        #expect(MediaEvent(line: #"{"event":"metric","step":5,"loss":1.5,"check":2}"#) == .metric(step: 5, loss: 1.5, check: 2))
        #expect(MediaEvent(line: #"{"event":"metric","step":5,"loss":1.5}"#) == .metric(step: 5, loss: 1.5, check: nil))
        #expect(MediaEvent(line: #"{"event":"sample","question":"q","before":"a","after":"b"}"#) == .sample(question: "q", before: "a", after: "b"))
    }
}
