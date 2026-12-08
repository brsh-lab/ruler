import AppKit
import SceneKit
import SwiftUI

enum PresentationStyle {
    static let viewportColor = Palette.canvas
    static let accentColor = NSColor(srgbRed: 0.73, green: 0.27, blue: 0.055, alpha: 1)
    static let viewport = Color(nsColor: viewportColor)
    static let accent = Color(nsColor: accentColor)
    static let tray = Palette.panel
    static let stroke = Palette.border

    static let surface: SCNMaterial = {
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.isDoubleSided = true
        material.diffuse.contents = NSColor(srgbRed: 0.70, green: 0.69, blue: 0.66, alpha: 1)
        return material
    }()
}

