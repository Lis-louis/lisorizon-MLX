import Charts
import LisorizonEngine
import ServerCore
import SwiftUI
import UniformTypeIdentifiers

/// 「学習」画面の「画像の絵柄」。材料 → 設定 → 学習 → 使う
struct StyleView: View {
    @Bindable var state: AppState
    @Bindable var desk: StyleDesk
    @State private var choosing = false

    init(state: AppState) { self.state = state; desk = state.styles }

    private var ready: Bool { StyleDesk.parts.isInstalled(in: state.folder) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(L("同じ絵柄の画像を 10〜20 枚渡すと、その絵柄を覚えさせられます。「画像をつくる」で絵柄を選ぶと使えます。画像も結果も、この Mac の外へは送りません。ほかの人の作品や、本人の許しのない人の写真は使わないでください。",
                   "Give 10 to 20 images in one style and the model learns it. Pick the style when you create images. Nothing leaves this Mac. Don't use other people's work, or photos of people without their permission."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if desk.working || !desk.points.isEmpty || desk.finished != nil { LookBox { running } }
            if !desk.working {
                if let n = desk.unfinished { LookBox { pending(n) } }
                if ready { LookBox { material }; LookBox { settings } } else { LookBox { download } }
            }
            if !desk.styles.isEmpty { LookBox { made } }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image, .folder], allowsMultipleSelection: true) { if case .success(let u) = $0 { desk.add(u) } }
    }

    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var download: some View {
        let m = StyleDesk.parts
        Text(L("絵柄の学習に使う部品を入れる", "Get the parts for style training")).font(.title2.weight(.semibold))
        note(L("初めに \(m.id)（\(String(format: "%.1f", Double(m.bytes) / 1e9)) GB・\(m.license)）をダウンロードします。止めても、続きから取れます。", "First, download \(m.id) (\(String(format: "%.1f", Double(m.bytes) / 1e9)) GB, \(m.license)). If it stops, it continues where it left off."))
        if let p = state.download {
            HStack {
                ProgressView(value: p) { Text(state.downloadName ?? "").font(.callout) } currentValueLabel: { Text("\(Int(p * 100))%").monospacedDigit() }
                Button(L("中止", "Cancel")) { state.cancelDownload() }
            }
        } else { Button(L("ダウンロード", "Download")) { state.startDownload(m.id) }.buttonStyle(.borderedProminent) }
    }

    @ViewBuilder private var material: some View {
        HStack {
            Text(L("材料の画像", "Images")).font(.headline)
            Spacer()
            if !desk.pictures.isEmpty { Text(L("\(desk.pictures.count) 枚", "\(desk.pictures.count)")).monospacedDigit().foregroundStyle(.secondary); Button(L("空にする", "Clear")) { desk.pictures = [] } }
            Button { choosing = true } label: { Label(L("画像を足す…", "Add Images…"), systemImage: "photo.badge.plus") }
        }
        note(L("何の絵かを英語で短く書くと、絵柄だけをきれいに覚えます（例：a cat）。同じ名前の .txt があれば読み込みます。真ん中の正方形を使います。", "A short description of what each image shows (e.g. “a cat”) helps the model learn only the style. A .txt with the same name is read too. The center square is used."))
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
            ForEach($desk.pictures) { $p in
                VStack(spacing: 6) {
                    Thumbnail(url: p.url).frame(height: 120).clipShape(.rect(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button { desk.pictures.removeAll { $0.id == p.id } } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6)) }
                                .buttonStyle(.plain).padding(5).accessibilityLabel(L("外す", "Remove"))
                        }
                    TextField(L("何の絵か", "What it shows"), text: $p.caption, prompt: Text(verbatim: "a cat")).font(.caption)
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        Text(L("学習のしかた", "How to train")).font(.headline)
        TextField(L("名前", "Name"), text: $desk.name, prompt: Text(L("例：切り絵", "e.g. paper-cut")))
        TextField(L("合言葉", "Trigger word"), text: $desk.trigger, prompt: Text(verbatim: "kirie01"))
        note(L("絵柄を呼び出すための、ほかに意味のない英数字の言葉です。絵柄を選ぶと、文に自動で足します。", "A made-up word that calls up the style. It is added to your prompt automatically when you pick the style."))
        Picker(L("覚えさせる強さ", "Strength"), selection: $desk.strength) {
            Text(L("軽く", "Light")).tag(TrainingPlan.Strength.light)
            Text(L("ふつう", "Normal")).tag(TrainingPlan.Strength.normal)
            Text(L("強く", "Strong")).tag(TrainingPlan.Strength.strong)
        }.pickerStyle(.segmented)
        if StylePlan.images.contains(desk.pictures.count) {
            note(L("メモリの見込み：約 \(Int(StylePlan.memoryGB.rounded(.up))) GB・\(desk.steps) 回・およそ \(desk.minutes) 分（M6 で測った目安。チップを冷ます休みを含みます）。その間、会話の返事は待ちます。",
                   "About \(Int(StylePlan.memoryGB.rounded(.up))) GB of memory, \(desk.steps) steps, about \(desk.minutes) min (measured on an M6, including pauses to cool the chip). Chats wait until it finishes."))
        }
        HStack {
            if let w = desk.whyNot(budgetGB: state.budgetGB) { note(w) }
            Spacer()
            Button { desk.start(models: state.folder, budgetGB: state.budgetGB) } label: { Text(L("学習を始める", "Start Training")).padding(.horizontal, 8) }
                .buttonStyle(.borderedProminent).disabled(desk.whyNot(budgetGB: state.budgetGB) != nil)
        }
        if let p = desk.problem { Label(p, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Look.pink).textSelection(.enabled) }
    }

    @ViewBuilder private func pending(_ n: String) -> some View {
        Text(L("途中で止まった学習があります：\(n)", "Unfinished training: \(n)")).font(.headline)
        HStack {
            Button(L("続きから", "Continue")) { desk.resume() }.buttonStyle(.borderedProminent)
            Button(L("捨てる", "Discard"), role: .destructive) { desk.discard() }
        }
    }

    @ViewBuilder private var running: some View {
        if desk.working {
            HStack(spacing: 10) {
                switch desk.stage {
                case .training(let d, let t): ProgressView(value: Double(d), total: Double(t)) { Text(L("学習しています", "Training")) } currentValueLabel: { Text("\(d) / \(t)").monospacedDigit() }
                case .loading: ProgressView().controlSize(.small); Text(L("画像を読み、モデルを準備しています…", "Reading images and preparing the model…"))
                case .finishing: ProgressView().controlSize(.small); Text(L("保存しています…", "Saving…"))
                default: ProgressView().controlSize(.small); Text(L("メモリの空きと順番を待っています…", "Waiting for memory and its turn…"))
                }
                Button(L("中止", "Stop")) { desk.cancel() }
            }
            note(L("中止しても、あとで続きから始められます。", "If you stop, you can continue later."))
        } else if let f = desk.finished {
            HStack {
                Label(L("できました。「画像をつくる」で「\(f.name)」を選べます。", "Done. You can now pick “\(f.name)” when creating images."), systemImage: "checkmark.circle.fill").foregroundStyle(Look.green)
                Spacer(); use(f)
            }
        }
        if desk.points.count > 1 {
            Chart(desk.points) { p in if let c = p.check { LineMark(x: .value(L("回", "Step"), p.step), y: .value(L("外れ具合", "Error"), c)) } }
                .chartYScale(domain: .automatic(includesZero: false)).frame(height: 120)
            note(L("下がるほど、材料の絵に近づいています。", "Lower means closer to your images."))
        }
    }

    private func use(_ i: StyleInfo) -> some View {
        Button(L("使う", "Use")) { state.studio.mode = .image; state.studio.style = i.name; state.page = .create }
    }

    @ViewBuilder private var made: some View {
        Text(L("覚えさせた絵柄", "Trained styles")).font(.headline)
        ForEach(desk.styles, id: \.info.name) { s in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.info.name)
                    Text(L("合言葉", "Trigger") + " \(s.info.trigger) · " + L("\(s.info.images) 枚", "\(s.info.images) images") + " · " + s.info.created.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                use(s.info)
                Button { NSWorkspace.shared.activateFileViewerSelecting([s.directory]) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help(L("Finder で見る（このフォルダは Windows 版にも取り込めます）", "Show in Finder (the folder can be imported into the Windows version)")).accessibilityLabel(L("Finder で見る", "Show in Finder"))
                Button { desk.delete(s.directory); if state.studio.style == s.info.name { state.studio.style = nil } } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel(L("ゴミ箱に入れる", "Move to Trash"))
            }
        }
    }
}

struct LookBox<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Look.surface, in: .rect(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.quaternary) }
    }
}
