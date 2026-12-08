import Foundation
import simd

struct CADWorkPlane: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var origin: SIMD3<Double>
    var right: SIMD3<Double>
    var up: SIMD3<Double>

    var normal: SIMD3<Double> { simd_normalize(simd_cross(right, up)) }

    var isValid: Bool {
        simd_length_squared(origin).isFinite && abs(simd_length_squared(right) - 1) < 1e-5
            && abs(simd_length_squared(up) - 1) < 1e-5 && abs(simd_dot(right, up)) < 1e-5
    }

    static func surface(at point: SIMD3<Double>, normal: SIMD3<Double>, horizontal: SIMD3<Double>) -> Self? {
        let size = simd_length(normal)
        guard size.isFinite, size > 1e-12 else { return nil }
        let n = normal / size
        var u = horizontal - n * simd_dot(horizontal, n)
        if simd_length_squared(u) < 1e-10 {
            let axis: SIMD3<Double> = abs(n.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
            u = axis - n * simd_dot(axis, n)
        }
        u = simd_normalize(u)
        return .init(name: "", origin: point, right: u, up: simd_cross(n, u))
    }

    func world(_ point: SIMD2<Double>) -> SIMD3<Double> {
        origin + point.x * right + point.y * up
    }

    func coordinates(_ point: SIMD3<Double>) -> SIMD2<Double> {
        let delta = point - origin
        return SIMD2(simd_dot(delta, right), simd_dot(delta, up))
    }

    func sketch() -> CADSketch { .init(origin: origin, right: right, up: up, planeID: id) }

    func intersection(with other: CADWorkPlane) -> (origin: SIMD3<Double>, direction: SIMD3<Double>)? {
        let line = simd_cross(normal, other.normal)
        let square = simd_length_squared(line)
        guard square > 1e-10, square.isFinite else { return nil }
        let height = simd_dot(other.normal, other.origin - origin)
        return (origin + simd_cross(line, normal) * (height / square), line / sqrt(square))
    }

    func transformed(rotation: simd_quatd, pivot: SIMD3<Double>, offset: Double) -> Self {
        var result = self
        result.right = rotation.act(right)
        result.up = rotation.act(up)
        result.origin = pivot + rotation.act(origin - pivot) + result.normal * offset
        return result
    }
}

struct CADGrid: Equatable {
    let id: UUID
    let name: String
    let origin: SIMD3<Float>
    let right: SIMD3<Float>
    let up: SIMD3<Float>
    let step: Float
    let radius: Float
    var active = false
}

struct CADGuide: Identifiable, Codable, Equatable {
    struct Point: Codable, Equatable {
        let basis: CADWorkPlane
        let coordinates: SIMD2<Double>

        func world(in planes: [CADWorkPlane]) -> SIMD3<Double> {
            (planes.first { $0.id == basis.id } ?? basis).world(coordinates)
        }
    }

    var id = UUID()
    var name: String
    var points: [Point]
    var smooth: Bool

    func samples(in planes: [CADWorkPlane]) -> [SIMD3<Double>] {
        let vertices = points.map { $0.world(in: planes) }
        guard smooth, vertices.count > 2, let last = vertices.last else { return vertices }
        var samples: [SIMD3<Double>] = []
        for index in 0..<(vertices.count - 1) {
            let a = vertices[index], b = vertices[index + 1]
            let before = vertices[max(0, index - 1)]
            let after = vertices[min(index + 2, vertices.count - 1)]
            let u = (b - before) / 6, v = (after - a) / 6
            let p = a + u, q = b - v
            for step in 0..<10 {
                let t = Double(step) / 10, s = 1 - t
                let left = a * (s * s * s) + p * (3 * s * s * t)
                let right = q * (3 * s * t * t) + b * (t * t * t)
                samples.append(left + right)
            }
        }
        return samples + [last]
    }
}

struct CADSurfacePoint: Codable, Equatable {
    let position: SIMD3<Double>
    let normal: SIMD3<Double>
    var snapped = false

    var isValid: Bool {
        simd_length_squared(position).isFinite && abs(simd_length_squared(normal) - 1) < 1e-5
    }
}

struct CADSurfaceCurve: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    let body: Int
    var points: [CADSurfacePoint]
    var closed: Bool

    var isValid: Bool {
        body >= 0 && (2...4096).contains(points.count) && points.allSatisfy(\.isValid)
            && (!closed || points.count >= 3)
    }
}

struct CADConstruction: Codable, Equatable {
    var planes: [CADWorkPlane] = []
    var guides: [CADGuide] = []
    var surfaceCurves: [CADSurfaceCurve]? = nil
    var isEmpty: Bool { planes.isEmpty && guides.isEmpty && surfaceCurves?.isEmpty != false }

    var isValid: Bool {
        Set(planes.map(\.id)).count == planes.count && planes.allSatisfy(\.isValid)
            && Set(guides.map(\.id)).count == guides.count
            && (surfaceCurves.map { curves in
                Set(curves.map(\.id)).count == curves.count && curves.allSatisfy(\.isValid)
            } ?? true)
            && guides.allSatisfy { guide in
                (2...128).contains(guide.points.count) && guide.points.allSatisfy {
                    $0.basis.isValid && simd_length_squared($0.coordinates).isFinite
                }
            }
    }
}

struct CADFeature: Codable, Equatable {
    var profiles: [CADSketch]
    var depth: Double = 0
    var symmetric = false
    var seam = 0

    var isValid: Bool {
        (1...2).contains(profiles.count) && depth.isFinite
            && profiles.allSatisfy { sketch in
                let basis = CADWorkPlane(name: "", origin: sketch.origin, right: sketch.right, up: sketch.up)
                return basis.isValid && sketch.offset.isFinite && (3...128).contains(sketch.points.count)
                    && sketch.points.allSatisfy { simd_length_squared($0).isFinite }
            }
    }

    struct Program: Encodable {
        let name: String
        let sections: [[[[Double]]]]
        let values: [Double]
    }

    func resolving(in construction: CADConstruction) -> Self {
        var result = self
        result.profiles = profiles.map { profile in
            guard let plane = construction.planes.first(where: { $0.id == profile.planeID }) else { return profile }
            var current = profile
            current.origin = plane.origin
            current.right = plane.right
            current.up = plane.up
            return current
        }
        return result
    }

    func moved(rotation: simd_quatd, pivot: SIMD3<Double>, translation: SIMD3<Double>) -> Self {
        var result = self
        result.profiles = profiles.map { profile in
            var moved = profile
            moved.origin = pivot + rotation.act(profile.origin - pivot) + translation
            moved.right = rotation.act(profile.right)
            moved.up = rotation.act(profile.up)
            moved.planeID = nil
            return moved
        }
        return result
    }

    func program(named name: String) -> Program? {
        guard isValid, let first = profiles.first, first.isSimple() else { return nil }
        func coordinates(_ point: SIMD3<Double>) -> [Double] { [point.x, point.y, point.z] }
        if profiles.count == 1 {
            guard depth.isFinite, abs(depth) > 1e-7 else { return nil }
            return Program(name: name, sections: [first.segments(closed: true).map { $0.map { coordinates(first.world($0)) } }],
                           values: coordinates(first.normal) + [depth, symmetric ? 1 : 0])
        }
        guard let pairing = pairedEdges() else { return nil }
        return Program(name: name, sections: [pairing.0, pairing.1].map { $0.map { $0.map(coordinates) } }, values: [])
    }

    func pairedEdges() -> ([[SIMD3<Double>]], [[SIMD3<Double>]])? {
        guard profiles.count == 2, profiles.allSatisfy({ $0.isSimple() }) else { return nil }
        let first = profiles[0]
        var second = profiles[1]
        let firstEdges = first.segments(closed: true).map { $0.map(first.world) }
        let secondCount = second.points.count
        let start = (seam % secondCount + secondCount) % secondCount
        second.points = Array(second.points[start...]) + Array(second.points[..<start])
        let secondEdges = second.segments(closed: true).map { $0.map(second.world) }
        let denominator = firstEdges.count * secondEdges.count
        let breaks = Set((0...firstEdges.count).map { $0 * secondEdges.count }
                         + (0...secondEdges.count).map { $0 * firstEdges.count }).sorted()
        let a = subdivide(firstEdges, at: breaks, denominator: denominator)
        let b = subdivide(secondEdges, at: breaks, denominator: denominator)
        let inverted = secondEdges.reversed().map { Array($0.reversed()) }
        let reverse = subdivide(inverted, at: breaks, denominator: denominator)
        func cost(_ edges: [[SIMD3<Double>]]) -> Double {
            zip(a, edges).reduce(0) { $0 + simd_distance_squared($1.0[0], $1.1[0]) }
        }
        return (a, cost(b) <= cost(reverse) ? b : reverse)
    }

    // Split each original line or Bézier exactly at the fraction required by the other section.
    private func subdivide(_ edges: [[SIMD3<Double>]], at breaks: [Int], denominator: Int) -> [[SIMD3<Double>]] {
        let width = denominator / edges.count
        return zip(breaks, breaks.dropFirst()).map { from, to in
            let index = from / width
            let a = Double(from % width) / Double(width)
            let b = Double(to - index * width) / Double(width)
            let remaining = Self.split(edges[index], at: a).1
            return Self.split(remaining, at: (b - a) / (1 - a)).0
        }
    }

    static func split(_ controls: [SIMD3<Double>], at t: Double)
        -> ([SIMD3<Double>], [SIMD3<Double>]) {
        var level = controls
        var left: [SIMD3<Double>] = [], right: [SIMD3<Double>] = []
        while let first = level.first, let last = level.last {
            left.append(first)
            right.append(last)
            level = zip(level, level.dropFirst()).map { $0 + ($1 - $0) * t }
        }
        return (left, right.reversed())
    }
}

enum CADSnap {
    static func segment(_ point: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
        let v = b - a
        let length = simd_length_squared(v)
        guard length > 1e-16 else { return a }
        return a + v * simd_clamp(simd_dot(point - a, v) / length, 0, 1)
    }

    static func grid(_ point: SIMD2<Double>, step: Double) -> SIMD2<Double> {
        SIMD2((point.x / step).rounded(), (point.y / step).rounded()) * step
    }
}
