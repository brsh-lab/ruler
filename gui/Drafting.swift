import Foundation
import simd

enum DraftingSide: String, CaseIterable, Codable, Identifiable {
    case front, back, right, left, top, bottom

    var id: Self { self }

    var title: String {
        switch self {
        case .front: ui("Front")
        case .back: ui("Rear View")
        case .right: ui("From Right")
        case .left: ui("From Left")
        case .top: ui("Top")
        case .bottom: ui("From Below")
        }
    }

    var right: SIMD3<Double> {
        switch self {
        case .front, .top, .bottom: SIMD3(1, 0, 0)
        case .back: SIMD3(-1, 0, 0)
        case .right: SIMD3(0, 1, 0)
        case .left: SIMD3(0, -1, 0)
        }
    }

    var up: SIMD3<Double> {
        switch self {
        case .front, .back, .right, .left: SIMD3(0, 0, 1)
        case .top: SIMD3(0, 1, 0)
        case .bottom: SIMD3(0, -1, 0)
        }
    }

    var normal: SIMD3<Double> { simd_cross(right, up) }

    func project(_ world: SIMD3<Double>) -> SIMD2<Double> {
        SIMD2(simd_dot(world, right), simd_dot(world, up))
    }

    var index: Int {
        switch self {
        case .front: 0
        case .back: 1
        case .right: 2
        case .left: 3
        case .top: 4
        case .bottom: 5
        }
    }
}

struct DraftingFraming: Codable, Equatable {
    var center: SIMD2<Double>
    var height: Double

    var isValid: Bool { center.x.isFinite && center.y.isFinite && height.isFinite && height > 0 }

    func pixelsPerMM(viewSize: SIMD2<Double>) -> Double { max(viewSize.y, 1) / height }

    func sheetPoint(at pixel: SIMD2<Double>, viewSize: SIMD2<Double>) -> SIMD2<Double> {
        center + (pixel - viewSize / 2) / pixelsPerMM(viewSize: viewSize)
    }

    func pixel(for point: SIMD2<Double>, viewSize: SIMD2<Double>) -> SIMD2<Double> {
        (point - center) * pixelsPerMM(viewSize: viewSize) + viewSize / 2
    }

    func zooming(by factor: Double, around cursor: SIMD2<Double>, viewSize: SIMD2<Double>,
                 baseline: Double) -> Self {
        let before = sheetPoint(at: cursor, viewSize: viewSize)
        var updated = self
        updated.height = min(baseline * 32, max(baseline / 64, height * factor))
        updated.center += before - updated.sheetPoint(at: cursor, viewSize: viewSize)
        return updated
    }
}

struct DraftingDocument: Codable, Equatable {
    var side: DraftingSide = .front
    var sheets: [DraftingSide: [DraftingAnnotation]] = [:]
    var framings: [DraftingSide: DraftingFraming] = [:]

    var isEmpty: Bool { sheets.values.allSatisfy(\.isEmpty) && framings.isEmpty }
}

enum DraftingAnchor: String, CaseIterable, Identifiable {
    case model, grid, free
    var id: Self { self }

    var title: String {
        switch self {
        case .model: ui("On Model")
        case .grid: ui("1 mm Grid")
        case .free: ui("Free Placement")
        }
    }

    func snap(_ point: SIMD2<Double>) -> SIMD2<Double> {
        self == .grid ? SIMD2(point.x.rounded(), point.y.rounded()) : point
    }
}

enum DraftingTool: String, CaseIterable, Codable, Identifiable {
    case aligned, horizontal, vertical, angle, radius, diameter, leader, centerline
    case line, rectangle, circle, pencil, note

    var id: Self { self }

    var title: String {
        switch self {
        case .aligned: ui("Aligned Dimension")
        case .horizontal: ui("Horizontal Dimension")
        case .vertical: ui("Vertical Dimension")
        case .angle: ui("Angular Dimension")
        case .radius: ui("Radius")
        case .diameter: ui("Diameter")
        case .leader: ui("Leader Note")
        case .note: ui("Free Note")
        case .centerline: ui("Centerline")
        case .line: ui("Line")
        case .rectangle: ui("Rectangle")
        case .circle: ui("Circle")
        case .pencil: ui("Pencil")
        }
    }

    var icon: String {
        switch self {
        case .aligned: "ruler"
        case .horizontal: "arrow.left.and.right"
        case .vertical: "arrow.up.and.down"
        case .angle: "angle"
        case .radius, .diameter: "circle"
        case .leader: "text.bubble"
        case .note: "textformat"
        case .centerline: "line.diagonal"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .circle: "circle"
        case .pencil: "pencil.tip"
        }
    }

    var pointCount: Int {
        switch self {
        case .leader: 1
        case .note: 0
        case .angle, .radius, .diameter: 3
        case .aligned, .horizontal, .vertical, .centerline, .line, .rectangle, .circle, .pencil: 2
        }
    }

    var isSketch: Bool { self == .line || self == .rectangle || self == .circle || self == .pencil }
    var hasPlacement: Bool { self != .centerline && !isSketch }
    var isText: Bool { self == .leader || self == .note }
}

struct DraftingLine {
    let from: SIMD2<Double>
    let to: SIMD2<Double>
}

struct DraftingLayout {
    var lines: [DraftingLine] = []
    var guides: [DraftingLine] = []
    var arrows: [DraftingLine] = []
    var arc: [SIMD2<Double>] = []
    var cross: SIMD2<Double>?
    var label: SIMD2<Double>?
}

struct DraftingAnnotation: Codable, Equatable, Identifiable {
    var id = UUID()
    let tool: DraftingTool
    let points: [SIMD2<Double>]
    var placement: SIMD2<Double>
    var note: String = ""
    var pencilColor: BodyColor? = nil
    var pencilWidth: Double? = nil

    var inkWidth: Double {
        guard let pencilWidth, pencilWidth.isFinite else { return 1.6 }
        return min(12, max(0.5, pencilWidth))
    }

    private var linearDirection: SIMD2<Double>? {
        guard validPoints, points.count == 2 else { return nil }
        let vector = points[1] - points[0]
        switch tool {
        case .aligned, .centerline, .line: return direction(vector)
        case .horizontal: return vector.x == 0 ? nil : SIMD2(vector.x.sign == .minus ? -1 : 1, 0)
        case .vertical: return vector.y == 0 ? nil : SIMD2(0, vector.y.sign == .minus ? -1 : 1)
        default: return nil
        }
    }

    private var validPoints: Bool {
        let correctCount = tool == .pencil ? points.count >= 2 : points.count == tool.pointCount
        return correctCount && points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
    }

    private var polar: (first: SIMD2<Double>, last: SIMD2<Double>, radians: Double)? {
        guard validPoints, let a = direction(points[0] - points[1]), let b = direction(points[2] - points[1]) else { return nil }
        return (a, b, atan2(cross(a, b), simd_dot(a, b)))
    }

    private var circle: (center: SIMD2<Double>, radius: Double)? {
        guard validPoints else { return nil }
        let a = points[1] - points[0], b = points[2] - points[0]
        let twiceArea = 2 * cross(a, b)
        let scale = max(simd_length_squared(a), simd_length_squared(b))
        guard abs(twiceArea) > max(scale * 1e-8, 1e-12) else { return nil }
        let offset = (perpendicular(a) * simd_length_squared(b) - perpendicular(b) * simd_length_squared(a)) / twiceArea
        let radius = simd_length(offset)
        return radius.isFinite ? (points[0] + offset, radius) : nil
    }

    var value: Double? {
        guard validPoints else { return nil }
        switch tool {
        case .aligned, .horizontal, .vertical:
            return linearDirection.map { simd_dot(points[1] - points[0], $0) }
        case .angle: return polar.map { abs($0.radians) * 180 / .pi }
        case .radius, .diameter: return circle.map { $0.radius * (tool == .diameter ? 2 : 1) }
        case .leader, .note, .centerline, .line, .rectangle, .circle, .pencil: return nil
        }
    }

    var canPlace: Bool {
        guard validPoints, placement.x.isFinite, placement.y.isFinite else { return false }
        switch tool {
        case .leader, .note: return true
        case .centerline, .line: return linearDirection != nil
        case .rectangle: return points[0].x != points[1].x && points[0].y != points[1].y
        case .circle: return direction(points[1] - points[0]) != nil
        case .pencil: return points.dropFirst().contains { $0 != points[0] }
        default: return value != nil
        }
    }

    var displayedValue: String {
        if tool.isText { return note }
        guard let value else { return tool.title }
        let number = value.formatted(.number.precision(.fractionLength(0...2)).locale(InterfaceLanguage.current.locale))
        switch tool {
        case .angle: return number + "°"
        case .radius: return "R " + ui("%@ mm", number)
        case .diameter: return "Ø " + ui("%@ mm", number)
        default: return ui("%@ mm", number)
        }
    }

    func layout(clearance: Double) -> DraftingLayout? {
        guard canPlace else { return nil }
        let a = points.first ?? placement
        switch tool {
        case .aligned, .horizontal, .vertical:
            guard let axis = linearDirection else { return nil }
            let b = points[1], normal = perpendicular(axis)
            let first = a + normal * simd_dot(placement - a, normal)
            let last = b + normal * simd_dot(placement - b, normal)
            func guide(_ point: SIMD2<Double>, end: SIMD2<Double>) -> DraftingLine? {
                guard let normal = direction(end - point) else { return nil }
                return DraftingLine(from: point + normal * min(clearance * 0.25, simd_distance(point, end) / 2),
                                    to: end + normal * clearance * 0.5)
            }
            return DraftingLayout(lines: [DraftingLine(from: first, to: last)],
                guides: [guide(a, end: first), guide(b, end: last)].compactMap { $0 },
                arrows: [DraftingLine(from: first, to: first + axis), DraftingLine(from: last, to: last - axis)],
                label: (first + last) / 2)
        case .angle:
            guard let polar else { return nil }
            let vertex = points[1]
            let radius = max(simd_distance(placement, vertex), clearance * 3)
            let turn = polar.radians.sign == .minus ? -1.0 : 1.0
            func at(_ fraction: Double) -> SIMD2<Double> {
                let t = polar.radians * fraction
                return vertex + radius * (polar.first * cos(t) + perpendicular(polar.first) * sin(t))
            }
            let first = at(0), last = at(1)
            let guides = [DraftingLine(from: vertex, to: vertex + polar.first * (radius + clearance)),
                          DraftingLine(from: vertex, to: vertex + polar.last * (radius + clearance))]
            return DraftingLayout(guides: guides,
                arrows: [DraftingLine(from: first, to: first + perpendicular(polar.first) * turn),
                         DraftingLine(from: last, to: last - perpendicular(polar.last) * turn)],
                arc: (0...40).map { at(Double($0) / 40) }, label: at(0.5))
        case .radius, .diameter:
            guard let circle else { return nil }
            let axis = direction(placement - circle.center) ?? SIMD2<Double>(1, 0)
            let near = circle.center + axis * circle.radius
            let far = tool == .diameter ? circle.center - axis * circle.radius : circle.center
            var arrows = [DraftingLine(from: near, to: near - axis)]
            if tool == .diameter { arrows.append(DraftingLine(from: far, to: far + axis)) }
            return DraftingLayout(lines: [DraftingLine(from: far, to: near), DraftingLine(from: near, to: placement)],
                                  arrows: arrows, cross: circle.center, label: placement)
        case .leader:
            let elbow = placement + SIMD2(placement.x > a.x ? -clearance * 2 : clearance * 2, 0)
            return DraftingLayout(lines: [DraftingLine(from: a, to: elbow), DraftingLine(from: elbow, to: placement)],
                                  arrows: [DraftingLine(from: a, to: elbow)], label: placement)
        case .note:
            return DraftingLayout(label: placement)
        case .line:
            return DraftingLayout(lines: [DraftingLine(from: a, to: points[1])])
        case .rectangle:
            let b = points[1]
            return DraftingLayout(arc: [a, SIMD2(b.x, a.y), b, SIMD2(a.x, b.y), a])
        case .circle:
            let radius = simd_distance(a, points[1])
            return DraftingLayout(arc: (0...96).map {
                let angle = Double($0) * .pi / 48
                return a + radius * SIMD2(cos(angle), sin(angle))
            })
        case .pencil:
            return DraftingLayout(arc: points)
        case .centerline:
            guard let axis = linearDirection else { return nil }
            return DraftingLayout(lines: [DraftingLine(from: a - axis * clearance,
                                                        to: points[1] + axis * clearance)])
        }
    }
}

private func direction(_ vector: SIMD2<Double>) -> SIMD2<Double>? {
    let length = simd_length(vector)
    return length.isFinite && length > 1e-9 ? vector / length : nil
}

private func perpendicular(_ vector: SIMD2<Double>) -> SIMD2<Double> {
    SIMD2(-vector.y, vector.x)
}

private func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    a.x * b.y - a.y * b.x
}
