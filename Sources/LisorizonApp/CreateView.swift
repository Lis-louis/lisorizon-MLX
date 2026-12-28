import AVKit
import AppKit
import LisorizonEngine
import ServerCore
import SwiftUI
import UniformTypeIdentifiers

/// 「画像・動画をつくる」画面。上に頼み、下に作ったもの
struct CreateView: View {
    @Bindable var state: AppState
    @Bindable var studio: Studio
    @State private var choosing = false
    @State private var opened: MadeImage?

    init(state: AppState) { self.state = state; studio = state.studio }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Picker(L("つくるもの", "Create"), selection: $studio.mode) {
                    Text(L("画像", "Image")).tag(Studio.Mode.image)
                    Text(L("動画", "Video")).tag(Studio.Mode.video)
                }.pickerStyle(.segmented).labelsHidden().fixedSize().disabled(studio.working)
                if state.models.contains(where: { $0.kind == (video ? .video : .image) }) { form } else { download }
                gallery
            }
            .frame(maxWidth: 820).padding(28).frame(maxWidth: .infinity)
        }
        .background(Look.canvas)
        .navigationTitle(L("画像・動画をつくる", "Create"))
        .navigationSubtitle("")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.png, .jpeg]) { if case .success(let u) = $0 { studio.source = u } }
        .sheet(item: $opened) { ImageSheet(item: $0) }
    }

    private var video: Bool { studio.mode == .video }

    // MARK: 頼み

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField(video ? L("どんな動画をつくりますか？（英語の方が正確です）", "Describe the video: subject, movement, place") : L("どんな画像をつくりますか？", "What would you like to create?"), text: $studio.prompt, axis: .vertical)
                .textFieldStyle(.plain).font(.title3).lineLimit(3...8)
            if let s = studio.source {
                HStack(spacing: 6) {
                    Label(s.lastPathComponent, systemImage: "photo").lineLimit(1).truncationMode(.middle)
                    Button { studio.source = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("元の画像を外す", "Remove source image"))
                }.font(.callout)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { options; Spacer(minLength: 12); action }
                VStack(alignment: .leading, spacing: 12) { HStack(spacing: 14) { options }; action }
            }
            if !studio.seedIsValid { Text(L("種は 0 から 2147483647 までの数です。", "The seed must be a number from 0 to 2147483647.")).font(.caption).foregroundStyle(Look.pink) }
            if video { estimate }
            if studio.working { progress }
            if let p = studio.problem { Label(p, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Look.pink).textSelection(.enabled) }
        }
        .padding(18)
        .background(Look.surface, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.quaternary) }
    }

    private var estimate: some View {
        let m = max(1, Int((studio.videoEstimate / 60).rounded()))
        return Text(L("音のない短い動画です。この設定では、およそ \(m) 分かかります（M6 で測った目安。チップを冷ます休みが入ると、倍ほどになることもあります）。その間、会話の返事は待ちます。",
                      "A short clip without sound. These settings take about \(m) min (measured on an M6; pauses to cool a hot chip can double it). Chats wait until it finishes."))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var options: some View {
        if video { videoOptions } else { imageOptions }
    }

    @ViewBuilder private var videoOptions: some View {
        Picker(L("大きさ", "Size"), selection: $studio.shape) {
            Text(L("横長", "Landscape")).tag(Studio.Shape.landscape)
            Text(L("縦長", "Portrait")).tag(Studio.Shape.portrait)
            Text(L("横長・大きめ", "Landscape, larger")).tag(Studio.Shape.landscapeLarge)
            Text(L("縦長・大きめ", "Portrait, larger")).tag(Studio.Shape.portraitLarge)
        }.fixedSize()
        Stepper(value: $studio.seconds, in: VideoRequest.secondsRange) { Text(L("\(studio.seconds) 秒", "\(studio.seconds) s")).monospacedDigit() }.fixedSize()
        seedField
        sourceButton
    }

    private var sourceButton: some View {
        Button { choosing = true } label: { Label(L("元の画像", "Source Image"), systemImage: "photo.badge.plus") }
            .help(video ? L("この画像から始まる動画にします。形がちがえば、真ん中を使います。", "Starts the video from this image. If the shape differs, the center is used.") : L("この画像を、文のとおりに変えます。", "Changes this image as you describe."))
    }

    private var seedField: some View {
        TextField(L("種", "Seed"), text: $studio.seed, prompt: Text(L("種（自動）", "Seed (auto)"))).frame(width: 110)
            .help(L("同じ種と同じ文なら、同じものになります。", "The same seed and prompt make the same result."))
    }

    @ViewBuilder private var imageOptions: some View {
        Picker(L("大きさ", "Size"), selection: $studio.size) {
            Text(L("正方形", "Square")).tag(Studio.Size.square)
            Text(L("横長", "Landscape")).tag(Studio.Size.landscape)
            Text(L("縦長", "Portrait")).tag(Studio.Size.portrait)
            Text(L("小さい・速い", "Small, faster")).tag(Studio.Size.small)
        }.fixedSize()
        Stepper(value: $studio.count, in: 1...ImageRequest.maxCount) { Text(L("\(studio.count) 枚", studio.count == 1 ? "1 image" : "\(studio.count) images")).monospacedDigit() }.fixedSize()
        if !state.styles.styles.isEmpty {
            Picker(L("絵柄", "Style"), selection: $studio.style) {
                Text(L("絵柄なし", "No style")).tag(String?.none)
                ForEach(state.styles.styles, id: \.info.name) { Text($0.info.name).tag(String?.some($0.info.name)) }
            }.fixedSize()
            if studio.style != nil {
                Slider(value: $studio.styleStrength, in: 0.2...1.6, step: 0.1) { Text(L("強さ", "Strength")) }.frame(width: 130)
                    .help(L("絵柄の強さ：\(String(format: "%.1f", studio.styleStrength))（1 が学習したまま）", "Style strength: \(String(format: "%.1f", studio.styleStrength)) (1 is as trained)"))
            }
        }
        seedField
        sourceButton
    }

    @ViewBuilder private var action: some View {
        if studio.working { Button(L("中止", "Cancel")) { studio.cancel() }.keyboardShortcut(.cancelAction) }
        else {
            Button { studio.start() } label: { Text(L("つくる", "Create")).padding(.horizontal, 8) }
                .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command).disabled(!studio.canStart)
        }
    }

    private var progress: some View {
        HStack(spacing: 10) {
            switch studio.stage {
            case .drawing(let done, let total):
                ProgressView(value: Double(done), total: Double(total)) { Text(L("描いています", "Drawing")) } currentValueLabel: { Text("\(done) / \(total)").monospacedDigit() }
            case .finishing: ProgressView().controlSize(.small); Text(L("仕上げています…", "Finishing…"))
            case .preparing: ProgressView().controlSize(.small); Text(L("準備しています…", "Preparing…"))
            default: ProgressView().controlSize(.small); Text(L("メモリの空きと順番を待っています…", "Waiting for memory and its turn…"))
            }
        }.font(.callout).foregroundStyle(.secondary)
    }

    // MARK: モデルがまだ無いとき

    private var download: some View {
        let m = MediaCatalog.models(video ? .video : .image)[0]
        return VStack(alignment: .leading, spacing: 12) {
            Text(video ? L("動画のモデルを入れる", "Get a video model") : L("画像のモデルを入れる", "Get an image model")).font(.title2.weight(.semibold))
            Text(L("画像も動画も、この Mac の中だけでつくります。初めに \(m.id)（\(String(format: "%.1f", Double(m.bytes) / 1e9)) GB・\(m.license)）をダウンロードします。止めても、続きから取れます。",
                   "Images and videos are made entirely on this Mac. First, download \(m.id) (\(String(format: "%.1f", Double(m.bytes) / 1e9)) GB, \(m.license)). If it stops, it continues where it left off."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let p = state.download {
                HStack {
                    ProgressView(value: p) { Text(state.downloadName ?? "").font(.callout) } currentValueLabel: { Text("\(Int(p * 100))%").monospacedDigit() }
                    Button(L("中止", "Cancel")) { state.cancelDownload() }
                }
            } else {
                Button(L("ダウンロード", "Download")) { state.startDownload(m.id) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.surface, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.quaternary) }
    }

    // MARK: 作ったもの

    @ViewBuilder private var gallery: some View {
        if !studio.items.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 14)], spacing: 14) {
                ForEach(studio.items) { i in
                    Button { opened = i } label: { Thumbnail(url: i.url).frame(height: 180)
                        .overlay { if i.seconds != nil { Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white).shadow(radius: 4).accessibilityHidden(true) } }
                        .clipShape(.rect(cornerRadius: 12, style: .continuous)) }
                        .buttonStyle(.plain).help(i.prompt).accessibilityLabel(i.prompt)
                        .contextMenu {
                            ImageActions(url: i.url)
                            Divider()
                            Button(L("同じ設定を使う", "Use These Settings")) { studio.reuse(i) }
                            if i.seconds == nil {
                                Button(L("これを元にする", "Use as Source")) { studio.mode = .image; studio.source = i.url }
                                Button(L("これを動かす", "Animate This")) { studio.mode = .video; studio.source = i.url; studio.shape = i.height > i.width ? .portrait : .landscape }
                            }
                            Divider()
                            Button(L("ゴミ箱に入れる", "Move to Trash"), role: .destructive) { studio.delete(i) }
                        }
                }
            }
        }
    }
}

struct ImageActions: View {
    let url: URL
    var body: some View {
        Button(L("コピー", "Copy")) {
            // 動画はファイルとして入れる
            let item: (any NSPasteboardWriting)? = url.pathExtension == "mp4" ? url as NSURL : NSImage(contentsOf: url)
            guard let item else { return }
            NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([item])
        }
        Button(L("Finder で見る", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

private struct ImageSheet: View {
    let item: MadeImage
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 14) {
            Group { if item.seconds != nil { MoviePlayer(url: item.url) } else { Thumbnail(url: item.url, side: 1536, fill: false) } }
                .frame(minWidth: 480, maxWidth: 760, minHeight: 400, maxHeight: 620)
            Text(item.prompt).font(.callout).textSelection(.enabled).lineLimit(4).frame(maxWidth: 700)
            HStack {
                Text("\(item.width) × \(item.height) · " + L("種", "seed") + " \(String(item.seed)) · \(item.model)" + (item.style.map { " · " + $0 } ?? "")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                ImageActions(url: item.url)
                Button(L("閉じる", "Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(18)
    }
}

/// 作った動画をくり返し流す
struct MoviePlayer: View {
    let url: URL
    @State private var player = AVQueuePlayer()
    @State private var loop: AVPlayerLooper?
    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                guard loop == nil else { return }
                loop = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            }
            .onDisappear { player.pause() }
    }
}

/// 画像を縮めて読む（大きいまま並べるとメモリを使うため）
struct Thumbnail: View {
    let url: URL
    var side = 400
    var fill = true
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary.opacity(0.4))
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity).clipped().contentShape(Rectangle())
        .task(id: url) {
            let url = url, side = side
            if url.pathExtension == "mp4" {
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                g.maximumSize = CGSize(width: side, height: side)
                image = try? await g.image(at: .zero).image
                return
            }
            image = await Task.detached {
                guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
            }.value
        }
    }
}
