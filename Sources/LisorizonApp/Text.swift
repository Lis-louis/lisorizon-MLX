import Foundation
import ProtectionCore

/// 画面の言葉。Mac の言語が日本語なら日本語、それ以外は英語。
func L(_ ja: String, _ en: String) -> String { Locale.preferredLanguages.first?.hasPrefix("ja") == true ? ja : en }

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
