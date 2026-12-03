import Foundation
import Network
import ProtectionCore
import ServerCore

/// OpenAI 互換の受け口。この Mac の中だけで待ち受ける。
public final class APIServer: @unchecked Sendable {
    public typealias Provider = @Sendable () async -> (engine: Engine, pacer: any Pacer)?
    private let queue = DispatchQueue(label: "lisorizon.http")
    private let port: UInt16
    private let provider: Provider
    private var listener: NWListener?      // queue の中だけで触る
    private var sessions: [ObjectIdentifier: Session] = [:]   // queue の中だけで触る
    private static let maxConnections = 32

    public init(port: UInt16, provider: @escaping Provider) { self.port = port; self.provider = provider }

    public func start() async throws {
        guard let p = NWEndpoint.Port(rawValue: port), port >= 1024 else { throw APIError(400, "invalid port") }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: p)
        let l = try NWListener(using: parameters)
        let once = Once()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            l.stateUpdateHandler = { @Sendable state in
                switch state {
                case .ready: if once.first() { c.resume() }
                case .failed(let e), .waiting(let e): if once.first() { l.cancel(); c.resume(throwing: e) }
                case .cancelled: if once.first() { c.resume(throwing: CancellationError()) }
                default: break
                }
            }
            l.newConnectionHandler = { @Sendable [weak self] connection in self?.accept(connection) }
            l.start(queue: queue)
        }
        queue.sync { listener = l }
    }
    public func stop() {
        queue.sync {
            listener?.cancel(); listener = nil
            for s in sessions.values { s.task?.cancel(); s.connection.cancel() }
        }
    }

    private func accept(_ c: NWConnection) {
        guard sessions.count < Self.maxConnections else { c.cancel(); return }
        let session = Session(c)
        sessions[ObjectIdentifier(session)] = session
        let once = Once()
        c.stateUpdateHandler = { @Sendable [weak self] state in
            switch state {
            case .failed, .cancelled:
                guard once.first() else { return }
                session.task?.cancel()
                self?.sessions[ObjectIdentifier(session)] = nil
                c.stateUpdateHandler = nil
            default: break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { if session.task == nil { c.cancel() } }   // 送りかけの接続を残さない
        receive(session, Data())
    }

    private func receive(_ s: Session, _ buffer: Data) {
        s.connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { @Sendable [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPParser.parse(buffer) {
            case .needMore:
                if complete || error != nil { s.connection.cancel() } else { self.receive(s, buffer) }
            case .bad(let status, let message):
                s.task = Task { await s.reply(status, OpenAIJSON.error(APIError(status, message))) }
            case .done(let request):
                s.task = Task { await self.handle(request, s) }
                self.watchForClose(s)
            }
        }
    }
    /// 相手が切ったら生成をやめる
    private func watchForClose(_ s: Session) {
        s.connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { @Sendable [weak self] _, _, complete, error in
            if error != nil || complete { s.connection.cancel() } else { self?.watchForClose(s) }
        }
    }

    private func handle(_ r: HTTPRequest, _ s: Session) async {
        do {
            if let why = RequestGuard.rejection(r, port: port) { throw APIError(403, why) }
            switch (r.method, r.path) {
            case ("GET", "/v1/models"):
                await s.reply(200, OpenAIJSON.models(await provider().map { [$0.engine.name] } ?? []))
            case ("POST", "/v1/chat/completions"):
                let chat = try ChatRequest(json: r.body)
                guard let (engine, pacer) = await provider() else { throw APIError(503, "no model is loaded") }
                if let wanted = chat.model, wanted != engine.name { throw APIError(404, "model '\(wanted)' is not loaded; loaded model: '\(engine.name)'") }
                try await complete(chat, engine, pacer, s)
            default: throw APIError(404, "not found")
            }
        } catch let e as APIError { await s.reply(e.status, OpenAIJSON.error(e)) }
        catch is CancellationError { s.connection.cancel() }
        catch { await s.reply(500, OpenAIJSON.error(APIError(500, "generation failed"))) }
    }

    private func complete(_ chat: ChatRequest, _ engine: Engine, _ pacer: any Pacer, _ s: Session) async throws {
        let id = "chatcmpl-\(UUID().uuidString)", created = Int(Date().timeIntervalSince1970), model = engine.name
        guard chat.stream else {
            var text = ""
            for try await event in engine.generate(chat, pacer: pacer) {
                switch event {
                case .text(let t): text += t
                case .reasoning: break
                case .finished(let reason, let usage, _):
                    await s.reply(200, OpenAIJSON.completion(id: id, model: model, created: created, text: text, finish: reason, usage: usage))
                }
            }
            return
        }
        try await s.send(Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8))
        do {
            try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: ["role": "assistant", "content": ""]))
            for try await event in engine.generate(chat, pacer: pacer) {
                switch event {
                case .text(let t): try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: ["content": t]))
                case .reasoning(let t): try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: ["reasoning_content": t]))
                case .finished(let reason, let usage, _):
                    try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: [:], finish: reason))
                    if chat.includeUsage { try await s.send(OpenAIJSON.usageChunk(id: id, model: model, created: created, usage: usage)) }
                }
            }
            try await s.send(OpenAIJSON.doneEvent)
            s.finish()
        } catch { s.connection.cancel() }
    }
}

private final class Session: @unchecked Sendable {
    let connection: NWConnection
    private let lock = NSLock()
    private var stored: Task<Void, Never>?
    var task: Task<Void, Never>? { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    init(_ c: NWConnection) { connection = c }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { @Sendable e in
                if let e { c.resume(throwing: e) } else { c.resume() }
            })
        }
    }
    /// 送り終えたことを伝え、相手が受け取る時間を置いてから閉じる（すぐ切ると最後の分が届かないことがある）
    func finish() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [connection] in connection.cancel() }
    }
    func reply(_ status: Int, _ body: Data) async {
        let names = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 411: "Length Required", 413: "Content Too Large",
                     431: "Request Header Fields Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]
        let head = "HTTP/1.1 \(status) \(names[status] ?? "Error")\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        do { try await send(Data(head.utf8) + body); finish() } catch { connection.cancel() }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var used = false
    func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
}
