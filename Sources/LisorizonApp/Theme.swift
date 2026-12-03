import AppKit
import SwiftUI

/// 見た目の色と飾り。ライトは白と藤色、ダークは紺の夜空。
enum Look {
    static let canvas = dynamic(0xF5F7FD, 0x04060F)
    static let surface = dynamic(0xFFFFFF, 0x0A0E1E)
    static let inset = dynamic(0xF0F3FC, 0x0E142A)
    static let text = dynamic(0x151B36, 0xEEF2FF)
    static let soft = dynamic(0x4A5580, 0xA9B5DE)
    static let border = dynamic(0x2E3F8F, 0xA9BBFF, 0.15)
    static let glow = dynamic(0x5F78E0, 0x3D7BFF, 0.5)
    static let accent = Color(red: 0.31, green: 0.42, blue: 0.86)
    static let accentText = dynamic(0x3E54B6, 0x9FB3F2)
    static let green = dynamic(0x1C8F64, 0x7FE3B6)
    static let amber = dynamic(0xA86D12, 0xFFC76E)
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

/// 背景の空。動かさない（飾りのために Mac を働かせない）
struct SkyBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            Look.canvas
            RadialGradient(colors: [Look.glow.opacity(0.28), .clear], center: .topTrailing, startRadius: 0, endRadius: 620)
            Canvas { c, size in
                for i in 0..<90 {
                    let r = 0.5 + 1.1 * pow(Star.unit(i, 3), 3)
                    let p = CGPoint(x: Star.unit(i, 1) * size.width, y: Star.unit(i, 2) * size.height)
                    c.opacity = (0.25 + 0.6 * Star.unit(i, 4)) * (scheme == .dark ? 1 : 0.35)
                    c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                           with: .color(scheme == .dark ? .white : Look.accent))
                }
            }
        }.ignoresSafeArea().accessibilityHidden(true)
    }
}

/// 内側だけ静かに光るカード
struct GlowCard: ViewModifier {
    var tint = Look.glow
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content.padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background { shape.fill(Look.surface) }
            .overlay { shape.stroke(tint, lineWidth: 2).blur(radius: 7).clipShape(shape).opacity(scheme == .dark ? 0.7 : 0.35).allowsHitTesting(false) }
            .overlay { shape.strokeBorder(Look.border, lineWidth: 1).allowsHitTesting(false) }
    }
}
extension View { func glowCard(_ tint: Color = Look.glow) -> some View { modifier(GlowCard(tint: tint)) } }

struct PillButton: ButtonStyle {
    var strong = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12, weight: .semibold, design: .rounded)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(strong ? Color.white : Look.accentText)
            .background(Capsule().fill(strong ? Look.accent : Look.inset))
            .overlay(Capsule().strokeBorder(Look.border))
            .opacity(enabled ? (c.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Capsule())
    }
}
