import AgentCore
import Foundation
import LisorizonEngine
import ProtectionCore
import ServerCore
import SwiftUI

/// 資料の索引を、埋め込みのモデルで作り、会話の道具から探せるようにする
@MainActor @Observable final class LibraryKeeper {
    /// まだ埋め込みのモデルが無いときにすすめるもの（0.4 GB・Apache-2.0）
    static let suggestedModel = "mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ"

    private(set) var summary = Library.Summary()
    /// 読み込んでいる途中なら、その進み具合
    private(set) var progress: Library.Progress?
    var problem: String?
    @ObservationIgnored private let library = Library()
    @ObservationIgnored private let pool: ModelPool
    @ObservationIgnored private let governor: Governor
    @ObservationIgnored private var job: Task<Void, any Error>?

    init(pool: ModelPool, governor: Governor) {
        self.pool = pool; self.governor = governor
        Task { summary = await library.summary }
    }

    private static func embed(_ pool: ModelPool, _ model: String, _ governor: Governor, _ priority: Priority) -> Library.Embed {
        { texts, query in
            let lease = try await pool.leaseEmbedder(model, autoLoad: true)
            do {
                // Qwen3-Embedding は、探す言葉の前に頼みの説明を付ける作り
                let input = query && model.lowercased().contains("qwen3-embedding")
                    ? texts.map { "Instruct: Given a question, retrieve passages from the user's documents that answer it\nQuery:" + $0 } : texts
                let began = ProcessInfo.processInfo.systemUptime
                let v = try await lease.embedder.embed(input, priority: priority, owner: "library").vectors
                await pool.release(lease)
                let work = ProcessInfo.processInfo.systemUptime - began
                // 熱くなったら、ひとまとまりごとに休む
                await Task.detached { GovernorPacer(governor).rest(afterWork: work, cancelled: { Task.isCancelled }) }.value
                return v
            } catch { await pool.release(lease); throw error }
        }
    }

    private func model() async throws -> String {
        guard let m = await pool.models.first(where: { $0.kind == .embedding })?.name else {
            throw ToolError(L("資料を読むための埋め込みのモデルがありません。設定の「資料」で入れてください。", "There is no embedding model. Get one in Settings › Library."))
        }
        return m
    }

    /// 変わった分だけ読み込む。もう読み込んでいれば、それが終わるのを待つ
    func update(_ folders: [String]) async throws {
        if let job { return try await job.value }
        let library = library, pool = pool, governor = governor
        let j = Task { @MainActor in
            let m = try await model()
            try await library.update(folders: folders.map { URL(fileURLWithPath: $0) }, model: m, embed: Self.embed(pool, m, governor, .low)) { p in
                Task { @MainActor in if self.job != nil { self.progress = p } }
            }
        }
        job = j
        defer { job = nil; progress = nil }
        let r = await j.result
        summary = await library.summary
        try r.get()
    }

    /// 画面から
    func refresh(_ folders: [String]) {
        problem = nil
        Task {
            do { try await update(folders) }
            catch is CancellationError {}
            catch { problem = (error as? ToolError)?.message ?? (error as? APIError)?.message ?? error.localizedDescription }
        }
    }
    func cancel() { job?.cancel() }
    func stop() async { job?.cancel(); _ = await job?.result }

    /// 会話の道具から
    func find(_ query: String, in folders: [String]) async throws -> [Library.Hit] {
        do {
            try await update(folders)
            return try await library.search(query, embed: Self.embed(pool, try await model(), governor, .high))
        } catch let e as APIError { throw ToolError(e.message) }
    }
}

struct LibraryPane: View {
    @Bindable var state: AppState
    private var keeper: LibraryKeeper { state.library }
    private var folders: [String] { state.config.library.folders }
    var body: some View {
        if !state.models.contains(where: { $0.kind == .embedding }) {
            Section(L("準備", "Set up")) {
                note(L("資料を探すために、小さな埋め込みのモデル（0.4 GB）を使います。計算はこの Mac の中だけで行います。", "Searching your documents uses a small embedding model (0.4 GB). Everything runs on this Mac."))
                if let p = state.download { ProgressView(value: p) { Text(state.downloadName ?? "").font(.callout) } }
                else { Button(L("モデルをダウンロード", "Download Model")) { state.startDownload(LibraryKeeper.suggestedModel) } }
            }
        }
        Section(L("資料のフォルダ", "Document folders")) {
            ForEach(folders, id: \.self) { f in
                HStack {
                    Label((f as NSString).abbreviatingWithTildeInPath, systemImage: "folder"); Spacer()
                    Button { state.config.library.folders.removeAll { $0 == f } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).accessibilityLabel(L("外す", "Remove"))
                }
            }
            Button(L("フォルダを足す…", "Add folder…")) {
                if let u = chooseFolder(L("会話で答えに使う資料のフォルダ", "A folder of documents to answer from")), !folders.contains(u.path) { state.config.library.folders.append(u.path) }
            }
            note(L("ここに足すと、会話で「資料」の中身をたずねたときに、AI が合う部分を探し、ファイルの名前を添えて答えます。文・PDF・Word・表（CSV）・Web ページ・プログラムを読みます。写真だけの PDF と、隠しファイルは読みません。",
                   "Ask about these documents in a chat, and the AI finds the matching passages and answers with the file names. It reads text, PDF, Word, CSV, web pages and code, but not scanned PDFs or hidden files."))
        }
        Section(L("索引", "Index")) {
            LabeledContent(L("読み込んだ資料", "Documents read")) { Text(L("\(keeper.summary.files) 件・\(keeper.summary.passages) 区切り", "\(keeper.summary.files) files, \(keeper.summary.passages) passages")).monospacedDigit() }
            if let p = keeper.progress {
                HStack {
                    ProgressView(value: Double(p.done), total: Double(max(1, p.total))) { Text(L("読み込んでいます", "Reading")) } currentValueLabel: { Text("\(p.done) / \(p.total)").monospacedDigit() }
                    Button(L("中止", "Cancel")) { keeper.cancel() }
                }
            } else {
                Button(L("今すぐ読み込む", "Update Now")) { keeper.refresh(folders) }.disabled(folders.isEmpty)
            }
            if let p = keeper.problem { Text(p).font(.callout).foregroundStyle(Look.pink) }
            if !keeper.summary.skipped.isEmpty {
                DisclosureGroup(L("読めなかったファイル（\(keeper.summary.skipped.count)）", "Files that could not be read (\(keeper.summary.skipped.count))")) {
                    ForEach(Array(keeper.summary.skipped.prefix(50).enumerated()), id: \.offset) { Text($0.element).font(.caption) }
                }
            }
            note(L("会話で探すときに、変わったファイルだけを自動で読み直します。索引はこの Mac の中だけに置き、フォルダを外して読み込み直すと消えます。",
                   "Changed files are read again automatically when the AI searches. The index stays on this Mac, and removed folders leave it at the next update."))
        }
    }
}
