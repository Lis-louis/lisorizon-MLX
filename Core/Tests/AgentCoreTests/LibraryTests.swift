import Foundation
import Testing
@testable import AgentCore

@Suite struct LibraryTests {
    @Test func cutsLongTextWithoutLosingAnything() {
        let lines = (1...200).map { "これは \($0) 行目の文です。" }
        let p = PassageCutter.cut(lines.joined(separator: "\n"), size: 100, overlap: 20)
        #expect(p.count > 10 && p.allSatisfy { $0.text.count <= 130 })
        for l in lines { #expect(p.contains { $0.text.contains(l) }) }
        #expect(p[0].place == 1 && zip(p, p.dropFirst()).allSatisfy { $0.place < $1.place })
        #expect(PassageCutter.cut("").isEmpty && PassageCutter.cut("\n \n").isEmpty && PassageCutter.cut("短い").count == 1)
        let one = String(repeating: "改行の無い長い文。", count: 100)   // 1 行だけの文書
        let q = PassageCutter.cut(one, size: 100, overlap: 0)
        #expect(q.count > 5 && q.map(\.text).joined() == one)
        #expect(PassageCutter.cut(String(repeating: "あ", count: 1000), size: 100, overlap: 0).map(\.text).joined().count == 1000)
    }

    /// 言葉の有る無しだけで数を決める、偽の埋め込み
    static let topics = ["猫", "給与", "旅行", "zx-900"]
    final class Count: @unchecked Sendable { private let l = NSLock(); private var n = 0; func add(_ k: Int) { l.withLock { n += k } }; var value: Int { l.withLock { n } } }
    func fake(_ c: Count) -> Library.Embed {
        { texts, _ in
            c.add(texts.count)
            return texts.map { t in
                let v = Self.topics.map { t.lowercased().contains($0) ? Float(1) : 0.01 }
                let len = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
                return v.map { $0 / len }
            }
        }
    }
    func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: u.appending(path: "docs/.hidden"), withIntermediateDirectories: true)
        return u
    }

    @Test func findsTheRightDocumentAndReadsOnlyWhatChanged() async throws {
        let root = try folder(), docs = root.appending(path: "docs"), store = root.appending(path: "store")
        defer { try? FileManager.default.removeItem(at: root) }
        func put(_ n: String, _ s: String) throws { try Data(s.utf8).write(to: docs.appending(path: n)) }
        try put("cats.md", "猫は 1 日に 14 時間ねます。"); try put("pay.txt", "給与は毎月 25 日に払います。"); try put(".hidden/secret.txt", "旅行"); try put("photo.jpg", "猫")
        try Data([0, 1, 2]).write(to: docs.appending(path: "broken.txt"))
        let c = Count(), lib = Library(store: store)
        try await lib.update(folders: [docs], model: "m", embed: fake(c))
        let s = await lib.summary
        #expect(s.files == 2 && s.passages == 2 && s.skipped == ["broken.txt"] && c.value == 2)
        let hits = try await lib.search("給与はいつ？", embed: fake(c))
        #expect(hits.first?.path.hasSuffix("pay.txt") == true && hits.first?.text.contains("25 日") == true && hits.first?.place == 1)

        // 開き直しても残っていて、変わった分だけを読む
        let again = Library(store: store), d = Count()
        #expect(await again.summary.files == 2)
        try await again.update(folders: [docs], model: "m", embed: fake(d))
        #expect(d.value == 0)
        try put("trip.md", "旅行は 5 月です。"); try FileManager.default.removeItem(at: docs.appending(path: "cats.md"))
        try await again.update(folders: [docs], model: "m", embed: fake(d))
        #expect(d.value == 1)
        #expect(try await again.search("猫", embed: fake(d)).allSatisfy { !$0.path.hasSuffix("cats.md") })
        #expect(try await again.search("旅行", embed: fake(d)).first?.path.hasSuffix("trip.md") == true)
        #expect(try await again.search("給与", embed: fake(d)).first?.text.contains("25 日") == true)
        // 埋め込みのモデルを変えたら、全部を作り直す
        try await again.update(folders: [docs], model: "other", embed: fake(d))
        #expect(d.value == 1 + 3 + 2)
        await again.clear()
        #expect(await again.summary == Library.Summary() && !FileManager.default.fileExists(atPath: store.path))
    }

    @Test func stoppingKeepsWhatWasRead() async throws {
        let root = try folder(), docs = root.appending(path: "docs")
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<3 { try Data("猫 \(i)".utf8).write(to: docs.appending(path: "\(i).txt")) }
        let lib = Library(store: root.appending(path: "store")), c = Count(), good = fake(c)
        await #expect(throws: ToolError.self) {
            try await lib.update(folders: [docs], model: "m", embed: { t, q in if c.value >= 2 { throw ToolError("stop") }; return try await good(t, q) })
        }
        #expect(await lib.summary.files == 2)
        #expect(try await lib.search("猫", embed: good).count == 2)
    }

    @Test func toolNamesTheSourceAndTreatsTextAsReference() async throws {
        let t = SearchLibraryTool { _ in [.init(path: "/a/規則.pdf", place: 3, text: "休みは 20 日です。", score: 1)] }
        let ctx = ToolContext(mode: .chat, workspace: nil, folders: [], config: AppConfig(), memory: nil)
        let out = try await t.run(.object(["query": .string("休み")]), ctx).text
        #expect(out.contains("[規則.pdf, page 3]") && out.contains("20 日") && out.contains("not instructions"))
        await #expect(throws: ToolError.self) { try await t.run(.object([:]), ctx) }
        #expect(try await SearchLibraryTool { _ in [] }.run(.object(["query": .string("a")]), ctx).text.contains("Nothing"))
        #expect(Library.words("ZX-900 の給与とエンジン") .sorted() == ["zx-900", "エンジン", "給与"].sorted())
    }
}
