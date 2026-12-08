import AppKit
import SwiftUI

struct BodyColor: Codable, Equatable {
    let red: Double
    let green: Double
    let blue: Double

    static let standard = BodyColor(red: 0.69, green: 0.77, blue: 0.84)

    static func randomPalette(count: Int) -> [Self] {
        guard count > 0 else { return [] }
        let start = Double.random(in: 0..<1)
        return (0..<count).map { index in
            // Give each selected body its own part of the hue wheel.
            let hue = (start + Double(index) / Double(count)).truncatingRemainder(dividingBy: 1)
            let color = NSColor(hue: hue, saturation: Double.random(in: 0.55...0.78),
                                brightness: Double.random(in: 0.76...0.94), alpha: 1)
            return BodyColor(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
        }.shuffled()
    }

    var nsColor: NSColor {
        NSColor(srgbRed: min(1, max(0, red)), green: min(1, max(0, green)),
                blue: min(1, max(0, blue)), alpha: 1)
    }
}

extension BodyColor {
    init?(selection: Color) {
        guard let color = NSColor(selection).usingColorSpace(.sRGB) else { return nil }
        self.init(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
    }
}

struct BodyColorControl: View {
    let name: String
    let color: BodyColor?
    let change: (BodyColor?) -> Void

    var body: some View {
        ColorPicker(ui("Body Color"), selection: Binding(
            get: { Color(nsColor: (color ?? .standard).nsColor) },
            set: { if let chosen = BodyColor(selection: $0) { change(chosen) } }
        ), supportsOpacity: false)
        .labelsHidden()
        .fixedSize()
        .help(ui("Change color for %@", name))
        .accessibilityLabel(ui("Change color for %@", name))
        .contextMenu {
            Button(ui("Reset Body Color")) { change(nil) }
                .disabled(color == nil)
        }
    }
}
