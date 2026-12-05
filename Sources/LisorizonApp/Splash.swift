import AppKit
import SwiftUI

/// 起動画面。約 3 秒たつと、少しずつ消えていく。クリックか Esc で早く消せる。ロゴがなければ出さない。
/// 消える動きはこの画面が自分で行い、消え終わってから done を呼ぶ（呼ぶ側は動きをつけずに取り除く）
struct Splash: View {
    static let logo: NSImage? = Bundle.main.url(forResource: "lisorizon_logo", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    let logo: NSImage
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var start = Date()
    /// 消えはじめた
    @State private var out = false
    private let pale = Color(red: 0.8, green: 0.89, blue: 1), blue = Color(red: 0.42, green: 0.66, blue: 1)

    private func ramp(_ t: Double, _ from: Double, _ length: Double) -> Double {
        let x = min(1, max(0, (t - from) / length))
        return x * x * (3 - 2 * x)
    }
    private var length: Double { still ? 1.2 : 3.0 }

    /// 少しずつ消して、消え終わったら done
    private func leave(_ seconds: Double) {
        guard !out else { return }
        let d = still ? min(seconds, 0.4) : seconds
        withAnimation(.easeInOut(duration: d)) { out = true }
        Task { try? await Task.sleep(for: .seconds(d)); done() }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { clock in
            let t = still ? 1.5 : clock.date.timeIntervalSince(start)
            GeometryReader { g in
                let width = min(g.size.width * 0.6, 620), mid = CGPoint(x: g.size.width / 2, y: g.size.height * 0.45)
                ZStack {
                    Color.black
                    RadialGradient(colors: [Color(red: 0.06, green: 0.1, blue: 0.27), Color(red: 0.01, green: 0.02, blue: 0.07)],
                                   center: UnitPoint(x: 0.5, y: 0.45), startRadius: 0, endRadius: g.size.width * 0.7).opacity(ramp(t, 0, 0.7))
                    Canvas { c, size in
                        for i in 0..<110 {
                            let r = 0.5 + 1.3 * pow(Star.unit(i, 3), 3)
                            c.opacity = ramp(t, 0.1 + 0.7 * Star.unit(i, 5), 0.6) * (0.3 + 0.6 * Star.unit(i, 4))
                            c.fill(Path(ellipseIn: CGRect(x: Star.unit(i, 1) * size.width, y: Star.unit(i, 2) * size.height, width: r * 2, height: r * 2)), with: .color(pale))
                        }
                    }
                    Ellipse().trim(from: 0, to: ramp(t, 0.5, 1.1))
                        .stroke(LinearGradient(colors: [pale.opacity(0.1), pale.opacity(0.8), blue.opacity(0.2)], startPoint: .leading, endPoint: .trailing), lineWidth: 1.2)
                        .frame(width: width * 1.12, height: width * 0.42).rotationEffect(.degrees(-9)).shadow(color: blue, radius: 6).position(mid)
                    Image(nsImage: logo).resizable().scaledToFit().frame(width: width)
                        .shadow(color: blue.opacity(0.7), radius: 22)
                        .scaleEffect(out && !still ? 1.06 : 1).blur(radius: out && !still ? 8 : 0)
                        .scaleEffect(0.93 + 0.07 * ramp(t, 0.6, 1.1)).blur(radius: 10 * (1 - ramp(t, 0.6, 0.9))).opacity(ramp(t, 0.6, 0.8)).position(mid)
                    VStack(spacing: 6) {
                        Text(verbatim: "lisorizon-MLX").font(.system(size: 17, weight: .semibold, design: .rounded))
                        Text(L("速さより、Mac をいたわる。", "Your Mac comes before speed.")).font(.system(size: 12)).opacity(0.75)
                    }.foregroundStyle(pale).opacity(ramp(t, 1.3, 0.7)).position(x: mid.x, y: mid.y + width * 0.3)
                }
            }
        }
        .ignoresSafeArea()
        .opacity(out ? 0 : 1)
        .contentShape(Rectangle())
        .allowsHitTesting(!out)
        .onTapGesture { leave(0.5) }
        .onExitCommand { leave(0.5) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("lisorizon-MLX")
        .accessibilityHint(L("クリックで飛ばします", "Click to skip"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { leave(0.5) }
        .task { try? await Task.sleep(for: .seconds(length)); if !Task.isCancelled { leave(1.1) } }
    }
}
