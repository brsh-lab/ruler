import AppKit
import SceneKit
import SwiftUI
import simd

struct OrientationCube: NSViewRepresentable {
    let camera: PreviewCamera
    var usesNumberKeys = true

    func makeNSView(context: Context) -> OrientationView { OrientationView(controls: camera, usesNumberKeys: usesNumberKeys) }
    func updateNSView(_ view: OrientationView, context: Context) {}
}

final class OrientationView: SCNView {
    private let controls: PreviewCamera
    private let usesNumberKeys: Bool
    private let camera = SCNNode()
    private var keyMonitor: Any?
    private let axes: [(SIMD3<Float>, String, NSColor)] = [
        (SIMD3(1, 0, 0), "X", .systemRed),
        (SIMD3(0, 1, 0), "Y", .systemGreen),
        (SIMD3(0, 0, 1), "Z", .systemBlue)
    ]

    init(controls: PreviewCamera, usesNumberKeys: Bool = true) {
        self.controls = controls
        self.usesNumberKeys = usesNumberKeys
        super.init(frame: .zero, options: nil)
        let scene = SCNScene()
        self.scene = scene
        backgroundColor = .clear
        antialiasingMode = .multisampling4X
        setAccessibilityLabel(ui("View Cube"))
        toolTip = ui("Face, edge or corner · 1 Front, 2 Back, 3 Right, 4 Left, 5 Top, 6 Bottom")

        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 1.45
        scene.rootNode.addChildNode(camera)
        pointOfView = camera

        let box = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0)
        box.materials = [0.45, 0.36, 0.32, 0.31, 0.57, 0.27].map { gray in
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = NSColor(white: gray, alpha: 1)
            return material
        }
        scene.rootNode.addChildNode(SCNNode(geometry: box))

        for (direction, text, color) in axes {
            let axis = SCNGeometry(sources: [SCNGeometrySource(vertices: [.init(direction * 0.5), .init(direction * 0.94)])],
                                   elements: [SCNGeometryElement(indices: [UInt32(0), 1], primitiveType: .line)])
            let ink = SCNMaterial()
            ink.lightingModel = .constant
            ink.diffuse.contents = color
            axis.materials = [ink]
            let line = SCNNode(geometry: axis)
            line.categoryBitMask = 2
            scene.rootNode.addChildNode(line)

            let badge = SCNPlane(width: 0.37, height: 0.37)
            let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
                let letter = NSAttributedString(string: text, attributes: [
                    .foregroundColor: NSColor.black, .font: NSFont.systemFont(ofSize: 35, weight: .semibold)
                ])
                let size = letter.size()
                letter.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
                return true
            }
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = image
            material.isDoubleSided = true
            badge.materials = [material]
            let node = SCNNode(geometry: badge)
            node.simdPosition = direction * 1.07
            node.constraints = [SCNBillboardConstraint()]
            node.name = text
            node.categoryBitMask = 2
            scene.rootNode.addChildNode(node)
        }
        controls.attach(self)
    }

    required init?(coder: NSCoder) { nil }

    func updateOrientation(_ orientation: simd_quatf) {
        camera.simdPosition = orientation.act(SIMD3(0, 0, 4))
        camera.simdOrientation = orientation
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue]).first else { return }
        if let axis = axes.first(where: { $0.1 == hit.node.name }) {
            controls.orient(axis.0, fromViewCube: true)
        } else if hit.node.geometry is SCNBox {
            var direction = SIMD3<Float>(hit.localNormal)
            let point = SIMD3<Float>(hit.localCoordinates)
            for index in 0..<3 where abs(direction[index]) < 0.5 && abs(point[index]) > 0.36 {
                direction[index] = point[index] > 0 ? 1 : -1
            }
            controls.orient(direction, fromViewCube: true)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard window != nil, usesNumberKeys else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  !(self.window?.firstResponder is NSTextView),
                  let character = event.charactersIgnoringModifiers, let number = Int(character),
                  (1...6).contains(number) else { return event }
            let directions: [SIMD3<Float>] = [SIMD3(0, -1, 0), SIMD3(0, 1, 0), SIMD3(1, 0, 0),
                                                SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1)]
            self.controls.orient(directions[number - 1], fromViewCube: true)
            return nil
        }
    }

    deinit { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }
}
