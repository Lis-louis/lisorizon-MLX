import Foundation
import Testing
@testable import AgentCore
@testable import ServerCore

@Suite struct TextCallsTests {
    func tools() -> [ToolSpec] {
        func t(_ name: String, _ props: [String], _ req: [String]) -> ToolSpec {
            ToolSpec(name: name, description: "", parameters: .object([
                "type": .string("object"),
                "properties": .object(Dictionary(uniqueKeysWithValues: props.map { ($0, JSON.object([:])) })),
                "required": .array(req.map { .string($0) })]), risk: .read)
        }
        return [t("write_file", ["path", "content"], ["path", "content"]), t("read_file", ["path"], ["path"]), t("update_plan", ["steps"], ["steps"])]
    }
    func args(_ c: FunctionCall) -> JSON { JSON(text: c.arguments) ?? .null }

    @Test func namedJSONBlock() {
        let c = TextCalls.salvage("作ります。\n```json\n{\"tool_name\": \"write_file\", \"parameters\": {\"path\": \"a.txt\", \"content\": \"hi\"}}\n```\n", tools: tools())
        #expect(c.count == 1 && c[0].name == "write_file" && args(c[0])["path"] == .string("a.txt") && c[0].id == "text_call_0")
    }
    @Test func argsOnlyWithRawNewline() {
        let c = TextCalls.salvage("write_fileツールを使用します。\n```json\n{\n  \"path\": \"janken.py\",\n  \"content\": \"print(1)\n  x\"\n}\n```", tools: tools())
        #expect(c.count == 1 && c.first?.name == "write_file")
        #expect(c.first.map(args)?["content"] == .string("print(1)\n  x"))
    }
    @Test func argsOnlyByKeys() {
        let c = TextCalls.salvage("計画です。\n```json\n{\"steps\": [{\"step\": \"a\", \"status\": \"pending\"}]}\n```", tools: tools())
        #expect(c.first?.name == "update_plan")
    }
    @Test func toolCallTag() {
        let c = TextCalls.salvage("<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"x\"}}</tool_call>", tools: tools())
        #expect(c.first?.name == "read_file" && c.first.map(args)?["path"] == .string("x"))
    }
    @Test func pythonStyle() {
        let c = TextCalls.salvage("update_plan(steps=[{'step': 'zz に hi と書く', 'status': 'pending'}])", tools: tools())
        #expect(c.count == 1)
        if case .array(let a)? = c.first.map(args)?["steps"] { #expect(a.first?["status"] == .string("pending")) } else { Issue.record("no steps") }
    }
    @Test func codeIsNotACall() {
        #expect(TextCalls.salvage("```python\nprint('hi')\n```", tools: tools()).isEmpty)
        #expect(TextCalls.salvage("```json\n{\"name\": \"太郎\", \"age\": 3}\n```", tools: tools()).isEmpty)
        #expect(TextCalls.salvage("ふつうの返事です。", tools: tools()).isEmpty)
        #expect(TextCalls.salvage("my_update_plan(steps=[1])", tools: tools()).isEmpty)
    }
    @Test func unfinishedReplies() {
        #expect(AgentRunner.looksUnfinished("では、ファイルを作成します。"))
        #expect(AgentRunner.looksUnfinished("OK. Let me write it."))
        #expect(!AgentRunner.looksUnfinished("できました。python3 main.py で動きます。"))
    }
    @Test func builtinSkillIsPlacedOnce() throws {
        let root = tempDir()
        Skills.installBuiltin(into: root)
        let file = root.appending(path: "build/SKILL.md")
        #expect(Skill.load(root.appending(path: "build"), source: .user)?.name == "build")
        // 消したら戻さない
        try FileManager.default.removeItem(at: root.appending(path: "build"))
        Skills.installBuiltin(into: root)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
