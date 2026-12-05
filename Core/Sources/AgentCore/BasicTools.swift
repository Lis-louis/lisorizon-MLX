import AppKit
import Foundation
import ServerCore

private func schema(_ props: [String: (String, String)], required: [String]) -> JSON {
    .object(["type": .string("object"),
             "properties": .object(props.mapValues { .object(["type": .string($0.0), "description": .string($0.1)]) }),
             "required": .array(required.map { .string($0) })])
}

public struct TimeTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "current_time", description: "Get the current date, time, weekday and time zone.",
                               parameters: schema([:], required: []), risk: .read)
    public func summary(_ a: JSON) -> String { AgentRunner.say("時刻を見る", "Check the time") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd EEEE HH:mm:ss"; f.locale = Locale(identifier: "en_US_POSIX")
        return ToolOutput("\(f.string(from: Date())) (\(TimeZone.current.identifier), UTC\(TimeZone.current.secondsFromGMT() >= 0 ? "+" : "")\(Double(TimeZone.current.secondsFromGMT()) / 3600))")
    }
}

public struct CalculateTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "calculate", description: "Calculate a math expression exactly. Supports + - * / ^ % ( ), sqrt, abs, round, floor, ceil, sin, cos, tan, log (base 10), ln, exp, pi, e.",
                               parameters: schema(["expression": ("string", "For example: (1200 * 1.1) / 3")], required: ["expression"]), risk: .read)
    public func summary(_ a: JSON) -> String { AgentRunner.say("計算する", "Calculate") + "：" + (a["expression"]?.string ?? "") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let e = a["expression"]?.string else { throw ToolError("expression is required.") }
        let v = try Calculator.evaluate(e)
        return ToolOutput(Calculator.format(v))
    }
}

/// 四則と関数だけを読む。式を実行しない
public enum Calculator {
    public static func evaluate(_ text: String) throws -> Double {
        var p = Parser(Array(text.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: ",", with: "").lowercased()))
        let v = try p.expression()
        p.skip()
        guard p.i == p.c.count else { throw ToolError("Could not read the expression near position \(p.i + 1).") }
        guard v.isFinite else { throw ToolError("The result is not a finite number.") }
        return v
    }
    public static func format(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        let s = String(format: "%.12g", v)
        return s
    }
    struct Parser {
        let c: [Character]; var i = 0; var depth = 0
        init(_ c: [Character]) { self.c = c }
        mutating func skip() { while i < c.count, c[i].isWhitespace { i += 1 } }
        mutating func eat(_ ch: Character) -> Bool { skip(); if i < c.count, c[i] == ch { i += 1; return true }; return false }
        mutating func expression() throws -> Double {
            depth += 1; defer { depth -= 1 }
            guard depth < 100 else { throw ToolError("The expression is too deeply nested.") }
            var v = try term()
            while true {
                if eat("+") { v += try term() } else if eat("-") { v -= try term() } else { return v }
            }
        }
        mutating func term() throws -> Double {
            var v = try power()
            while true {
                if eat("*") { v *= try power() }
                else if eat("/") { let d = try power(); guard d != 0 else { throw ToolError("Division by zero.") }; v /= d }
                else if eat("%") { let d = try power(); guard d != 0 else { throw ToolError("Division by zero.") }; v = v.truncatingRemainder(dividingBy: d) }
                else { return v }
            }
        }
        mutating func power() throws -> Double {
            let b = try unary()
            if eat("^") { return pow(b, try power()) }
            return b
        }
        mutating func unary() throws -> Double {
            if eat("-") { return -(try unary()) }
            if eat("+") { return try unary() }
            return try atom()
        }
        mutating func atom() throws -> Double {
            skip()
            if eat("(") { let v = try expression(); guard eat(")") else { throw ToolError("Missing ).") }; return v }
            let start = i
            if i < c.count, c[i].isNumber || c[i] == "." {
                while i < c.count, c[i].isNumber || c[i] == "." { i += 1 }
                if i < c.count, c[i] == "e", i + 1 < c.count, c[i + 1].isNumber || c[i + 1] == "-" || c[i + 1] == "+" {
                    i += 2; while i < c.count, c[i].isNumber { i += 1 }
                }
                guard let v = Double(String(c[start..<i])) else { throw ToolError("Bad number.") }
                return v
            }
            while i < c.count, c[i].isLetter { i += 1 }
            let name = String(c[start..<i])
            switch name {
            case "pi": return Double.pi
            case "e": return M_E
            case "": throw ToolError("Expected a number at position \(i + 1).")
            default: break
            }
            guard eat("(") else { throw ToolError("Unknown name: \(name)") }
            let x = try expression()
            guard eat(")") else { throw ToolError("Missing ).") }
            switch name {
            case "sqrt": return x.squareRoot()
            case "abs": return abs(x)
            case "round": return x.rounded()
            case "floor": return x.rounded(.down)
            case "ceil": return x.rounded(.up)
            case "sin": return sin(x)
            case "cos": return cos(x)
            case "tan": return tan(x)
            case "log": return log10(x)
            case "ln": return log(x)
            case "exp": return exp(x)
            default: throw ToolError("Unknown function: \(name)")
            }
        }
    }
}

public struct RememberTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "remember", description: "Save a short fact about the user for future conversations (only when the user asks you to remember something, or clearly would want it kept). The user must approve.",
                               parameters: schema(["text": ("string", "The fact to remember, in one short sentence.")], required: ["text"]), risk: .memory)
    public func summary(_ a: JSON) -> String { AgentRunner.say("覚える", "Remember") + "：" + (a["text"]?.string ?? "") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let t = a["text"]?.string, !t.isEmpty else { throw ToolError("text is required.") }
        guard let m = ctx.memory else { throw ToolError("Memory is turned off.") }
        try m.add(t)
        return ToolOutput("Remembered.")
    }
}

public struct ClipboardReadTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "clipboard_read", description: "Read the text on the clipboard.", parameters: schema([:], required: []), risk: .personal)
    public func summary(_ a: JSON) -> String { AgentRunner.say("クリップボードを読む", "Read the clipboard") }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        let t = await MainActor.run { NSPasteboard.general.string(forType: .string) }
        return ToolOutput(t.map { String($0.prefix(20_000)) } ?? "(the clipboard has no text)")
    }
}

public struct ClipboardWriteTool: AgentTool {
    public init() {}
    public let spec = ToolSpec(name: "clipboard_write", description: "Put text on the clipboard so the user can paste it.",
                               parameters: schema(["text": ("string", "Text to copy.")], required: ["text"]), risk: .write)
    public func summary(_ a: JSON) -> String { AgentRunner.say("クリップボードに入れる", "Copy to the clipboard") + "：" + String((a["text"]?.string ?? "").prefix(60)) }
    public func run(_ a: JSON, _ ctx: ToolContext) async throws -> ToolOutput {
        guard let t = a["text"]?.string else { throw ToolError("text is required.") }
        await MainActor.run { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string) }
        return ToolOutput("Copied.")
    }
}
