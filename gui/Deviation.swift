import AppKit
import SceneKit
import SwiftUI

final class DeviationSamples {
    let distances: [Float]

    private init(_ distances: [Float]) { self.distances = distances }

    static func calculate(using executable: URL, source: URL, preview: URL, work: URL) throws -> DeviationSamples {
        let output = work.appendingPathComponent("deviation-\(UUID().uuidString).f32")
        defer { try? FileManager.default.removeItem(at: output) }
        let command = Process()
        let diagnostics = Pipe()
        command.executableURL = executable
        command.arguments = [source.path, preview.path, output.path]
        command.standardError = diagnostics
        try command.run()
        let message = diagnostics.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else {
            throw NSError(domain: "BRSH Ruler Deviation", code: Int(command.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: String(decoding: message, as: UTF8.self)
            ])
        }
        let data = try Data(contentsOf: output)
        guard !data.isEmpty, data.count.isMultiple(of: MemoryLayout<Float>.size) else {
            throw PreviewError.badGeometry
        }
        let distances = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard distances.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw PreviewError.badGeometry }
        return DeviationSamples(distances)
    }
}

enum DeviationScale {
    static let tolerance: Float = 0.25
    private static let colors: [SIMD3<Float>] = [
        SIMD3(0.08, 0.22, 0.94), SIMD3(0, 0.66, 1), SIMD3(0.08, 0.84, 0.62),
        SIMD3(0.98, 0.85, 0.16), SIMD3(1, 0.47, 0.12)
    ]
    private static let rampEnd: Float = 0.98

    static var gradient: Gradient {
        Gradient(colors: colors.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) })
    }

    static let material: SCNMaterial = {
        let size = 256
        let bytes: [UInt8] = (0..<size).flatMap { i -> [UInt8] in
            let u = (Float(i) + 0.5) / Float(size)
            let rgb: SIMD3<Float>
            if u > rampEnd {
                rgb = SIMD3(1, 0.10, 0.23)
            } else {
                let scaled = u / rampEnd * Float(colors.count - 1)
                let segment = min(Int(scaled), colors.count - 2)
                rgb = colors[segment] + (colors[segment + 1] - colors[segment]) * (scaled - Float(segment))
            }
            return [UInt8(rgb.x * 255), UInt8(rgb.y * 255), UInt8(rgb.z * 255), 255]
        }
        let material = SCNMaterial()
        material.isDoubleSided = true
        material.lightingModel = .lambert
        if let provider = CGDataProvider(data: Data(bytes) as CFData) {
            material.diffuse.contents = CGImage(width: size, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        material.diffuse.wrapS = .clamp
        material.diffuse.contentsTransform = SCNMatrix4MakeScale(CGFloat(rampEnd), 1, 1)
        material.diffuse.mipFilter = .none
        return material
    }()
}

struct DeviationLegend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(ui("Tolerance 0.25 mm")).font(.caption.weight(.semibold))
            Capsule()
                .fill(LinearGradient(gradient: DeviationScale.gradient, startPoint: .leading, endPoint: .trailing))
                .frame(height: 7)
            HStack {
                Text("0")
                Spacer()
                Text(0.125.formatted(.number.locale(InterfaceLanguage.current.locale)))
                Spacer()
                Text(ui("0.25 mm"))
            }
            .font(.caption2.monospacedDigit())
        }
        .frame(width: 175)
        .padding(8)
        .background(.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}

final class DeviationProbe: NSView {
    var sample: (point: CGPoint, distance: Float)? { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let (point, distance) = sample else { return }
        let label = NSAttributedString(
            string: String(format: "≈ %.3f mm", locale: Locale(identifier: "en_US_POSIX"), distance),
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                         .foregroundColor: NSColor.white]
        )
        let size = label.size()
        let width = ceil(size.width) + 14
        let desiredX = point.x + 15 + width < bounds.maxX ? point.x + 15 : point.x - width - 15
        let x = max(4, min(bounds.maxX - width - 4, desiredX))
        let y = max(4, min(bounds.maxY - 26, point.y + 18))
        let box = CGRect(x: x, y: y, width: width, height: 22)
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let pointer = NSBezierPath()
        pointer.move(to: point)
        pointer.line(to: CGPoint(x: point.x < box.midX ? box.minX + 5 : box.maxX - 5, y: box.minY))
        pointer.stroke()
        NSColor.black.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        let mark = NSBezierPath(ovalIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
        mark.lineWidth = 1.4
        mark.stroke()
        label.draw(at: CGPoint(x: box.minX + 7, y: box.midY - size.height / 2))
    }
}
