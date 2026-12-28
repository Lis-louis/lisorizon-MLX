import Foundation
import Observation

/// 画面の言葉の選び（設定の general.language）
public enum LanguageChoice: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Mac の言語に合わせる
    case auto, ja, en
    public var id: String { rawValue }
}

/// いま画面に出す言葉。画面を描くときに読まれるので、変えるとすぐに全部の画面が描き直される
public final class AppLanguage: Observable, @unchecked Sendable {
    public static let shared = AppLanguage()
    private let lock = NSLock()
    private let registrar = ObservationRegistrar()
    private var value = LanguageChoice.auto

    public init() {}

    public var choice: LanguageChoice {
        get { registrar.access(self, keyPath: \.choice); return lock.withLock { value } }
        set {
            guard lock.withLock({ value }) != newValue else { return }
            registrar.withMutation(of: self, keyPath: \.choice) { lock.withLock { value = newValue } }
        }
    }

    public var isJapanese: Bool {
        switch choice {
        case .ja: true
        case .en: false
        case .auto: Self.macIsJapanese(UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages)
        }
    }
    static func macIsJapanese(_ languages: [String]) -> Bool { languages.first?.hasPrefix("ja") == true }

    /// macOS が出すところ（標準のメニュー・ファイルを選ぶ窓）の言葉も合わせる。効くのは次に開いたときから
    public static func saveForSystemParts(_ c: LanguageChoice) {
        if c == .auto { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([c.rawValue], forKey: "AppleLanguages") }
    }
}
