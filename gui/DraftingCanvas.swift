import AppKit
import SceneKit
import SwiftUI
import simd

enum DraftingPaper {
    static let background = Palette.canvas
    static let ink = NSColor(srgbRed: 0.18, green: 0.145, blue: 0.115, alpha: 1)
    static let minorGrid = ink.withAlphaComponent(0.08)
    static let majorGrid = ink.withAlphaComponent(0.16)

    static func step(pixelsPerMM: Double, longestSide: Double) -> Double? {
        guard pixelsPerMM.isFinite, pixelsPerMM > 0, longestSide.isFinite else { return nil }
        let target = max(1, max(4, longestSide / 230) / pixelsPerMM)
        let power = pow(10, floor(log10(target)))
        let step = ([1.0, 2.0, 5.0, 10.0].first { $0 * power >= target } ?? 10) * power
        return step.isFinite && step > 0 ? step : nil
    }
}

struct DraftingPreview: NSViewRepresentable {
    let model: SCNNode?
    let frame: PreviewMesh.Frame?
    let side: DraftingSide
    let framing: DraftingFraming
    let baseline: Double
    let annotations: [DraftingAnnotation]
    let selected: UUID?
    let points: [SIMD2<Double>]
    let activeTool: DraftingTool?
    let pickingSurface: Bool
    let navigate: (DraftingFraming) -> Void
    let click: (SIMD2<Double>) -> Void
    var bodyColors: [Int: BodyColor] = [:]
    var anchor = DraftingAnchor.model
    var brush: ([SIMD2<Double>]) -> Void = { _ in }
    var selectBody: ((Int?, Bool) -> Void)?
    var editNote: (UUID) -> Void = { _ in }
    var pencilColor: BodyColor? = nil
    var pencilWidth = 1.6

    func makeNSView(context: Context) -> DraftingCanvas { DraftingCanvas() }

    func updateNSView(_ view: DraftingCanvas, context: Context) {
        view.navigate = navigate
        view.click = click
        view.brush = brush
        view.selectBody = selectBody
        view.editNote = editNote
        view.update(model: model, frame: frame, side: side, framing: framing, baseline: baseline,
                    annotations: annotations, selected: selected, points: points,
                    activeTool: activeTool, pickingSurface: pickingSurface, bodyColors: bodyColors, anchor: anchor,
                    pencilColor: pencilColor, pencilWidth: pencilWidth)
    }
}

final class DraftingCanvas: SCNView {
    private final class Body {
        let source: PreviewSurface
        let solid: SCNNode
        let edges = SCNNode()
        var bySide: [Data]?
        var building = false
        private var bodyColor: BodyColor?

        init(source: PreviewSurface, ink: SCNMaterial) {
            self.source = source
            let faces = SCNGeometryElement(data: source.triangleIndices, primitiveType: .triangles,
                primitiveCount: source.triangleIndices.count / 12, bytesPerIndex: 4)
            let shape = SCNGeometry(sources: [source.positions], elements: [faces])
            shape.materials = [ink]
            solid = SCNNode(geometry: shape)
            solid.name = source.name
            solid.categoryBitMask = DraftingCanvas.surfaceCategory
            edges.categoryBitMask = 2
            edges.renderingOrder = 2
            solid.addChildNode(edges)
        }

        func setColor(_ color: BodyColor?, paper: SCNMaterial) {
            guard bodyColor != color else { return }
            bodyColor = color
            guard let color, let tinted = paper.copy() as? SCNMaterial,
                  let background = paper.diffuse.contents as? NSColor else {
                solid.geometry?.materials = [paper]
                return
            }
            tinted.diffuse.contents = background.blended(withFraction: 0.48, of: color.nsColor) ?? color.nsColor
            solid.geometry?.materials = [tinted]
        }
    }

    private static let surfaceCategory = 1
    private let camera = SCNNode()
    private let lens = SCNCamera()
    private let paper = DraftingInk()
    private let sheetModel = SCNNode()
    private var bodies: [String: Body] = [:]
    private var model: SCNNode?
    private var bodyColors: [Int: BodyColor] = [:]
    private var worker: Task<Void, Never>?
    private var worldFrame: PreviewMesh.Frame?
    private var side: DraftingSide = .front
    private var framing = DraftingFraming(center: .zero, height: 1)
    private var baseline = 1.0
    private var pickingSurface = false
    private var started: NSPoint?
    private var lastDrag: NSPoint?
    var navigate: (DraftingFraming) -> Void = { _ in }
    var click: (SIMD2<Double>) -> Void = { _ in }
    var brush: ([SIMD2<Double>]) -> Void = { _ in }
    var selectBody: ((Int?, Bool) -> Void)?
    var editNote: (UUID) -> Void = { _ in }

    private let objectMaterial: SCNMaterial = {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = NSColor(srgbRed: 0.84, green: 0.80, blue: 0.74, alpha: 1)
        material.isDoubleSided = true
        return material
    }()

    private let lineMaterial: SCNMaterial = {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = NSColor(srgbRed: 0.55, green: 0.59, blue: 0.66, alpha: 1)
        material.readsFromDepthBuffer = true
        material.writesToDepthBuffer = false
        return material
    }()

    init() {
        super.init(frame: .zero, options: nil)
        let scene = SCNScene()
        self.scene = scene
        backgroundColor = DraftingPaper.background
        allowsCameraControl = false
        antialiasingMode = .multisampling4X
        camera.camera = lens
        lens.usesOrthographicProjection = true
        lens.projectionDirection = .vertical
        lens.zNear = 1
        lens.zFar = 12
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(sheetModel)
        pointOfView = camera
        addSubview(paper)
        setAccessibilityLabel(ui("Drawing Sheet"))
    }

    required init?(coder: NSCoder) { nil }
    deinit { worker?.cancel() }

    override var isOpaque: Bool { true }

    func update(model: SCNNode?, frame: PreviewMesh.Frame?, side: DraftingSide, framing: DraftingFraming,
                baseline: Double, annotations: [DraftingAnnotation], selected: UUID?, points: [SIMD2<Double>],
                activeTool: DraftingTool?, pickingSurface: Bool, bodyColors: [Int: BodyColor] = [:],
                anchor: DraftingAnchor = .model, pencilColor: BodyColor? = nil, pencilWidth: Double = 1.6) {
        let changeSide = side != self.side
        let changeCamera = changeSide || framing != self.framing || frame != worldFrame
        self.worldFrame = frame
        self.side = side
        self.framing = framing
        self.baseline = baseline
        self.pickingSurface = pickingSurface
        let changedColors = self.bodyColors != bodyColors
        self.bodyColors = bodyColors
        if changeSide || paper.framing != framing || paper.annotations != annotations ||
            paper.selected != selected || paper.points != points || paper.activeTool != activeTool ||
            paper.anchor != anchor || paper.pencilColor != pencilColor || paper.pencilWidth != pencilWidth {
            if changeSide || activeTool != .pencil { paper.freehand.removeAll() }
            if changeSide { paper.cursor = nil }
            paper.anchor = anchor
            paper.framing = framing
            paper.annotations = annotations
            paper.selected = selected
            paper.points = points
            paper.activeTool = activeTool
            paper.pencilColor = pencilColor
            paper.pencilWidth = pencilWidth
            paper.needsDisplay = true
        }
        if changeCamera { applyCamera() }
        if changeSide { for body in bodies.values { installEdges(on: body) } }
        if self.model !== model {
            self.model = model
            replaceModel(model)
        }
        if changedColors {
            for (name, body) in bodies {
                body.setColor(Int(name).flatMap { bodyColors[$0] }, paper: objectMaterial)
            }
        }
    }

    private func replaceModel(_ model: SCNNode?) {
        var retained: [String: Body] = [:]
        for case let source as PreviewSurface in model?.childNodes ?? [] {
            guard let name = source.name else { continue }
            if let existing = bodies[name], existing.source === source { retained[name] = existing }
            else {
                let body = Body(source: source, ink: objectMaterial)
                body.setColor(Int(name).flatMap { bodyColors[$0] }, paper: objectMaterial)
                retained[name] = body
                sheetModel.addChildNode(body.solid)
            }
        }
        for (name, body) in bodies where retained[name] !== body { body.solid.removeFromParentNode() }
        bodies = retained
        if worker == nil {
            worker = Task { @MainActor [weak self] in
                while !Task.isCancelled, let pending = self?.nextOutline() {
                    let data = await Task.detached(priority: .utility) {
                        DraftingEdges.build(positions: pending.points, triangles: pending.faces)
                    }.value
                    guard !Task.isCancelled else { return }
                    self?.finishOutline(data, name: pending.name, identity: pending.identity)
                }
                self?.worker = nil
            }
        }
    }

    private func nextOutline() -> (name: String, identity: ObjectIdentifier, points: Data, faces: Data)? {
        guard let (name, body) = bodies.first(where: { $0.value.bySide == nil && !$0.value.building }) else { return nil }
        body.building = true
        return (name, ObjectIdentifier(body), body.source.positions.data, body.source.triangleIndices)
    }

    private func finishOutline(_ data: [Data], name: String, identity: ObjectIdentifier) {
        guard let body = bodies[name], ObjectIdentifier(body) == identity else { return }
        body.bySide = data
        installEdges(on: body)
    }

    private func installEdges(on body: Body) {
        guard let indices = body.bySide?[side.index], !indices.isEmpty else {
            body.edges.geometry = nil
            return
        }
        let element = SCNGeometryElement(data: indices, primitiveType: .line,
                                         primitiveCount: indices.count / 8, bytesPerIndex: 4)
        let outline = SCNGeometry(sources: [body.source.positions], elements: [element])
        outline.materials = [lineMaterial]
        body.edges.geometry = outline
        body.edges.simdPosition = SIMD3<Float>(side.normal) * 0.0001
    }

    private func applyCamera() {
        guard let worldFrame, framing.isValid else { return }
        let center = side.project(SIMD3<Double>(worldFrame.center))
        let p = (framing.center - center) * (2 / Double(worldFrame.diameter))
        let offset = side.right * p.x + side.up * p.y + side.normal * 5
        camera.simdPosition = SIMD3<Float>(offset)
        camera.simdOrientation = simd_quatf(simd_float3x3(columns: (
            SIMD3<Float>(side.right), SIMD3<Float>(side.up), SIMD3<Float>(side.normal))))
        lens.orthographicScale = framing.height / Double(worldFrame.diameter)
    }

    override func layout() {
        super.layout()
        paper.frame = bounds
    }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                                                             .activeInKeyWindow, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }

    private var size: SIMD2<Double> { SIMD2(Double(bounds.width), Double(bounds.height)) }

    private func toVector(_ p: NSPoint) -> SIMD2<Double> { SIMD2(Double(p.x), Double(p.y)) }

    private func location(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    override func mouseMoved(with event: NSEvent) {
        let previous = paper.cursor
        let next = framing.sheetPoint(at: toVector(location(event)), viewSize: size)
        paper.cursor = next
        if paper.showsCursorPreview, previous.map(paper.anchor.snap) != paper.anchor.snap(next) {
            paper.needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard paper.cursor != nil else { return }
        paper.cursor = nil
        if paper.showsCursorPreview { paper.needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        started = location(event)
        lastDrag = nil
        if paper.activeTool == .pencil, let started {
            paper.freehand = [framing.sheetPoint(at: toVector(started), viewSize: size)]
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let started else { return }
        let point = location(event)
        if paper.activeTool == .pencil {
            appendStrokePoint(at: point)
            return
        }
        if lastDrag == nil, hypot(point.x - started.x, point.y - started.y) < 4 { return }
        let previous = lastDrag ?? started
        lastDrag = point
        pan(x: point.x - previous.x, y: point.y - previous.y)
    }

    override func mouseUp(with event: NSEvent) {
        defer { started = nil; lastDrag = nil }
        guard started != nil, lastDrag == nil else { return }
        let pixel = location(event)
        if paper.activeTool == .pencil {
            appendStrokePoint(at: pixel)
            let stroke = paper.freehand
            paper.freehand.removeAll()
            paper.needsDisplay = true
            brush(stroke)
        } else if pickingSurface {
            if let point = surfacePoint(at: pixel, snap: event.modifierFlags.contains(.shift)) { click(point) }
        } else if paper.activeTool == nil, let selectBody {
            if let text = paper.textAnnotation(at: paper.convert(pixel, from: self)) {
                editNote(text)
                return
            }
            let id = surfaceHit(at: pixel)?.node.name.flatMap { Int($0) }
            selectBody(id, event.modifierFlags.contains(.shift))
        } else {
            click(framing.sheetPoint(at: toVector(pixel), viewSize: size))
        }
    }

    private func appendStrokePoint(at pixel: NSPoint) {
        let position = framing.sheetPoint(at: toVector(pixel), viewSize: size)
        guard let last = paper.freehand.last, paper.freehand.count < 8192,
              simd_distance(position, last) * framing.pixelsPerMM(viewSize: size) >= 1.5 else { return }
        paper.freehand.append(position)
        paper.needsDisplay = true
    }

    override func rightMouseDragged(with event: NSEvent) { pan(x: event.deltaX, y: -event.deltaY) }
    override func otherMouseDragged(with event: NSEvent) { pan(x: event.deltaX, y: -event.deltaY) }

    override func scrollWheel(with event: NSEvent) {
        if NavigationStyle.usesTrackpadNavigation(event) {
            guard event.momentumPhase.isEmpty, paper.freehand.isEmpty else { return }
            pan(x: event.scrollingDeltaX, y: event.scrollingDeltaY)
            return
        }
        let speed = event.hasPreciseScrollingDeltas ? 0.007 : 0.035
        let factor = exp(max(-0.5, min(0.5, -event.scrollingDeltaY * speed)))
        zoom(factor, at: location(event))
    }

    override func magnify(with event: NSEvent) {
        zoom(1 / max(0.1, 1 + event.magnification), at: location(event))
    }

    private func zoom(_ factor: Double, at point: NSPoint) {
        setFraming(framing.zooming(by: factor, around: toVector(point), viewSize: size, baseline: baseline))
    }

    private func pan(x: Double, y: Double) {
        var moved = framing
        moved.center -= SIMD2(x, y) / framing.pixelsPerMM(viewSize: size)
        setFraming(moved)
    }

    private func setFraming(_ value: DraftingFraming) {
        guard value.isValid, value != framing else { return }
        framing = value
        paper.framing = value
        applyCamera()
        paper.needsDisplay = true
        navigate(value)
    }

    private func surfaceHit(at pixel: NSPoint) -> SCNHitTestResult? {
        hitTest(pixel, options: [.categoryBitMask: Self.surfaceCategory, .backFaceCulling: false,
                                 .searchMode: SCNHitTestSearchMode.closest.rawValue]).first
    }

    private func surfacePoint(at pixel: NSPoint, snap: Bool) -> SIMD2<Double>? {
        guard let frame = worldFrame, let hit = surfaceHit(at: pixel) else { return nil }

        func world(_ point: SIMD3<Double>) -> SIMD2<Double> {
            side.project(SIMD3<Double>(frame.center) + point * (Double(frame.diameter) / 2))
        }
        let local = hit.localCoordinates
        let exact = world(SIMD3(Double(local.x), Double(local.y), Double(local.z)))
        guard snap, let name = hit.node.name, let body = bodies[name], hit.faceIndex >= 0 else { return exact }
        let sheetPixel = toVector(pixel)
        let index = hit.faceIndex * 3
        return body.source.triangleIndices.withUnsafeBytes { bytes in
            let faces = bytes.bindMemory(to: UInt32.self)
            guard index + 2 < faces.count else { return exact }
            return body.source.positions.data.withUnsafeBytes { bytes in
                let positions = bytes.bindMemory(to: SIMD3<Float>.self)
                let candidates = faces[index...index + 2].compactMap { id -> SIMD2<Double>? in
                    guard Int(id) < positions.count else { return nil }
                    return world(SIMD3<Double>(positions[Int(id)]))
                }
                let best = candidates.min {
                    simd_distance(framing.pixel(for: $0, viewSize: size), sheetPixel)
                        < simd_distance(framing.pixel(for: $1, viewSize: size), sheetPixel)
                }
                if let best, simd_distance(framing.pixel(for: best, viewSize: size), sheetPixel) < 12 { return best }
                return exact
            }
        }
    }
}

private final class DraftingInk: NSView {
    var framing = DraftingFraming(center: .zero, height: 1)
    var annotations: [DraftingAnnotation] = []
    var selected: UUID?
    var points: [SIMD2<Double>] = []
    var activeTool: DraftingTool?
    var cursor: SIMD2<Double>?
    var anchor = DraftingAnchor.model
    var freehand: [SIMD2<Double>] = []
    var pencilColor: BodyColor?
    var pencilWidth = 1.6
    private let ink = DraftingPaper.ink
    private let accent = PresentationStyle.accentColor

    var showsCursorPreview: Bool {
        guard let activeTool, activeTool != .pencil else { return false }
        return anchor == .grid || isPlacing(activeTool) || isSketching(activeTool)
    }

    private func isPlacing(_ tool: DraftingTool) -> Bool {
        points.count == tool.pointCount && tool.hasPlacement
    }

    private func isSketching(_ tool: DraftingTool) -> Bool {
        tool.isSketch && points.count == 1
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !bounds.isEmpty, framing.isValid else { return }
        let size = SIMD2(Double(bounds.width), Double(bounds.height))
        let ppu = framing.pixelsPerMM(viewSize: size)
        func pixel(_ point: SIMD2<Double>) -> NSPoint {
            let p = framing.pixel(for: point, viewSize: size)
            return NSPoint(x: p.x, y: p.y)
        }
        drawGrid(size: size, ppu: ppu, pixel: pixel)
        for annotation in annotations { draw(annotation, isActive: annotation.id == selected, ppu: ppu, pixel: pixel) }
        if let first = freehand.first {
            let preview = DraftingAnnotation(tool: .pencil, points: freehand, placement: first,
                                             pencilColor: pencilColor, pencilWidth: pencilWidth)
            draw(preview, isActive: true, ppu: ppu, pixel: pixel)
        }
        if showsCursorPreview, let cursor = cursor.map(anchor.snap), let activeTool {
            let sketching = isSketching(activeTool)
            if isPlacing(activeTool) || sketching {
                let preview = DraftingAnnotation(tool: activeTool,
                    points: sketching ? points + [cursor] : points, placement: cursor, note: ui("Note"))
                draw(preview, isActive: true, ppu: ppu, pixel: pixel)
            }
            if anchor == .grid {
                let p = pixel(cursor)
                accent.setStroke()
                NSBezierPath(ovalIn: NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).stroke()
            }
        }
        accent.setFill()
        for point in points {
            let p = pixel(point)
            NSBezierPath(ovalIn: NSRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)).fill()
        }
    }

    func textAnnotation(at point: NSPoint) -> UUID? {
        let size = SIMD2(Double(bounds.width), Double(bounds.height))
        let ppu = framing.pixelsPerMM(viewSize: size)
        return annotations.reversed().first { annotation in
            guard annotation.tool.isText, let label = annotation.layout(clearance: 9 / ppu)?.label else { return false }
            let position = framing.pixel(for: label, viewSize: size)
            let text = labelText(annotation, color: ink)
            return labelRect(text, at: NSPoint(x: position.x, y: position.y)).insetBy(dx: -6, dy: -5).contains(point)
        }?.id
    }

    private func labelText(_ annotation: DraftingAnnotation, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: annotation.displayedValue, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: color
        ])
    }

    private func labelRect(_ text: NSAttributedString, at point: NSPoint) -> NSRect {
        let size = text.size()
        return NSRect(x: point.x - size.width / 2, y: point.y + 4, width: size.width, height: size.height)
    }

    private func drawGrid(size: SIMD2<Double>, ppu: Double, pixel: (SIMD2<Double>) -> NSPoint) {
        let left = framing.sheetPoint(at: .zero, viewSize: size)
        let right = framing.sheetPoint(at: size, viewSize: size)
        guard let step = DraftingPaper.step(pixelsPerMM: ppu, longestSide: max(size.x, size.y)) else { return }
        let fine = NSBezierPath(), major = NSBezierPath()
        for axis in 0...1 {
            var coordinate = ceil(left[axis] / step) * step
            var remaining = 256
            while coordinate <= right[axis], remaining > 0 {
                var a = left, b = right
                a[axis] = coordinate
                b[axis] = coordinate
                let large = abs(coordinate / (5 * step) - (coordinate / (5 * step)).rounded()) < 0.001
                let path = large ? major : fine
                path.move(to: pixel(a))
                path.line(to: pixel(b))
                coordinate += step
                remaining -= 1
            }
        }
        DraftingPaper.minorGrid.setStroke()
        fine.lineWidth = 0.55
        fine.stroke()
        DraftingPaper.majorGrid.setStroke()
        major.lineWidth = 0.7
        major.stroke()
    }

    private func draw(_ annotation: DraftingAnnotation, isActive: Bool, ppu: Double,
                      pixel: (SIMD2<Double>) -> NSPoint) {
        guard let layout = annotation.layout(clearance: 9 / ppu) else { return }
        let color = annotation.tool == .pencil ? annotation.pencilColor?.nsColor ?? ink : (isActive ? accent : ink)
        func stroke(_ segments: [DraftingLine], color: NSColor, width: CGFloat, dashed: Bool = false) {
            guard !segments.isEmpty else { return }
            let path = NSBezierPath()
            path.lineWidth = width
            if dashed { path.setLineDash([8, 3, 2, 3], count: 4, phase: 0) }
            for segment in segments {
                path.move(to: pixel(segment.from))
                path.line(to: pixel(segment.to))
            }
            color.setStroke()
            path.stroke()
        }
        stroke(layout.guides, color: color.withAlphaComponent(0.68), width: 0.75)
        stroke(layout.lines, color: color, width: 1, dashed: annotation.tool == .centerline)
        if let first = layout.arc.first {
            let arc = NSBezierPath()
            arc.move(to: pixel(first))
            for p in layout.arc.dropFirst() { arc.line(to: pixel(p)) }
            color.setStroke()
            arc.lineJoinStyle = .round
            arc.lineCapStyle = .round
            arc.lineWidth = annotation.tool == .pencil ? CGFloat(annotation.inkWidth) : 1
            arc.stroke()
        }
        color.setFill()
        for arrow in layout.arrows {
            let a = pixel(arrow.from), b = pixel(arrow.to)
            let dir = SIMD2(Double(b.x - a.x), Double(b.y - a.y))
            let length = simd_length(dir)
            guard length > 0.0001 else { continue }
            let d = dir / length
            let tail = SIMD2(Double(a.x), Double(a.y)) + d * 7
            let normal = SIMD2(-d.y, d.x) * 2.7
            let triangle = NSBezierPath()
            triangle.move(to: a)
            triangle.line(to: NSPoint(x: tail.x + normal.x, y: tail.y + normal.y))
            triangle.line(to: NSPoint(x: tail.x - normal.x, y: tail.y - normal.y))
            triangle.close()
            triangle.fill()
        }
        if let position = layout.cross {
            let p = pixel(position), mark = NSBezierPath()
            mark.move(to: NSPoint(x: p.x - 4, y: p.y))
            mark.line(to: NSPoint(x: p.x + 4, y: p.y))
            mark.move(to: NSPoint(x: p.x, y: p.y - 4))
            mark.line(to: NSPoint(x: p.x, y: p.y + 4))
            color.setStroke()
            mark.stroke()
        }
        guard let label = layout.label else { return }
        let text = labelText(annotation, color: color)
        let rect = labelRect(text, at: pixel(label))
        DraftingPaper.background.setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: -3, dy: -1),
                     xRadius: 3, yRadius: 3).fill()
        text.draw(at: rect.origin)
    }
}
