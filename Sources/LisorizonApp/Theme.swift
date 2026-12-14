import AppKit
import SwiftUI

/// 見た目の色。Mac のふつうの色を土台にして、藤色と青を差し色にする
enum Look {
    /// 会話の背景。ライトは白、ダークは少し紺に寄せた黒
    static let canvas = dynamic(0xFFFFFF, 0x15161D)
    /// 入力欄やカード
    static let surface = dynamic(0xFFFFFF, 0x22242E)
    /// 自分の発言の吹き出し（淡い藤色）
    static let bubble = dynamic(0xECEBFB, 0x34345A)
    static let accent = dynamic(0x5A64E8, 0x5A64E8)
    /// 差し色で文字や小さな記号を書くとき（コントラスト比 4.5 以上。WinX の --accent-text と同じ）
    static let accentText = dynamic(0x454FCA, 0xA3A9FF)
    static let lilac = Color(red: 0.62, green: 0.52, blue: 0.95)
    static let green = dynamic(0x157A54, 0x6FD8A8)
    static let amber = dynamic(0x96600A, 0xF5BA5C)
    static let pink = dynamic(0xCF3F7C, 0xFF7DAF)

    static func dynamic(_ light: UInt32, _ dark: UInt32, _ alpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let h = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: alpha)
        })
    }
}

/// 星の位置。毎回同じになるよう計算で決める。
enum Star {
    static func unit(_ i: Int, _ salt: Int) -> Double {
        let x = sin(Double(i) * 12.9898 + Double(salt) * 78.233) * 43758.5453
        return x - x.rounded(.down)
    }
}
