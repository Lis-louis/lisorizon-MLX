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
    /// 保護のため止まっているなら、その理由と、何秒後に試してよいか（新しい頼みはすぐ断り、待たせない）
    public var paused: @Sendable () -> (reason: String, retryAfter: Int)?
    /// Hugging Face からモデルを取り始める（"作者/名前"）
    public var pull: @Sendable (String) async throws -> Void
    /// 取得の様子（status で返す。無ければ null）
    public var download: @Sendable () -> JSON
    /// メモリの空きと、閉じてよい一覧に登録したもの（GET /api/v1/memory）
    public var memory: @Sendable () async -> JSON
    /// 登録したものを閉じてメモリを空ける（要る GB。nil なら登録したものを全部）
    public var reclaim: @Sendable (Double?) async -> JSON
    /// Web を探す・ページを読む（設定で切ってあれば断る）
    public var web: @Sendable (WebRequest) async throws -> JSON
    public init(pool: ModelPool, pacer: @escaping @Sendable () -> any Pacer, access: @escaping @Sendable () -> (keys: [APIKey], required: Bool, autoLoad: Bool),
                protection: @escaping @Sendable () -> JSON, version: String,
                paused: @escaping @Sendable () -> (reason: String, retryAfter: Int)? = { nil },
                pull: @escaping @Sendable (String) async throws -> Void = { _ in throw APIError(404, "not supported") },
                download: @escaping @Sendable () -> JSON = { .null },
                memory: @escaping @Sendable () async -> JSON = { .null },
                reclaim: @escaping @Sendable (Double?) async -> JSON = { _ in .null },
                web: @escaping @Sendable (WebRequest) async throws -> JSON = { _ in throw APIError(404, "not supported") }) {
        self.pool = pool; self.pacer = pacer; self.access = access; self.protection = protection; self.version = version; self.paused = paused
        self.pull = pull; self.download = download; self.memory = memory; self.reclaim = reclaim; self.web = web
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
    /// 同時に受ける頼みの数（アプリごと・全体）
    private let admission = Admission(perCaller: 4, total: 16)
    private let videos = VideoJobs()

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
        Task { [videos] in await videos.removeAll() }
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
                let autoLoad = caller.autoLoad ?? access.autoLoad
                let list = autoLoad ? await pool.models.map { ($0.name, loaded.contains($0.name)) } : loaded.sorted().map { ($0, true) }
                await s.reply(200, OpenAIJSON.models(list.filter { caller.may(use: $0.0) }))
            case ("POST", "/v1/chat/completions"):
                var chat = try ChatRequest(json: r.body)
                if let m = chat.model, !caller.may(use: m) { throw APIError(403, "this API key cannot use the model '\(m)'") }
                if let cap = caller.maxTokens { chat.maxTokens = min(chat.maxTokens ?? cap, cap) }
                try admission.enter(caller.owner)
                defer { admission.leave(caller.owner) }
                // キュー：待っている間（保護で止まっている・モデルの順番待ち）も、ストリームなら知らせを流して接続を保つ
                let alive = chat.stream ? keepAlive(s, model: chat.model) : nil
                defer { alive?.cancel() }
                try await waitWhilePaused()
                let lease = try await pool.lease(chat.model, autoLoad: caller.autoLoad ?? access.autoLoad, fromApp: true, owner: caller.name == nil ? nil : caller.owner)
                do {
                    // 名前を書かずに頼んだときも、使ってよいモデルか確かめる
                    if !caller.may(use: lease.engine.name) { throw APIError(403, "this API key cannot use the model '\(lease.engine.name)'") }
                    chat.contextLimit = await pool.contextLimit(lease.engine.name, task: chat.task)
                    try await complete(chat, lease.engine, caller.priority, caller.owner, s)
                } catch { await pool.release(lease); throw error }
                await pool.release(lease)
            case ("POST", "/v1/embeddings"):
                let req = try EmbeddingRequest(json: r.body)
                try await waitWhilePaused()
                if let m = req.model, !caller.may(use: m) { throw APIError(403, "this API key cannot use the model '\(m)'") }
                try admission.enter(caller.owner)
                defer { admission.leave(caller.owner) }
                let lease = try await pool.leaseEmbedder(req.model, autoLoad: caller.autoLoad ?? access.autoLoad, fromApp: true, owner: caller.name == nil ? nil : caller.owner)
                do {
                    if !caller.may(use: lease.embedder.name) { throw APIError(403, "this API key cannot use the model '\(lease.embedder.name)'") }
                    let result = try await lease.embedder.embed(req.input, priority: caller.priority, owner: caller.owner)
                    let vectors = result.vectors.map { EmbeddingRequest.shorten($0, to: req.dimensions) }
                    await s.reply(200, OpenAIJSON.embeddings(model: lease.embedder.name, vectors: vectors, tokens: result.tokens, base64: req.base64))
                } catch { await pool.release(lease); throw error }
                await pool.release(lease)
            case ("POST", "/v1/images/generations"):
                let req = try ImageRequest(json: r.body)
                if let m = req.model, !caller.may(use: m) { throw APIError(403, "this API key cannot use the model '\(m)'") }
                try admission.enter(caller.owner)
                defer { admission.leave(caller.owner) }
                try await waitWhilePaused()
                let lease = try await pool.leaseImageMaker(req.model, autoLoad: caller.autoLoad ?? access.autoLoad, fromApp: true, owner: caller.name == nil ? nil : caller.owner)
                // 頼んだアプリに渡したら、この Mac には残さない
                let folder = FileManager.default.temporaryDirectory.appending(path: "lisorizon-api-\(UUID().uuidString)", directoryHint: .isDirectory)
                defer { try? FileManager.default.removeItem(at: folder) }
                do {
                    if !caller.may(use: lease.maker.name) { throw APIError(403, "this API key cannot use the model '\(lease.maker.name)'") }
                    let made = try await lease.maker.make(req, into: folder, name: "image", pacer: context.pacer(), priority: caller.priority, owner: caller.owner)
                    await s.reply(200, OpenAIJSON.images(try made.map { try Data(contentsOf: $0.url) }, created: Int(Date().timeIntervalSince1970)))
                } catch { await pool.release(lease); throw error }
                await pool.release(lease)
            case ("POST", "/v1/videos"):
                let req = try VideoRequest(json: r.body)
                let autoLoad = caller.autoLoad ?? access.autoLoad
                guard let model = await pool.models.first(where: { req.model == nil ? $0.kind == .video && caller.may(use: $0.name) : $0.name == req.model }) else {
                    throw APIError(404, req.model.map { "model '\($0)' was not found" } ?? "no video model is on this Mac")
                }
                guard caller.may(use: model.name) else { throw APIError(403, "this API key cannot use the model '\(model.name)'") }
                guard model.kind == .video else { throw APIError(400, "the model '\(model.name)' does not make videos") }
                guard autoLoad else { throw APIError(403, "loading models on request is turned off, so videos cannot be made") }
                let priority = caller.priority, owner = caller.owner, named = caller.name != nil, context = context
                let fitted = try MediaCatalog.model(model.name).map { try req.fitted(to: $0, explicit: true) } ?? req
                let job = try await videos.start(fitted, model: model.name, owner: owner) { [weak self] req, folder, tell in
                    guard let self else { throw CancellationError() }
                    try await self.waitWhilePaused()
                    let lease = try await pool.leaseImageMaker(model.name, kind: .video, autoLoad: true, fromApp: true, owner: named ? owner : nil)
                    do {
                        let made = try await lease.maker.makeVideo(req, into: folder, name: "video", pacer: context.pacer(), priority: priority, owner: owner) { e in
                            if case .progress("sampling", let done, let total) = e, total > 0 { tell(done * 100 / total) }
                        }
                        await pool.release(lease)
                        return made.url
                    } catch { await pool.release(lease); throw error }
                }
                await s.reply(200, job.json(keep: VideoJobs.keepSeconds))
            case ("GET", "/v1/videos"):
                let list = await videos.list(owner: caller.owner).compactMap { try? JSONSerialization.jsonObject(with: $0.json(keep: VideoJobs.keepSeconds)) }
                await s.reply(200, OpenAIJSON.data(["object": "list", "data": list]))
            case (let method, let path) where path.hasPrefix("/v1/videos/"):
                let parts = path.dropFirst("/v1/videos/".count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                switch (method, parts.count) {
                case ("GET", 1): await s.reply(200, try await videos.get(parts[0], owner: caller.owner).json(keep: VideoJobs.keepSeconds))
                case ("DELETE", 1):
                    try await videos.remove(parts[0], owner: caller.owner)
                    await s.reply(200, OpenAIJSON.data(["id": parts[0], "object": "video.deleted", "deleted": true]))
                case ("GET", 2) where parts[1] == "content":
                    let job = try await videos.get(parts[0], owner: caller.owner)
                    guard job.status == .completed, let file = job.file, let data = try? Data(contentsOf: file) else { throw APIError(409, "the video is not ready (\(job.status.rawValue))") }
                    await s.reply(200, data, type: "video/mp4")
                default: throw APIError(404, "not found")
                }
            case ("GET", "/api/v1/status"):
                await s.reply(200, OpenAIJSON.data(await status().any as? [String: Any] ?? [:]))
            case ("POST", "/api/v1/models/load"):
                guard caller.canManage else { throw APIError(403, "this API key cannot load or unload models") }
                guard let name = try ManageRequest(json: r.body).model else { throw APIError(400, "model is required") }
                guard caller.may(use: name) else { throw APIError(403, "this API key cannot use the model '\(name)'") }
                try await waitWhilePaused()
                try await pool.load(name, fromApp: true, owner: caller.name == nil ? nil : caller.owner)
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
            case ("GET", "/api/v1/memory"):
                await s.reply(200, OpenAIJSON.data(await context.memory().any as? [String: Any] ?? [:]))
            case ("POST", "/api/v1/memory/reclaim"):
                // 閉じてよい一覧に登録したものだけ閉じる（つないだアプリが、ほかのアプリを閉じられないように）
                guard caller.canManage else { throw APIError(403, "this API key cannot free memory") }
                let req = try ReclaimRequest(json: r.body)
                await s.reply(200, OpenAIJSON.data(await context.reclaim(req.needGB).any as? [String: Any] ?? [:]))
            case ("POST", "/api/v1/web/search"), ("POST", "/api/v1/web/fetch"):
                let req = try r.path.hasSuffix("search") ? WebRequest(search: r.body) : WebRequest(fetch: r.body)
                try admission.enter(caller.owner)
                defer { admission.leave(caller.owner) }
                await s.reply(200, OpenAIJSON.data(try await context.web(req).any as? [String: Any] ?? [:]))
            default: throw APIError(404, "not found")
            }
        } catch let e as APIError {
            // 順番待ちの知らせでストリームを始めていたら、失敗は error の出来事として伝える
            if await s.streamStarted { await s.streamError(e) } else { await s.reply(e.status, OpenAIJSON.error(e), retryAfter: e.retryAfter) }
        }
        catch is CancellationError { s.connection.cancel() }
        catch {
            if await s.streamStarted { await s.streamError(APIError(500, "generation failed")) } else { await s.reply(500, OpenAIJSON.error(APIError(500, "generation failed"))) }
        }
    }

    private func status() async -> JSON {
        let pool = context.pool
        let loaded = await pool.loaded
        var models: [JSON] = []
        for m in await pool.models {
            let l = loaded.first { $0.name == m.name }
            models.append(.object(["id": .string(m.name), "kind": .string(m.kind.rawValue), "size_gb": .double(((m.kind.isMedia ? PoolPlanner.cost(m.gb) : m.gb) * 10).rounded() / 10), "fits": .bool(await pool.fits(m)),
                                   "state": .string(l == nil ? "not_loaded" : l!.loading ? "loading" : l!.busy ? "busy" : "loaded"),
                                   "vision": .bool(l?.vision ?? false),
                                   "context": .object(["chat": .int(await pool.contextLimit(m.name, task: .chat)),
                                                       "work": .int(await pool.contextLimit(m.name, task: .work))])]))
        }
        return .object(["version": .string(context.version), "protection": context.protection(), "models": .array(models),
                        "recent": (await pool.recent).map { .string($0) } ?? .null,
                        "waiting": .int(await pool.gate.waitingCount),
                        "queue": .array(await pool.queued.map { .object(["model": .string($0.model), "reason": .string($0.reason.rawValue), "waited_s": .int(Int($0.waited)),
                                                                              "need_gb": Self.gb($0.needGB), "free_gb": Self.gb($0.freeGB)]) }),
                        "last_unload": (await pool.lastUnload).map { u in
                            .object(["models": .array(u.models.map { .string($0) }), "reason": .string(u.reason.rawValue), "seconds_ago": .int(Int(Date().timeIntervalSince(u.at)))])
                        } ?? .null,
                        "cooldown_s": .int(Int(await pool.cooldownLeft.rounded(.up))),
                        "requests": .int(admission.running), "download": context.download()])
    }
    private static func gb(_ v: Double?) -> JSON { v.map { .double(($0 * 10).rounded() / 10) } ?? .null }

    /// Mac の保護で止まっている間は、断らずに待つ（キュー）。待ちすぎたら断る
    private func waitWhilePaused() async throws {
        let started = Date()
        if let p = context.paused() { context.pool.log("wait reason=paused why=\(p.reason)") }
        while let p = context.paused() {
            if Date().timeIntervalSince(started) > LoadQueue.maxWait { throw APIError(503, p.reason, code: APIError.protectionPaused, retryAfter: p.retryAfter) }
            try await Task.sleep(for: .seconds(2))
        }
    }

    /// 順番を待っている間、3 秒たったらストリームを始め、10 秒ごとに知らせ（SSE のコメント行）を流す。相手の待ち時間切れを防ぐ
    private func keepAlive(_ s: Session, model: String?) -> Task<Void, Never> {
        let pool = context.pool, paused = context.paused
        return Task {
            let started = Date()
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                let waited = Date().timeIntervalSince(started)
                let (position, reason): (Int, LoadQueue.Reason)
                if paused() != nil { (position, reason) = (1, .protection) }
                else if let q = await pool.queuePosition(model) { (position, reason) = q }
                else { (position, reason) = (await pool.gate.waitingCount + 1, .modelInUse) }
                guard !Task.isCancelled, (try? await s.startStream()) != nil, (try? await s.sendIfStreaming(LoadQueue.keepAlive(reason, position: position, waited: waited))) != nil else { return }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func complete(_ chat: ChatRequest, _ engine: Engine, _ priority: Priority, _ owner: String, _ s: Session) async throws {
        let id = "chatcmpl-\(UUID().uuidString)", created = Int(Date().timeIntervalSince1970), model = engine.name
        let pacer = context.pacer()
        // 返事を送り始める前に断れるものは断る
        if chat.hasImages && !engine.vision { throw APIError(400, "the model '\(model)' cannot read images") }
        guard chat.stream else {
            var text = "", calls: [FunctionCall] = []
            for try await event in engine.generate(chat, pacer: pacer, priority: priority, owner: owner) {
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
        try await s.startStream()
        do {
            try await s.send(OpenAIJSON.chunk(id: id, model: model, created: created, delta: ["role": "assistant", "content": ""]))
            // 生成の順番（ほかの頼みの生成が終わるの）を待つ間も、最初の出来事までは順番待ちの知らせを流し続ける
            var first = true
            for try await event in engine.generate(chat, pacer: pacer, priority: priority, owner: owner) {
                if first { first = false; await s.endWaiting() }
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

    /// ストリームの見出しを送った（順番待ちの知らせか、返事の始まりで）。見出しは 1 度だけ。順番待ちの知らせと返事が混ざらないよう、送るのは 1 つずつ
    private let stream = StreamState()
    var streamStarted: Bool { get async { await stream.started } }
    func startStream() async throws {
        try await stream.once { try await self.send(Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8)) }
    }
    /// 順番待ちの知らせを送る（返事が始まっていたら送らない）
    func sendIfStreaming(_ data: Data) async throws {
        try await stream.whileWaiting { try await self.send(data) }
    }
    /// 返事が始まった：これより後は順番待ちの知らせを送らない
    func endWaiting() async { await stream.endWaiting() }
    func streamError(_ e: APIError) async {
        await stream.endWaiting()
        do { try await send(OpenAIJSON.event(OpenAIJSON.error(e))); try await send(OpenAIJSON.doneEvent); finish() } catch { connection.cancel() }
    }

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
    func reply(_ status: Int, _ body: Data, type: String = "application/json", retryAfter: Int? = nil) async {
        let names = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 409: "Conflict", 411: "Length Required", 413: "Content Too Large",
                     401: "Unauthorized", 429: "Too Many Requests", 431: "Request Header Fields Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]
        let retry = retryAfter.map { "Retry-After: \($0)\r\n" } ?? ""
        let head = "HTTP/1.1 \(status) \(names[status] ?? "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\(retry)Connection: close\r\n\r\n"
        do { try await send(Data(head.utf8) + body); finish() } catch { connection.cancel() }
    }
}

/// ストリームの見出しと、順番待ちの知らせの送り分け
private actor StreamState {
    private(set) var started = false
    private var waiting = true
    func once(_ send: @Sendable () async throws -> Void) async throws {
        guard !started else { return }
        started = true
        try await send()
    }
    func whileWaiting(_ send: @Sendable () async throws -> Void) async throws {
        guard waiting else { return }
        try await send()
    }
    func endWaiting() { waiting = false }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var used = false
    func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
}
