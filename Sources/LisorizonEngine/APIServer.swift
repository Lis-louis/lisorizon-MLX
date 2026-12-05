import Foundation
import Network
import ProtectionCore
import ServerCore

/// API が使う、アプリの今の様子と設定
public struct ServerContext: Sendable {
    public var pool: ModelPool
    /// 生成の速さを決める
    public var pacer: @Sendable () -> any Pacer
    /// 鍵の一覧・鍵が要るか・名前で読み込むか
    public var access: @Sendable () -> (keys: [APIKey], required: Bool, autoLoad: Bool)
    /// Mac の保護の様子（status で返す）
    public var protection: @Sendable () -> JSON
    public var version: String
    /// Hugging Face からモデルを取り始める（"作者/名前"）
    public var pull: @Sendable (String) async throws -> Void
    /// 取得の様子（status で返す。無ければ null）
    public var download: @Sendable () -> JSON
    public init(pool: ModelPool, pacer: @escaping @Sendable () -> any Pacer, access: @escaping @Sendable () -> (keys: [APIKey], required: Bool, autoLoad: Bool),
                protection: @escaping @Sendable () -> JSON, version: String,
                pull: @escaping @Sendable (String) async throws -> Void = { _ in throw APIError(404, "not supported") },
                download: @escaping @Sendable () -> JSON = { .null }) {
        self.pool = pool; self.pacer = pacer; self.access = access; self.protection = protection; self.version = version
        self.pull = pull; self.download = download
    }
}

/// OpenAI 互換の受け口。この Mac の中だけで待ち受ける。
public final class APIServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lisorizon.http")
    private let port: UInt16
    private let context: ServerContext
    private var listener: NWListener?      // queue の中だけで触る
    private var sessions: [ObjectIdentifier: Session] = [:]   // queue の中だけで触る
    private static let maxConnections = 32
    /// 画像つきの頼みのため、本文は大きめに受ける
    private static let maxBody = 32 * 1024 * 1024

    public init(port: UInt16, context: ServerContext) { self.port = port; self.context = context }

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
        s.connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { @Sendable [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPParser.parse(buffer, maxBody: Self.maxBody) {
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
            let access = context.access()
            let caller = try Access.caller(authorization: r.headers["authorization"], keys: access.keys, required: access.required)
            let pool = context.pool
            switch (r.method, r.path) {
            case ("GET", "/v1/models"):
                let loaded = Set(await pool.loaded.filter { !$0.loading }.map(\.name))
                let list = access.autoLoad ? await pool.models.map { ($0.name, loaded.contains($0.name)) } : loaded.sorted().map { ($0, true) }
                await s.reply(200, OpenAIJSON.models(list))
            case ("POST", "/v1/chat/completions"):
                var chat = try ChatRequest(json: r.body)
                let lease = try await pool.lease(chat.model, autoLoad: access.autoLoad)
                chat.contextLimit = await pool.contextLimit(lease.engine.name, task: chat.task)
                do { try await complete(chat, lease.engine, caller.priority, s) } catch { await pool.release(lease); throw error }
                await pool.release(lease)
            case ("GET", "/api/v1/status"):
                await s.reply(200, OpenAIJSON.data(await status().any as? [String: Any] ?? [:]))
            case ("POST", "/api/v1/models/load"):
                guard caller.canManage else { throw APIError(403, "this API key cannot load or unload models") }
                guard let name = try ManageRequest(json: r.body).model else { throw APIError(400, "model is required") }
                try await pool.load(name)
                await s.reply(200, OpenAIJSON.data(await status().any as? [String: Any] ?? [:]))
            case ("POST", "/api/v1/models/pull"):
                guard caller.canManage else { throw APIError(403, "this API key cannot download models") }
                guard let name = try ManageRequest(json: r.body).model else { throw APIError(400, "model is required (author/name)") }
                try await context.pull(name)
                await s.reply(200, OpenAIJSON.data(["started": true, "model": name]))
            case ("POST", "/api/v1/models/unload"):
                guard caller.canManage else { throw APIError(403, "this API key cannot load or unload models") }
                if let name = try ManageRequest(json: r.body).model { await pool.unload(name) } else { await pool.unloadAll() }
                await s.reply(200, OpenAIJSON.data(await status().any as? [String: Any] ?? [:]))
            default: throw APIError(404, "not found")
            }
        } catch let e as APIError { await s.reply(e.status, OpenAIJSON.error(e)) }
        catch is CancellationError { s.connection.cancel() }
        catch { await s.reply(500, OpenAIJSON.error(APIError(500, "generation failed"))) }
    }

    private func status() async -> JSON {
        let pool = context.pool
        let loaded = await pool.loaded
        var models: [JSON] = []
        for m in await pool.models {
            let l = loaded.first { $0.name == m.name }
            models.append(.object(["id": .string(m.name), "size_gb": .double((m.gb * 10).rounded() / 10), "fits": .bool(await pool.fits(m)),
                                   "state": .string(l == nil ? "not_loaded" : l!.loading ? "loading" : l!.busy ? "busy" : "loaded"),
                                   "vision": .bool(l?.vision ?? false),
                                   "context": .object(["chat": .int(await pool.contextLimit(m.name, task: .chat)),
                                                       "work": .int(await pool.contextLimit(m.name, task: .work))])]))
        }
        return .object(["version": .string(context.version), "protection": context.protection(), "models": .array(models),
                        "recent": (await pool.recent).map { .string($0) } ?? .null,
                        "waiting": .int(await pool.gate.waitingCount), "download": context.download()])
    }

    private func complete(_ chat: ChatRequest, _ engine: Engine, _ priority: Priority, _ s: Session) async throws {
        let id = "chatcmpl-\(UUID().uuidString)", created = Int(Date().timeIntervalSince1970), model = engine.name
        let pacer = context.pacer()
        // 返事を送り始める前に断れるものは断る
        if chat.hasImages && !engine.vision { throw APIError(400, "the model '\(model)' cannot read images") }
        guard chat.stream else {
            var text = "", calls: [FunctionCall] = []
            for try await event in engine.generate(chat, pacer: pacer, priority: priority) {
                switch event {
                case .text(let t): text += t
                case .reasoning: break
                case .toolCalls(let c): calls += c
                case .finished(let reason, let usage, _):
                    await s.reply(200, OpenAIJSON.completion(id: id, model: model, created: created, text: text, finish: reason, usage: usage, toolCalls: calls))
                }
            }
            return
        }
        try await s.send(Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8))
        do {
            try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: ["role": "assistant", "content": ""]))
            for try await event in engine.generate(chat, pacer: pacer, priority: priority) {
                switch event {
                case .text(let t): try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: ["content": t]))
                case .reasoning(let t): try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: ["reasoning_content": t]))
                case .toolCalls(let c): try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: OpenAIJSON.toolCallsDelta(c)))
                case .finished(let reason, let usage, let speed):
                    try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: [:], finish: reason))
                    if chat.includeUsage { try await s.send(OpenAIJSON.usageChunk(id: id, model: model, created: created, usage: usage, tokensPerSecond: speed)) }
                }
            }
            try await s.send(OpenAIJSON.doneEvent)
            s.finish()
        } catch let e as APIError {
            // 送り始めたあとの失敗は、OpenAI と同じく error の出来事として伝える
            do { try await s.send(OpenAIJSON.event(OpenAIJSON.error(e))); s.finish() } catch { s.connection.cancel() }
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
                     401: "Unauthorized", 431: "Request Header Fields Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]
        let head = "HTTP/1.1 \(status) \(names[status] ?? "Error")\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        do { try await send(Data(head.utf8) + body); finish() } catch { connection.cancel() }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var used = false
    func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
}
