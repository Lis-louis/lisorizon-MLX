import AppKit
import SwiftUI

/// ライセンスの表示。アプリに同梱した文をそのまま読む。
struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss
    enum Page: String, CaseIterable, Identifiable {
        case app = "LICENSE.txt", brand = "BRAND_GUIDELINES.md", parts = "THIRD_PARTY_LICENSES.txt"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .app: L("このアプリ（MIT）", "This app (MIT)")
            case .brand: L("ロゴ", "Logo")
            case .parts: L("使っている部品", "Components")
            }
        }
        var body: String {
            let url = Bundle.main.resourceURL?.appending(path: rawValue)
            return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? L("ライセンス文が見つかりません。", "License text not found.")
        }
    }
    @State private var page = Page.app
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("ライセンス", "Licenses")).font(.system(size: 18, weight: .semibold, design: .rounded))
            Text(L("コードは MIT License です。lisorizon のロゴは対象外です。AI モデルの条件は、モデルごとに違います。",
                   "The code is under the MIT License. The lisorizon logo is not. Each AI model has its own terms.")).font(.callout).foregroundStyle(Look.soft)
            Picker("", selection: $page) { ForEach(Page.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            PlainText(text: page.body).clipShape(RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Look.border))
            HStack { Spacer(); Button(L("閉じる", "Close")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(PillButton(strong: true)) }
        }.padding(20).frame(width: 680, height: 540).background(Look.canvas)
    }
}

/// 長い文でも重くならない表示
private struct PlainText: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSTextView.scrollableTextView()
        if let v = s.documentView as? NSTextView {
            v.isEditable = false
            v.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            v.textContainerInset = NSSize(width: 10, height: 10)
        }
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) {
        guard let v = s.documentView as? NSTextView, v.string != text else { return }
        v.string = text
        v.scrollToBeginningOfDocument(nil)
    }
}
