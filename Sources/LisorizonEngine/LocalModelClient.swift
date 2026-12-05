import AgentCore
import Foundation
import ProtectionCore
import ServerCore

/// アプリの中のエージェントが、API を通さずにモデルを使う
public struct LocalModelClient: ModelClient {
    public let pool: ModelPool
    public let pacer: @Sendable () -> any Pacer
    public let priority: Priority

    public init(pool: ModelPool, pacer: @escaping @Sendable () -> any Pacer, priority: Priority = .high) {
        self.pool = pool; self.pacer = pacer; self.priority = priority
    }

    public func contextLimit(model: String?, task: TaskKind) async -> Int {
        var name = model
        if name == nil { name = await pool.recent }
        guard let name else { return Engine.maxPrompt }
        return await pool.contextLimit(name, task: task)
    }

    public func complete(_ body: CompletionBody) -> AsyncThrowingStream<ModelEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = try ChatRequest(json: Data(body.json(stream: false).text.utf8))
                    let lease = try await pool.lease(body.model, autoLoad: true)
                    do {
                        request.contextLimit = await pool.contextLimit(lease.engine.name, task: body.task)
                        for try await e in lease.engine.generate(request, pacer: pacer(), priority: priority, owner: "app") {
                            switch e {
                            case .text(let t): continuation.yield(.text(t))
                            case .reasoning(let t): continuation.yield(.reasoning(t))
                            case .toolCalls(let c): continuation.yield(.toolCalls(c))
                            case .finished(let reason, let usage, let speed):
                                continuation.yield(.finished(model: lease.engine.name, reason: reason, promptTokens: usage.prompt, tokensPerSecond: speed))
                            }
                        }
                    } catch { await pool.release(lease); throw error }
                    await pool.release(lease)
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
