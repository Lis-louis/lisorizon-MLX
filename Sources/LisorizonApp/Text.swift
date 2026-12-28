import AgentCore
import Foundation
import ProtectionCore
import SwiftUI

/// 画面の言葉。設定で選んだ言葉か、「自動」なら Mac の言語が日本語のとき日本語、それ以外は英語。
func L(_ ja: String, _ en: String) -> String { AppLanguage.shared.isJapanese ? ja : en }

/// 言葉を選ぶところ。どちらの言葉しか読めなくても見つけられるように、両方で書く
struct LanguagePicker: View {
    @Bindable var state: AppState
    var body: some View {
        Picker("言語 / Language", selection: $state.config.general.language) {
            Text(L("自動（Mac に合わせる）", "Automatic (match this Mac)")).tag(LanguageChoice.auto)
            Text(verbatim: "日本語").tag(LanguageChoice.ja)
            Text(verbatim: "English").tag(LanguageChoice.en)
        }
    }
}

extension HaltReason {
    var text: String {
        switch self {
        case .chipHot: L("チップが熱くなっています", "The chip is hot")
        case .systemHot: L("Mac 全体が熱くなっています", "Your Mac is hot")
        case .swap: L("スワップが増えています（SSD に負担がかかります）", "Swap use is high, which wears the SSD")
        case .memory: L("メモリが足りません", "Memory is running out")
        case .battery: L("電池の残りが少なくなっています", "Battery is low")
        case .sensorLost: L("Mac の様子を測れていません", "Cannot read your Mac's sensors")
        case .coolingDown: L("落ち着くのを待っています", "Waiting for things to settle")
        }
    }
}
