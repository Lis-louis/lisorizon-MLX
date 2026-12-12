import Testing
@testable import AgentCore
@testable import ServerCore

@Suite struct ModelSuggestTests {
    typealias M = ModelSuggest.Installed
    func m(_ id: String, _ size: Double, _ chat: Int, _ work: Int) -> M { M(id: id, sizeGB: size, chatContext: chat * 1024, workContext: work * 1024) }
    func mac() -> [M] { [m("gemma-3-12b", 6.7, 4, 4), m("Qwen3-1.7B", 1.0, 32, 64), m("Qwen3-4B", 2.3, 32, 40)] }

    @Test func readsTheRequest() {
        #expect(ModelSuggest.need("じゃんけんを作って", work: false, hasImage: false) == .build)
        #expect(ModelSuggest.need("こんにちは", work: false, hasImage: false) == .quick)
        #expect(ModelSuggest.need("こんにちは", work: true, hasImage: false) == .build)
        #expect(ModelSuggest.need("この 2 つを比較して、どちらがよいか理由も書いて", work: false, hasImage: false) == .think)
        #expect(ModelSuggest.need("x", work: false, hasImage: true) == .vision)
    }
    @Test func picksAModelThatFitsTheTask() {
        // 作る：12B は文脈が足りないので 4B
        #expect(ModelSuggest.suggest(.build, work: true, current: "Qwen3-1.7B", models: mac())?.0 == "Qwen3-4B")
        #expect(ModelSuggest.suggest(.build, work: true, current: "Qwen3-4B", models: mac()) == nil)
        // 短い会話：差が小さければすすめない。12B からは 1.7B
        #expect(ModelSuggest.suggest(.quick, work: false, current: "Qwen3-1.7B", models: mac()) == nil)
        #expect(ModelSuggest.suggest(.quick, work: false, current: "gemma-3-12b", models: mac())?.0 == "Qwen3-1.7B")
        // 画像：読めるものへ
        #expect(ModelSuggest.suggest(.vision, work: false, current: "Qwen3-4B", models: mac())?.0 == "gemma-3-12b")
        // 大きすぎて動かないものはすすめない
        var big = [m("gemma-3-12b", 6.7, 32, 32), m("Qwen3-1.7B", 1.0, 32, 64)]
        #expect(ModelSuggest.suggest(.build, work: true, current: "Qwen3-1.7B", models: big)?.0 == "gemma-3-12b")
        big[0].fits = false
        #expect(ModelSuggest.suggest(.build, work: true, current: "Qwen3-1.7B", models: big) == nil)
    }
    @Test func readsStatus() {
        let s = JSON(text: #"{"id":"a","kind":"chat","size_gb":2.5,"fits":false,"vision":false,"context":{"chat":8192,"work":16384}}"#)!
        #expect(M(status: s) == M(id: "a", sizeGB: 2.5, chatContext: 8192, workContext: 16384, fits: false))
        #expect(M(status: JSON(text: #"{"id":"e","kind":"embedding"}"#)!) == nil)
    }
}
