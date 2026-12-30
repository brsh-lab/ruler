import AppKit
import QuartzCore
import SceneKit
import simd

enum CADHandle: Equatable {
    case ring(CADAxis)
    case arrow(CADAxis)
    case normal, hinge, crossHinge

    var color: NSColor {
        switch self {
        case .ring(let axis), .arrow(let axis):
            switch axis {
            case .x: .systemRed
            case .y: .systemGreen
            case .z: .systemBlue
            }
        case .normal: PresentationStyle.accentColor
        case .hinge: .systemRed
        case .crossHinge: .systemGreen
        }
    }

    var rotates: Bool {
        switch self {
        case .ring, .hinge, .crossHinge: true
        default: false
        }
    }
}

struct CADGizmo: Equatable {
    let center: SIMD3<Float>
    let handles: [CADHandle]
    var normal = SIMD3<Float>(0, 0, 1)
    var active: CADHandle? = nil
    var right = SIMD3<Float>(1, 0, 0)
    var up = SIMD3<Float>(0, 1, 0)

    func direction(_ handle: CADHandle) -> SIMD3<Float> {
        switch handle {
        case .ring(let axis), .arrow(let axis): SIMD3<Float>(axis.vector)
        case .normal: normal
        case .hinge: right
        case .crossHinge: up
        }
    }
}

struct CADVisualTransform: Equatable {
    let ids: Set<Int>
    let pivot: SIMD3<Float>
    let translation: SIMD3<Float>
    let rotation: simd_quatf

    var matrix: simd_float4x4 {
        var transform = simd_float4x4(rotation)
        transform.columns.3 = SIMD4(pivot + translation - rotation.act(pivot), 1)
        return transform
    }
}

struct CADOverlay: Equatable {
    struct Path: Equatable {
        let points: [SIMD3<Float>]
        var closed = false
        var fill = false
        var muted = false
        var reference = false
        var cutLine = false
        var ctID: UUID?
        var ctLabel: String?
    }

    struct Surface: Equatable {
        let points: [SIMD3<Float>]
        let triangles: [UInt32]
        var shaded = false
    }

    struct Paint: Equatable {
        let points: [SIMD3<Float>]
        let radius: SIMD3<Float>
        let erase: Bool
    }

    struct Brush: Equatable {
        let radius: Float
        let erasing: Bool
        var orbitOnly = false
    }

    var gizmo: CADGizmo? = nil
    var surfaces: [Surface] = []
    var paths: [Path] = []
    var paint: [Paint] = []
    var brush: Brush? = nil
    var marks: [SIMD3<Float>] = []
    var transform: CADVisualTransform? = nil
    var grids: [CADGrid] = []
    var gridBadges = true
    var sketchPlaneCenter: SIMD3<Float>? = nil
    var surfaceTraces: [[SIMD3<Float>]] = []
}

struct CADTraceHit {
    let body: Int
    let position: SIMD3<Float>
    let normal: SIMD3<Float>
    let unitsPerPoint: Double
}

enum CADTraceEvent {
    case begin(CADTraceHit?)
    case sample(CADTraceHit?)
}

struct CADPress {
    let handle: CADHandle
    let center: SIMD3<Double>
    let axis: SIMD3<Double>
    let tangent: SIMD2<Double>
    let pointer: MeasurePointer
}

enum CADPointerEvent {
    case begin(CADPress)
    case change(MeasurePointer)
    case end(MeasurePointer)
    case sketchClick(MeasurePointer, double: Bool)
    case sketchMove(MeasurePointer)
    case sketchStroke(MeasurePointer, finishing: Bool)
    case sketchPoint(Int, MeasurePointer)
    case activatePlane(UUID)
}

struct CADHandleDrag {
    let press: CADPress
    private var pointer: MeasurePointer
    private(set) var amount = 0.0

    init(_ press: CADPress) {
        self.press = press
        self.pointer = press.pointer
    }

    private func radial(_ pointer: MeasurePointer) -> SIMD3<Double>? {
        guard let p = pointer.onPlane(center: press.center, normal: press.axis) else { return nil }
        let v = p - press.center
        return simd_length(v) > 1e-8 ? simd_normalize(v) : nil
    }

    private func alongAxis(_ pointer: MeasurePointer) -> Double? {
        let alignment = simd_dot(press.axis, pointer.rayDirection)
        let denominator = 1 - alignment * alignment
        guard denominator > 0.025 else { return nil }
        let delta = pointer.rayOrigin - press.center
        return (simd_dot(press.axis, delta) - alignment * simd_dot(pointer.rayDirection, delta)) / denominator
    }

    mutating func update(_ next: MeasurePointer) {
        let pixels = simd_dot(press.tangent, next.position - pointer.position)
        let change: Double
        if press.handle.rotates {
            let facesCamera = min(abs(simd_dot(press.axis, pointer.rayDirection)),
                                  abs(simd_dot(press.axis, next.rayDirection))) > 0.19
            if facesCamera, let a = radial(pointer), let b = radial(next) {
                change = atan2(simd_dot(press.axis, simd_cross(a, b)), simd_dot(a, b))
            } else {
                change = pixels / 53
            }
        } else if let a = alongAxis(pointer), let b = alongAxis(next) {
            change = b - a
        } else {
            change = pixels * press.pointer.unitsPerPoint
        }
        if change.isFinite { amount += change }
        pointer = next
    }
}

extension MeasurePointer {
    func onPlane(center: SIMD3<Double>, normal: SIMD3<Double>) -> SIMD3<Double>? {
        let denominator = simd_dot(normal, rayDirection)
        guard abs(denominator) > 1e-5 else { return nil }
        let depth = simd_dot(normal, center - rayOrigin) / denominator
        return depth.isFinite && depth >= 0 ? rayOrigin + rayDirection * depth : nil
    }
}

struct CADSketch: Codable, Equatable {
    var origin: SIMD3<Double>
    var right: SIMD3<Double>
    var up: SIMD3<Double>
    var offset = 0.0
    var points: [SIMD2<Double>] = []
    var smooth = true
    var periodicSpline: Bool? = nil
    var planeID: UUID? = nil
    var normal: SIMD3<Double> { simd_normalize(simd_cross(right, up)) }
    var center: SIMD3<Double> { origin + normal * offset }
    var profileCenter: SIMD3<Double> {
        guard !points.isEmpty else { return center }
        return world(points.reduce(.zero, +) / Double(points.count))
    }

    func world(_ p: SIMD2<Double>) -> SIMD3<Double> { center + p.x * right + p.y * up }

    func position(_ p: SIMD3<Double>) -> SIMD2<Double> {
        let offset = p - center
        return SIMD2(simd_dot(offset, right), simd_dot(offset, up))
    }

    func segments(closed: Bool) -> [[SIMD2<Double>]] {
        let count = points.count
        guard count > 1 else { return [] }
        return (0..<(closed ? count : count - 1)).map { index in
            let a = points[index], b = points[(index + 1) % count]
            guard smooth, count >= 3 else { return [a, b] }
            let previous = index > 0 ? points[index - 1] : (closed ? points[count - 1] : a)
            let following = index + 2 < count ? points[index + 2] : (closed ? points[(index + 2) % count] : b)
            if closed && periodicSpline == true {
                // Uniform cubic B-spline span in Bézier form, including the closing seam.
                let start = (previous + a * 4 + b) / 6
                let end = (a + b * 4 + following) / 6
                return [start, (a * 2 + b) / 3, (a + b * 2) / 3, end]
            }
            // Restrict handles on unevenly spaced points to avoid loops near close vertices.
            func handle(_ direction: SIMD2<Double>) -> SIMD2<Double> {
                let length = simd_length(direction)
                return length > 0 ? direction * min(1.0 / 6, simd_length(b - a) / (3 * length)) : .zero
            }
            return [a, a + handle(b - previous), b - handle(following - a), b]
        }
    }

    func samples(closed: Bool, subdivisions: Int = 10) -> [SIMD2<Double>] {
        var samples = segments(closed: closed).flatMap { segment in
            guard segment.count == 4 else { return [segment[0]] }
            return (0..<subdivisions).map { index in
                let t = Double(index) / Double(subdivisions), s = 1 - t
                return segment[0] * (s * s * s) + segment[1] * (3 * s * s * t)
                    + segment[2] * (3 * s * t * t) + segment[3] * (t * t * t)
            }
        }
        if !closed, let last = points.last { samples.append(last) }
        return samples
    }

    func isSimple(closed: Bool = true) -> Bool {
        let loop = samples(closed: closed)
        guard points.count >= (closed ? 3 : 2), loop.count >= 2 else { return false }
        if closed {
            let area = loop.indices.reduce(0.0) { area, i in
                area + Self.cross(loop[i] - loop[0], loop[(i + 1) % loop.count] - loop[0])
            }
            guard area.isFinite, abs(area) > 1e-8 else { return false }
        }
        let count = closed ? loop.count : loop.count - 1
        for i in 0..<count {
            let a = loop[i], b = loop[(i + 1) % loop.count]
            guard simd_distance_squared(a, b) > 1e-18 else { return false }
            guard i + 2 < count else { continue }
            for j in (i + 2)..<count where !closed || i != 0 || j != count - 1 {
                let c = loop[j], d = loop[(j + 1) % loop.count]
                if max(a.x, b.x) < min(c.x, d.x) || max(c.x, d.x) < min(a.x, b.x)
                    || max(a.y, b.y) < min(c.y, d.y) || max(c.y, d.y) < min(a.y, b.y) { continue }
                let ac = Self.cross(b - a, c - a), ad = Self.cross(b - a, d - a)
                let ca = Self.cross(d - c, a - c), cb = Self.cross(d - c, b - c)
                if ac * ad <= 0 && ca * cb <= 0 { return false }
            }
        }
        return true
    }

    private static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        a.x * b.y - a.y * b.x
    }
}

final class CADOverlayView: NSView {
    struct DrawnPath {
        let points: [CGPoint]
        let ink: NSColor
        let width: CGFloat
        var closed = false
        var fill = false
        var handle: CADHandle? = nil
    }

    var paths: [DrawnPath] = []
    struct PaintedPath {
        let points: [CGPoint]
        let radius: CGFloat
        let erase: Bool
    }
    var paint: [PaintedPath] = []
    var marks: [CGPoint] = []
    struct Badge {
        let id: UUID
        let name: String
        let point: CGPoint
        var isMeasurement = false
        let color: NSColor
    }
    var badges: [Badge] = []
    private var brushRing: CAShapeLayer?
    private var brushBorder: CAShapeLayer?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setBrushCursor(center: CGPoint?, radius: CGFloat = 0, erasing: Bool = false) {
        guard let center, radius.isFinite, radius > 0 else {
            brushBorder?.isHidden = true
            return
        }
        if brushBorder == nil {
            wantsLayer = true
            let border = CAShapeLayer()
            border.fillColor = nil
            border.strokeColor = NSColor.black.withAlphaComponent(0.85).cgColor
            border.lineWidth = 3
            let ring = CAShapeLayer()
            ring.fillColor = nil
            ring.lineWidth = 1.35
            border.addSublayer(ring)
            layer?.addSublayer(border)
            brushBorder = border
            brushRing = ring
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        if brushBorder?.bounds != rect {
            let circle = CGPath(ellipseIn: rect, transform: nil)
            brushBorder?.bounds = rect
            brushBorder?.path = circle
            brushRing?.frame = rect
            brushRing?.path = circle
        }
        brushBorder?.position = center
        brushRing?.strokeColor = (erasing ? NSColor.systemRed : PresentationStyle.accentColor).cgColor
        brushBorder?.isHidden = false
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        if !paint.isEmpty, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setAlpha(0.58)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setFillColor(PresentationStyle.accentColor.cgColor)
            context.setStrokeColor(PresentationStyle.accentColor.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for stroke in paint {
                guard let first = stroke.points.first else { continue }
                context.setBlendMode(stroke.erase ? .clear : .normal)
                let radius = stroke.radius
                if stroke.points.count == 1 {
                    context.fillEllipse(in: CGRect(x: first.x - radius, y: first.y - radius,
                                                   width: 2 * radius, height: 2 * radius))
                } else {
                    context.setLineWidth(2 * radius)
                    context.beginPath()
                    context.addLines(between: stroke.points)
                    context.strokePath()
                }
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }
        for item in paths {
            guard let first = item.points.first else { continue }
            let line = NSBezierPath()
            line.move(to: first)
            for point in item.points.dropFirst() { line.line(to: point) }
            if item.closed { line.close() }
            if item.fill {
                item.ink.withAlphaComponent(0.17).setFill()
                line.fill()
            }
            line.lineWidth = item.width
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            item.ink.setStroke()
            line.stroke()
        }
        for (index, point) in marks.enumerated() {
            let radius: CGFloat = index == 0 ? 4.2 : 2.8
            let dot = NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                 width: radius * 2, height: radius * 2))
            PresentationStyle.accentColor.setFill()
            dot.fill()
        }
        for badge in badges {
            let rect = badgeFrame(badge)
            NSColor(white: 0.08, alpha: 0.84).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let text = badge.name as NSString
            text.draw(in: rect.insetBy(dx: 5, dy: 3), withAttributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: badge.color
            ])
        }
    }

    func plane(at point: CGPoint) -> UUID? {
        badges.reversed().first { !$0.isMeasurement && badgeFrame($0).contains(point) }?.id
    }

    private func badgeFrame(_ badge: Badge) -> CGRect {
        CGRect(x: badge.point.x + 5, y: badge.point.y + 5,
               width: min(155, CGFloat(badge.name.count) * 7 + 15), height: 20)
    }

    func mark(at point: CGPoint) -> Int? {
        marks.firstIndex { hypot($0.x - point.x, $0.y - point.y) < 10 }
    }

    func handle(at point: CGPoint) -> (CADHandle, SIMD2<Double>)? {
        var hit: (CADHandle, SIMD2<Double>)?
        var distance = 9.0
        let p = SIMD2(Double(point.x), Double(point.y))
        for path in paths {
            guard let handle = path.handle else { continue }
            for (a, b) in zip(path.points, path.points.dropFirst()) {
                let start = SIMD2(Double(a.x), Double(a.y))
                let v = SIMD2(Double(b.x - a.x), Double(b.y - a.y))
                let length = simd_length(v)
                guard length > 0.3 else { continue }
                let unit = v / length
                let closest = start + unit * simd_clamp(simd_dot(unit, p - start), 0, length)
                let current = simd_distance(closest, p)
                if current < distance {
                    hit = (handle, unit)
                    distance = current
                }
            }
        }
        return hit
    }
}

struct CADPose {
    private var baseRotation = simd_quatd(angle: 0, axis: CADAxis.z.vector)
    private var baseTranslation = SIMD3<Double>.zero
    private(set) var handle: CADHandle? = nil
    private var axis = CADAxis.z.vector
    var amount = 0.0

    func active(_ defaultHandle: CADHandle) -> CADHandle { handle ?? defaultHandle }

    var rotation: simd_quatd {
        guard handle?.rotates == true, amount.isFinite else { return baseRotation }
        return simd_normalize(simd_quatd(angle: amount * .pi / 180, axis: axis) * baseRotation)
    }

    var translation: SIMD3<Double> {
        guard case .arrow(let axis) = handle, amount.isFinite else { return baseTranslation }
        return baseTranslation + axis.vector * amount
    }

    var hasRotation: Bool { simd_length_squared(rotation.imag) > 1e-16 }
    var hasTranslation: Bool { simd_length_squared(translation) > 1e-16 }

    mutating func begin(_ next: CADHandle, direction: SIMD3<Double>? = nil) {
        baseRotation = rotation
        baseTranslation = translation
        amount = 0
        handle = next
        if let direction { axis = direction }
        else if case .ring(let worldAxis) = next { axis = worldAxis.vector }
    }
}

// Tessellate only triangles near the brush boundary, in model millimetres.
// A depth-tested mesh follows the bone when orbiting, unlike a screen-space stroke.
enum CADPaintMask {
    private struct Stamp {
        let center: SIMD3<Float>
        let normal: SIMD3<Float>
        let radius: Float
        let erase: Bool
    }

    static func make(mesh: PreviewMesh, frame: PreviewMesh.Frame, strokes: [CADPaintStroke]) -> CADOverlay.Surface? {
        let stamps = strokes.reversed().flatMap { stroke in
            stroke.points.reversed().map {
                Stamp(center: SIMD3<Float>($0.position), normal: SIMD3<Float>($0.normal),
                      radius: Float(stroke.radius), erase: stroke.erase)
            }
        }
        guard !stamps.isEmpty else { return nil }
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for stamp in stamps {
            low = simd_min(low, stamp.center - stamp.radius)
            high = simd_max(high, stamp.center + stamp.radius)
        }
        var vertices: [SIMD3<Float>] = []
        func visit(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>,
                   _ normal: SIMD3<Float>, _ candidates: [Stamp], _ depth: Int) {
            guard !Task.isCancelled, vertices.count < 600_000 else { return }
            let center = (a + b + c) / 3
            let extent = max(simd_distance(a, center), simd_distance(b, center), simd_distance(c, center))
            var nearby: [Stamp] = []
            var paint: Bool?
            for stamp in candidates {
                let d = simd_distance(stamp.center, center)
                if d > extent + stamp.radius || simd_dot(normal, stamp.normal) < 0.1 { continue }
                if paint == nil && d <= stamp.radius { paint = !stamp.erase }
                if d + extent <= stamp.radius {
                    if nearby.isEmpty {
                        if !stamp.erase { vertices += [a,b,c].map { ($0 + normal * 0.012 - frame.center) * (2 / frame.diameter) } }
                        return
                    }
                    nearby.append(stamp)
                    break
                }
                nearby.append(stamp)
            }
            guard let first = nearby.first else { return }
            if depth >= 10 || extent < min(0.13, first.radius * 0.09) {
                if paint == true { vertices += [a,b,c].map { ($0 + normal * 0.012 - frame.center) * (2 / frame.diameter) } }
                return
            }
            let ab = (a+b)/2, bc = (b+c)/2, ca = (c+a)/2
            visit(a,ab,ca,normal,nearby,depth+1)
            visit(ab,b,bc,normal,nearby,depth+1)
            visit(ca,bc,c,normal,nearby,depth+1)
            visit(ab,bc,ca,normal,nearby,depth+1)
        }
        for i in stride(from: 0, to: mesh.triangles.count, by: 3) {
            if Task.isCancelled { return nil }
            let a = mesh.points[Int(mesh.triangles[i])]
            let b = mesh.points[Int(mesh.triangles[i+1])]
            let c = mesh.points[Int(mesh.triangles[i+2])]
            let lo = simd_min(a, simd_min(b,c)), hi = simd_max(a, simd_max(b,c))
            if hi.x < low.x || hi.y < low.y || hi.z < low.z || lo.x > high.x || lo.y > high.y || lo.z > high.z { continue }
            let cross = simd_cross(b-a,c-a)
            guard simd_length_squared(cross) > 1e-18 else { continue }
            visit(a,b,c,simd_normalize(cross),stamps,0)
        }
        guard !vertices.isEmpty else { return nil }
        return .init(points: vertices, triangles: Array(0..<UInt32(vertices.count)), shaded: true)
    }
}
