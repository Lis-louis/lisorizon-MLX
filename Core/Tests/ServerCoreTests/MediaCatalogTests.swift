import CryptoKit
import Foundation
import Testing
@testable import ServerCore

/// ネットにつながず、決めた中身を返す相手
private final class FakeHub: URLProtocol, @unchecked Sendable {
    static let body = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    static let ranges = Seen()
    final class Seen: @unchecked Sendable {
        private let lock = NSLock(); private var all: [String] = []
        func add(_ s: String) { lock.withLock { all.append(s) } }
        func has(_ s: String) -> Bool { lock.withLock { all.contains(s) } }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path, range = request.value(forHTTPHeaderField: "Range")
        if let range { Self.ranges.add(path + " " + range) }
        var body = Self.body, code = 200
        if path == "/missing" { code = 404; body = Data() }
        if path == "/wrong" { body[5] ^= 1 }
        if let range, path != "/norange", let from = Int(range.dropFirst(6).dropLast()) { body = body.dropFirst(from); code = 206 }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct MediaCatalogTests {
    let models = FileManager.default.temporaryDirectory.appending(path: "catalog-\(UUID().uuidString)", directoryHint: .isDirectory)
    let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeHub.self]; return URLSession(configuration: c) }()
    func model(_ path: String) -> MediaModel {
        let sha = SHA256.hash(data: FakeHub.body).map { String(format: "%02x", $0) }.joined()
        return MediaModel(id: "m", license: "MIT", files: [MediaFile(key: "vae_path", url: URL(string: "https://hub.invalid/\(path)")!, name: "a.gguf", bytes: Int64(FakeHub.body.count), sha256: sha)], steps: 4, cfg: 1, memoryGB: 1)
    }
    func file(_ name: String) -> URL { models.appending(path: "media/m/\(name)") }

    @Test func catalogIsWellFormed() {
        #expect(Set(MediaCatalog.models.map(\.id)).count == MediaCatalog.models.count)
        for m in MediaCatalog.models {
            #expect(Set(m.files.map(\.key)).count == m.files.count && Set(m.files.map(\.name)).count == m.files.count)
            for f in m.files {
                #expect(f.url.scheme == "https" && f.sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil && f.bytes > 0)
                #expect(f.url.path.contains(/\/[0-9a-f]{40}\//))   // 版を固定してある
            }
        }
    }

    @Test func measuredMemoryIsCountedOnce() {
        for m in MediaCatalog.models { #expect(abs(PoolPlanner.cost(PoolPlanner.size(measuredGB: m.memoryGB)) - m.memoryGB) < 0.001) }
    }

    @Test func downloadsAndInstalls() async throws {
        defer { try? FileManager.default.removeItem(at: models) }
        let m = model("ok")
        #expect(!m.isInstalled(in: models))
        try await MediaDownloader.fetch(m, into: models, session: session)
        #expect(m.isInstalled(in: models))
        #expect(try Data(contentsOf: file("a.gguf")) == FakeHub.body)
        #expect(!FileManager.default.fileExists(atPath: file("a.gguf.part").path))
        #expect(m.paths(in: models)["vae_path"] == file("a.gguf").path)
    }

    @Test(arguments: ["resume", "norange"]) func continuesFromWhereItStopped(_ path: String) async throws {
        defer { try? FileManager.default.removeItem(at: models) }
        try FileManager.default.createDirectory(at: file(""), withIntermediateDirectories: true)
        try FakeHub.body.prefix(1_000).write(to: file("a.gguf.part"))
        try await MediaDownloader.fetch(model(path), into: models, session: session)
        #expect(FakeHub.ranges.has("/\(path) bytes=1000-"))
        #expect(try Data(contentsOf: file("a.gguf")) == FakeHub.body)
    }

    @Test func refusesDamagedFilesAndMissingOnes() async throws {
        defer { try? FileManager.default.removeItem(at: models) }
        for path in ["wrong", "missing"] {
            await #expect(throws: APIError.self) { try await MediaDownloader.fetch(self.model(path), into: self.models, session: self.session) }
            #expect(!model(path).isInstalled(in: models))
        }
        #expect(!FileManager.default.fileExists(atPath: file("a.gguf.part").path))
    }

    @Test func refusesWhenTheDiskIsNearlyFull() async throws {
        defer { try? FileManager.default.removeItem(at: models) }
        await #expect(throws: APIError.self) { try await MediaDownloader.fetch(self.model("ok"), into: self.models, session: self.session, free: 1_000_000) }
    }
}
