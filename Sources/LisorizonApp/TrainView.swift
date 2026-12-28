import AgentCore
import Charts
import LisorizonEngine
import ServerCore
import SwiftUI
import UniformTypeIdentifiers

/// 「学習」画面。材料 → 点検 → 学習 → 見くらべ → 使う
struct TrainView: View {
    @Bindable var state: AppState
    @Bindable var desk: TrainingDesk
    @State private var choosingFile = false
    @State private var choosingChats = false
    @AppStorage("trainPictures") private var pictures = false

    init(state: AppState) { self.state = state; desk = state.training }

    private var bases: [ModelInfo] { state.models.filter { $0.kind == .chat && $0.adapter == nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker(L("覚えさせるもの", "What to teach"), selection: $pictures) {
                    Text(L("会話の答え方", "Chat answers")).tag(false)
                    Text(L("画像の絵柄", "Image style")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if pictures { StyleView(state: state) } else { chat }
            }
            .frame(maxWidth: 820).padding(28).frame(maxWidth: .infinity)
        }
        .background(Look.canvas)
        .navigationTitle(L("学習", "Training")).navigationSubtitle("")
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json, .plainText, .data], allowsMultipleSelection: true) { if case .success(let u) = $0 { for f in u { desk.add(file: f) } } }
        .sheet(isPresented: $choosingChats) { ChatPicker(state: state) { desk.add(conversations: $0) } }
        .onAppear { if desk.base == nil { desk.base = (bases.filter { desk.needGB($0) <= state.budgetGB }.min { $0.gb < $1.gb })?.name } }
    }

    @ViewBuilder private var chat: some View {
                Text(L("答え方の例を渡すと、話し方・答え方をモデルに覚えさせられます。元のモデルは変えず、小さな追加分として保存します。材料も結果も、この Mac の外へは送りません。事実や資料の中身を答えさせたいときは、学習よりも設定の「資料」が向いています。",
                       "Give examples of how to answer, and the model learns that style. The original model stays unchanged; the result is saved as a small add-on. Nothing leaves this Mac. To answer from facts or documents, use Settings › Library instead."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if desk.working || !desk.points.isEmpty || desk.finished != nil { box { running } }
                if !desk.working {
                    if let n = desk.unfinished { box { pending(n) } }
                    box { material }
                    box { settings }
                }
                if !desk.adapters.isEmpty { box { made } }
    }

    private func box(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Look.surface, in: .rect(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.quaternary) }
    }
    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func warning(_ s: String) -> some View { Label(s, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Look.pink).textSelection(.enabled) }

    // MARK: 材料

    @ViewBuilder private var material: some View {
        Text(L("材料", "Examples")).font(.headline)
        HStack {
            Button { choosingFile = true } label: { Label(L("ファイルを足す…", "Add File…"), systemImage: "doc.badge.plus") }
            Button { choosingChats = true } label: { Label(L("会話から選ぶ…", "Choose Chats…"), systemImage: "bubble.left.and.bubble.right") }
            Spacer()
            if !desk.set.examples.isEmpty { Button(L("空にする", "Clear")) { desk.clear() } }
        }
        if desk.set.examples.isEmpty {
            note(L("ファイルは JSONL（1 行に 1 つの例）です。例：", "Files are JSONL, one example per line. For example:"))
            Text(verbatim: #"{"prompt":"おすすめの本は？","completion":"歴史の本が面白いでござる。"}"#).font(.caption.monospaced()).textSelection(.enabled)
        } else {
            Text(L("\(desk.set.examples.count) 個の例", "\(desk.set.examples.count) examples")).font(.title3.weight(.semibold)).monospacedDigit()
            ForEach(Array(desk.sources.enumerated()), id: \.offset) { Text($0.element).font(.callout).foregroundStyle(.secondary) }
            if desk.set.duplicates > 0 { note(L("同じ例を \(desk.set.duplicates) 個外しました。", "\(desk.set.duplicates) duplicates were removed.")) }
            let p = desk.set.personal
            if p > 0 { warning(L("メールや電話番号らしいものが \(p) 個の例に入っています。覚えたモデルが、そのまま口にすることがあります。", "\(p) examples seem to contain email addresses or phone numbers. The trained model may repeat them.")) }
        }
    }

    // MARK: 設定

    @ViewBuilder private var settings: some View {
        Text(L("学習のしかた", "How to train")).font(.headline)
        Picker(L("元のモデル", "Base model"), selection: $desk.base) {
            Text(L("選んでください", "Choose")).tag(String?.none)
            ForEach(bases) { m in Text(m.name + (desk.needGB(m) > state.budgetGB ? L("（メモリ不足）", " (not enough memory)") : "")).tag(String?.some(m.name)) }
        }
        TextField(L("名前", "Name"), text: $desk.name, prompt: Text(L("例：武士の口調", "e.g. friendly-tone")))
        Picker(L("覚えさせる強さ", "Strength"), selection: $desk.plan.strength) {
            Text(L("軽く", "Light")).tag(TrainingPlan.Strength.light)
            Text(L("ふつう", "Normal")).tag(TrainingPlan.Strength.normal)
            Text(L("強く", "Strong")).tag(TrainingPlan.Strength.strong)
        }.pickerStyle(.segmented)
        Picker(L("1 つの例の長さ", "Length of each example"), selection: $desk.plan.maxTokens) {
            ForEach(TrainingPlan.tokenChoices, id: \.self) { Text(L("\($0) 字句まで", "Up to \($0) tokens")).tag($0) }
        }
        note(L("これより長い例は使いません。長くするほどメモリが要ります。", "Longer examples are skipped. Longer lengths need more memory."))
        TextField(L("見くらべる質問", "Questions to compare"), text: $desk.questions, prompt: Text(L("1 行に 1 つ、3 つまで（空なら材料から選びます）", "One per line, up to 3 (chosen from your examples if empty)")), axis: .vertical).lineLimit(1...3)
        if let m = bases.first(where: { $0.name == desk.base }) {
            note(L("メモリの見込み：約 \(String(format: "%.0f", desk.needGB(m).rounded(.up))) GB・\(desk.steps) 回。学習中は、会話の返事は待ちます。", "About \(String(format: "%.0f", desk.needGB(m).rounded(.up))) GB of memory, \(desk.steps) steps. Chats wait while training runs."))
        }
        HStack {
            if let w = desk.whyNot(state.models, budgetGB: state.budgetGB) { note(w) }
            Spacer()
            Button { desk.start(state.models, budgetGB: state.budgetGB) } label: { Text(L("学習を始める", "Start Training")).padding(.horizontal, 8) }
                .buttonStyle(.borderedProminent).disabled(desk.whyNot(state.models, budgetGB: state.budgetGB) != nil)
        }
        if let p = desk.problem { warning(p) }
    }

    @ViewBuilder private func pending(_ n: String) -> some View {
        Text(L("途中で止まった学習があります：\(n)", "Unfinished training: \(n)")).font(.headline)
        HStack {
            Button(L("続きから", "Continue")) { desk.resume() }.buttonStyle(.borderedProminent)
            Button(L("捨てる", "Discard"), role: .destructive) { desk.discard() }
        }
    }

    // MARK: 進み具合と見くらべ

    @ViewBuilder private var running: some View {
        if desk.working {
            HStack(spacing: 10) {
                switch desk.stage {
                case .training(let d, let t): ProgressView(value: Double(d), total: Double(t)) { Text(L("学習しています", "Training")) } currentValueLabel: { Text("\(d) / \(t)").monospacedDigit() }
                case .loading: ProgressView().controlSize(.small); Text(L("モデルを読み込んでいます…", "Loading the model…"))
                case .finishing: ProgressView().controlSize(.small); Text(L("前と後の答えを見くらべています…", "Comparing answers…"))
                default: ProgressView().controlSize(.small); Text(L("メモリの空きと順番を待っています…", "Waiting for memory and its turn…"))
                }
                Button(L("中止", "Stop")) { desk.cancel() }
            }
            note(L("中止しても、あとで続きから始められます。", "If you stop, you can continue later."))
        } else if let f = desk.finished {
            Label(L("できました。モデルの一覧に「\(f)」が入りました。", "Done. “\(f)” is now in your models."), systemImage: "checkmark.circle.fill").foregroundStyle(Look.green)
        }
        if desk.points.count > 1 {
            Chart(desk.points) { p in
                LineMark(x: .value(L("回", "Step"), p.step), y: .value(L("外れ具合", "Error"), p.loss), series: .value("", "train")).foregroundStyle(by: .value("", L("学習した例", "Trained examples")))
                if let c = p.check { LineMark(x: .value(L("回", "Step"), p.step), y: .value(L("外れ具合", "Error"), c), series: .value("", "check")).foregroundStyle(by: .value("", L("学習に使っていない例", "Held-out examples"))) }
            }.frame(height: 140)
            note(L("下がるほど、例に近い答え方になっています。使っていない例の線が上がり続けたら、覚えすぎなので自動で止め、いちばん良かったところを残します。", "Lower means closer to your examples. If the held-out line keeps rising, training stops by itself and keeps the best point."))
        }
        ForEach(desk.compared) { comparison($0) }
    }

    private func comparison(_ c: TrainingDesk.Compared) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(c.question).font(.callout.weight(.semibold))
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) { Text(L("学習前", "Before")).font(.caption).foregroundStyle(.secondary); Text(c.before).textSelection(.enabled) }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) { Text(L("学習後", "After")).font(.caption).foregroundStyle(.secondary); Text(c.after).textSelection(.enabled) }.frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout)
        }.padding(.top, 4)
    }

    // MARK: できたもの

    @ViewBuilder private var made: some View {
        Text(L("覚えさせたもの", "Trained")).font(.headline)
        ForEach(desk.adapters, id: \.info.model) { a in
            DisclosureGroup {
                ForEach(desk.samples(a.directory)) { comparison($0) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.info.name)
                        Text("\(a.info.base) · " + L("\(a.info.examples) 例", "\(a.info.examples) examples") + " · " + a.info.created.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let m = state.models.first(where: { $0.name == a.info.model }) {
                        Button(L("使う", "Use")) { state.training.problem = nil; state.page = .chat; Task { await state.load(m) } }
                    } else { Text(L("元のモデルがありません", "The base model is missing or changed")).font(.caption).foregroundStyle(Look.pink) }
                    Button { Task { await desk.delete(a.info, a.directory) } } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel(L("ゴミ箱に入れる", "Move to Trash"))
                }
            }
        }
    }
}

/// 学習に使う会話を選ぶ
private struct ChatPicker: View {
    let state: AppState
    let done: ([Conversation]) -> Void
    @State private var chosen: Set<UUID> = []
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("学習に使う会話", "Chats to learn from")).font(.headline)
            Text(L("選んだ会話の AI の答えを、手本として使います。良い答えの会話だけを選んでください。", "The AI's answers in these chats become the examples, so pick only chats with good answers.")).font(.callout).foregroundStyle(.secondary)
            List(state.store.list().filter { $0.mode == .chat }, selection: $chosen) { h in
                HStack { Text(h.title).lineLimit(1); Spacer(); Text(h.updated.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary).font(.caption) }
            }.frame(minHeight: 300)
            HStack {
                Spacer()
                Button(L("やめる", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("\(chosen.count) 件を使う", "Use \(chosen.count)")) { done(chosen.compactMap { state.store.load($0) }); dismiss() }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
        }.padding(20).frame(width: 520, height: 460)
    }
}
