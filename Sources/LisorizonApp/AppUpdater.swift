import AgentCore
import AppKit
import Sparkle

/// アプリの中からの更新。新しい版を裏で受け取り、「更新する」を押したら入れ替えて開き直す（Sparkle）。
/// 受け取ったファイルと一覧は、アプリに入れた公開鍵（SUPublicEDKey）で署名を確かめてから使う
@MainActor final class AppUpdater: NSObject, SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    enum Stage: Equatable {
        /// 入れ替える準備ができた
        case ready(String)
        /// 新しい版がある。続きは Sparkle の窓で（許可が要る場所にあるときなど）
        case found(String)
        /// 「更新する」を押したが、作業が終わるのを待っている
        case waiting(String)
        var version: String { switch self { case .ready(let v), .found(let v), .waiting(let v): v } }
    }

    /// 更新の仕組みが入った組み立てか。公開鍵のないもの（自分でビルドしたものなど）は、これまで通り知らせるだけ。
    /// 別の設定で動かしている間（LISORIZON_HOME）は、開き直すとふだんの設定で始まってしまうので使わない
    static var isAvailable: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        guard (info["SUPublicEDKey"] as? String)?.isEmpty == false, info["SUFeedURL"] is String else { return false }
        let kept = (info["LSEnvironment"] as? [String: String])?["LISORIZON_HOME"] != nil
        return !Paths.isCustomHome || kept
    }

    private weak var state: AppState?
    private var controller: SPUStandardUpdaterController!
    /// 押されたら動かす、入れ替えの続き
    private var install: (() -> Void)?

    init(state: AppState) {
        self.state = state
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        sync()
        controller.startUpdater()
    }

    /// 設定の「自動で受け取る」を写す
    func sync() {
        let on = state?.config.general.checkUpdates ?? false
        if controller.updater.automaticallyChecksForUpdates != on { controller.updater.automaticallyChecksForUpdates = on }
        if controller.updater.automaticallyDownloadsUpdates != on { controller.updater.automaticallyDownloadsUpdates = on }
    }

    /// 今すぐ確かめる（結果は Sparkle の窓に出る）。もう準備ができていれば、画面の案内に任せる
    func check() {
        if install != nil { state?.error = L("新しい版の準備ができています。左の欄の下の「更新する」を押してください。", "The new version is ready. Click Update at the bottom of the sidebar."); return }
        controller.checkForUpdates(nil)
    }

    /// 「更新する」を押した
    func proceed() {
        guard let state, let stage = state.updateStage else { return }
        guard let install else { controller.checkForUpdates(nil); return }
        if state.isWorking { state.updateStage = .waiting(stage.version) } else { install() }
    }

    /// 待っている更新があり、作業が終わっていれば入れ替える（1 秒ごとに呼ばれる）
    func resume() {
        guard case .waiting = state?.updateStage, let install, state?.isWorking == false else { return }
        install()
    }

    // MARK: Sparkle からの知らせ

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock block: @escaping () -> Void) -> Bool {
        install = block
        state?.updateStage = .ready(item.displayVersionString)
        state?.notifyReady(item.displayVersionString)
        return true
    }

    /// Sparkle の窓から進めたときも、作業の途中では入れ替えない
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock block: @escaping () -> Void) -> Bool {
        guard state?.isWorking == true else { return false }
        install = block
        state?.updateStage = .waiting(item.displayVersionString)
        return true
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state user: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        state?.updateStage = .found(update.displayVersionString)
        state?.notifyReady(update.displayVersionString)
    }
    func standardUserDriverWillFinishUpdateSession() { if case .found = state?.updateStage { state?.updateStage = nil } }
}

extension AppState {
    /// 入れ替えてはいけない間（答え・学習・画像や動画・モデルの読み込みやダウンロード・ほかのアプリの頼み）
    var isWorking: Bool {
        generating || studio.working || training.working || styles.working || download != nil || loadingName != nil || waiting > 0 || loaded.contains { $0.busy || $0.loading }
    }
}
