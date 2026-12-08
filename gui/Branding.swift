import AppKit
import SwiftUI

enum Brand {
    static let name = "BRSH Ruler"
    static let engine = "mtbo"
    static let credit = "BRSH lab"
    static let icon = Bundle.main.url(forResource: "Ruler", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    @MainActor static func showAbout() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSAttributedString(string: "\(credit)\n\n\(ui("Conversion engine")) · \(engine)\nSTL → STEP",
                                         attributes: [.paragraphStyle: paragraph, .font: NSFont.systemFont(ofSize: 13)])
        var options: [NSApplication.AboutPanelOptionKey: Any] = [.applicationName: name, .credits: credits]
        if let icon { options[.applicationIcon] = icon }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }
}

struct BrandMark: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = Brand.icon { Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit) }
            else { Image(systemName: "ruler").foregroundStyle(Palette.accent) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct BrandWindowTitle: NSViewRepresentable {
    func makeNSView(context: Context) -> TitleAnchor { TitleAnchor() }
    func updateNSView(_ view: TitleAnchor, context: Context) {}

    final class TitleAnchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titlebarAppearsTransparent = true
            window?.backgroundColor = Palette.window
        }
    }
}
