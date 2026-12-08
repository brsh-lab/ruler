import Foundation
import simd

struct SphereGeometry: Codable, Equatable {
    let center: SIMD3<Double>
    let radius: Double
    var rms: Double?

    static func fit(_ points: [SIMD3<Double>]) -> Self? {
        guard points.count >= 4 else { return nil }
        let mean = points.reduce(.zero, +) / Double(points.count)
        let scale = points.reduce(0.0) { max($0, simd_distance($1, mean)) }
        guard scale.isFinite, scale > 1e-6 else { return nil }
        let samples = points.map { ($0 - mean) / scale }

        // Centering removes the constant term in the linearized sphere equation.
        var matrix = simd_double3x3()
        var rhs = SIMD3<Double>.zero
        for point in samples {
            matrix += simd_double3x3(columns: (point * point.x, point * point.y, point * point.z))
            rhs += point * (0.5 * simd_length_squared(point))
        }
        let conditioning = matrix[0, 0] + matrix[1, 1] + matrix[2, 2]
        guard abs(simd_determinant(matrix)) > 1e-10 * pow(conditioning, 3) else { return nil }
        var center = matrix.inverse * rhs

        // Refine the least-squares fit in actual radial distance.
        func residual(_ center: SIMD3<Double>) -> (radius: Double, error: Double) {
            let distances = samples.map { simd_distance($0, center) }
            let radius = distances.reduce(0, +) / Double(distances.count)
            let error = distances.reduce(0.0) { $0 + pow($1 - radius, 2) }
            return (radius, error)
        }

        var result = residual(center)
        for _ in 0..<10 where result.error > 1e-24 {
            let gradients = samples.map { point -> SIMD3<Double> in
                let offset = center - point
                return offset / max(simd_length(offset), 1e-12)
            }
            let average = gradients.reduce(.zero, +) / Double(gradients.count)
            var hessian = simd_double3x3()
            var gradient = SIMD3<Double>.zero
            for (point, derivative) in zip(samples, gradients) {
                let g = derivative - average
                hessian += simd_double3x3(columns: (g * g.x, g * g.y, g * g.z))
                gradient += g * (simd_distance(center, point) - result.radius)
            }
            guard abs(simd_determinant(hessian)) > 1e-12 else { break }
            let candidate = center - hessian.inverse * gradient
            let next = residual(candidate)
            guard next.error.isFinite, next.error < result.error else { break }
            center = candidate
            result = next
        }

        let radius = result.radius * scale
        guard radius.isFinite, radius > 1e-6, result.error.isFinite else { return nil }
        return Self(center: mean + center * scale, radius: radius,
                    rms: sqrt(result.error / Double(points.count)) * scale)
    }
}

struct SectionCircle: Codable, Equatable {
    let center: SIMD3<Double>
    let normal: SIMD3<Double>
    let tangent: SIMD3<Double>
    let radius: Double

    static func through(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>)
        -> (center: SIMD2<Double>, radius: Double)? {
        let u = b - a, v = c - a
        let area = 2 * (u.x * v.y - u.y * v.x)
        let scale = max(simd_length_squared(u), simd_length_squared(v))
        guard scale.isFinite, scale > 1e-12, abs(area) > scale * 1e-5 else { return nil }
        let offset = (SIMD2(v.y, -v.x) * simd_length_squared(u) + SIMD2(-u.y, u.x) * simd_length_squared(v)) / area
        return (a + offset, simd_length(offset))
    }
}

struct ProfileOffset: Codable, Equatable {
    let point: SIMD3<Double>
    let foot: SIMD3<Double>
    let signedMM: Double
}

struct SectionDeviation: Codable, Equatable {
    let top: SIMD3<Double>
    let bottom: SIMD3<Double>
    let offsets: [ProfileOffset]
}

enum SectionProfileMeasurements {
    struct Location {
        let point: SIMD2<Double>
        let path: Int
        let segment: Int
        let fraction: Double
    }

    static func location(near point: SIMD2<Double>, in paths: [[SIMD2<Float>]]) -> Location? {
        var best = Double.infinity
        var result: Location?
        for (pathIndex, path) in paths.enumerated() {
            for (segment, pair) in zip(path, path.dropFirst()).enumerated() {
                let a = SIMD2<Double>(pair.0), delta = SIMD2<Double>(pair.1) - a
                let length = simd_length_squared(delta)
                guard length > 1e-18 else { continue }
                let fraction = min(1, max(0, simd_dot(point - a, delta) / length))
                let nearest = a + fraction * delta
                let distance = simd_distance_squared(point, nearest)
                if distance < best {
                    best = distance
                    result = Location(point: nearest, path: pathIndex, segment: segment, fraction: fraction)
                }
            }
        }
        return result
    }

    static func nearest(to point: SIMD2<Double>, in paths: [[SIMD2<Float>]]) -> SIMD2<Double>? {
        location(near: point, in: paths)?.point
    }

    static func fitLine(from a: Location, to b: Location, in paths: [[SIMD2<Float>]])
        -> (SIMD2<Double>, SIMD2<Double>)? {
        guard a.path == b.path, paths.indices.contains(a.path),
              simd_distance(a.point, b.point) > 1e-6 else { return nil }
        let path = paths[a.path].map { SIMD2<Double>($0) }
        let forward = a.segment < b.segment || a.segment == b.segment && a.fraction < b.fraction
        let start = forward ? a : b, end = forward ? b : a
        let cut = (start.segment + 1)..<(end.segment + 1)
        var span = [start.point] + path[cut] + [end.point]
        func length(_ points: [SIMD2<Double>]) -> Double {
            zip(points, points.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        }
        if path.first == path.last {
            let wrapped = [end.point] + path[(end.segment + 1)..<(path.count - 1)]
                + path[0...start.segment] + [start.point]
            if length(wrapped) < length(span) { span = wrapped }
        }
        let edges = zip(span, span.dropFirst()).map { ($0, $1, simd_distance($0, $1)) }
        let total = edges.reduce(0) { $0 + $1.2 }
        guard total > 1e-6 else { return nil }
        let center = edges.reduce(SIMD2<Double>.zero) { $0 + ($1.0 + $1.1) * ($1.2 / (2 * total)) }
        var xx = 0.0, xy = 0.0, yy = 0.0
        for (first, second, length) in edges {
            let mid = (first + second) / 2 - center, delta = second - first
            xx += length * (mid.x * mid.x + delta.x * delta.x / 12)
            xy += length * (mid.x * mid.y + delta.x * delta.y / 12)
            yy += length * (mid.y * mid.y + delta.y * delta.y / 12)
        }
        guard hypot(xx - yy, 2 * xy) > 1e-6 * (xx + yy) else { return nil }
        let angle = atan2(2 * xy, xx - yy) / 2
        let direction = SIMD2(cos(angle), sin(angle))
        func project(_ p: SIMD2<Double>) -> SIMD2<Double> {
            center + direction * simd_dot(p - center, direction)
        }
        let first = project(a.point), second = project(b.point)
        return simd_distance(first, second) > 1e-6 ? (first, second) : nil
    }

    struct Offset {
        let point: SIMD2<Double>
        let foot: SIMD2<Double>
        let signedDistance: Double
    }

    static func extremes(from a: SIMD2<Double>, to b: SIMD2<Double>, in paths: [[SIMD2<Float>]]) -> [Offset] {
        let length = simd_distance(a, b)
        guard length.isFinite, length > 1e-6 else { return [] }
        let axis = (b - a) / length
        let side = SIMD2(-axis.y, axis.x)
        var left: Offset?, right: Offset?
        for path in paths {
            for (first, second) in zip(path, path.dropFirst()) {
                let p = SIMD2<Double>(first), q = SIMD2<Double>(second)
                let start = simd_dot(p - a, axis), end = simd_dot(q - a, axis)
                if max(start, end) < 0 || min(start, end) > length { continue }
                let slope = end - start
                let t0 = abs(slope) < 1e-12 ? 0 : max(0, min(-start / slope, (length - start) / slope))
                let t1 = abs(slope) < 1e-12 ? 1 : min(1, max(-start / slope, (length - start) / slope))
                for t in [t0, t1] {
                    let point = p + (q - p) * t
                    let distance = simd_dot(point - a, side)
                    let offset = Offset(point: point, foot: point - side * distance, signedDistance: distance)
                    if distance < (left?.signedDistance ?? -1e-9) { left = offset }
                    if distance > (right?.signedDistance ?? 1e-9) { right = offset }
                }
            }
        }
        return [left, right].compactMap { $0 }
    }
}

struct ScrewTrajectory: Codable, Equatable {
    var name: String
    var entry: MeasurePoint
    var tip: MeasurePoint
    var diameter: Double

    var length: Double { simd_distance(entry.position, tip.position) }
    var direction: SIMD3<Double> { (tip.position - entry.position) / length }
    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && length.isFinite && length > 1e-5 && diameter.isFinite && diameter > 1e-5
    }
}

struct MeasureConstruction: Codable, Equatable, Identifiable {
    enum Geometry: Codable, Equatable {
        case axis(MeasurePoint, MeasurePoint)
        case screw(ScrewTrajectory)
        case pointToPlane(MeasurePoint, UUID)
        case circle(SectionCircle)
        case sphere(SphereGeometry)
        case sphereCenters(UUID, UUID)
        case profile(SectionDeviation)
    }

    var id = UUID()
    var geometry: Geometry
    var hidden = false

    var titleKey: String {
        switch geometry {
        case .axis: "Axis by Two Points"
        case .screw: "Screw Trajectory"
        case .pointToPlane: "Point to Plane"
        case .circle: "Section Circle"
        case .sphere: "Sphere"
        case .sphereCenters: "Sphere Center Distance"
        case .profile: "Peak Section Offset"
        }
    }

    var icon: String {
        switch geometry {
        case .axis: "line.diagonal"
        case .screw: "arrow.up.right.circle"
        case .pointToPlane: "arrow.up.and.down"
        case .circle: "circle"
        case .sphere: "globe"
        case .sphereCenters: "ruler"
        case .profile: "chart.xyaxis.line"
        }
    }

    var screw: ScrewTrajectory? {
        if case .screw(let value) = geometry, value.isValid { return value }
        return nil
    }

    var isSphere: Bool { if case .sphere = geometry { true } else { false } }

    func referencesPlane(_ id: UUID) -> Bool {
        if case .pointToPlane(_, let plane) = geometry { return plane == id }
        return false
    }
}

extension Measurements {
    func center(of id: UUID) -> SIMD3<Double>? {
        guard let item = constructions.first(where: { $0.id == id }),
              case .sphere(let sphere) = item.geometry else { return nil }
        return sphere.center
    }

    func perpendicular(from point: SIMD3<Double>, to id: UUID)
        -> (foot: SIMD3<Double>, signedMM: Double)? {
        guard let plane = planes.first(where: { $0.id == id })?.geometry else { return nil }
        let distance = simd_dot(point - plane.center, plane.normal)
        return (point - plane.normal * distance, distance)
    }

    func displayValues(for item: MeasureConstruction) -> [Double] {
        switch item.geometry {
        case .axis(let a, let b): return [simd_distance(a.position, b.position)]
        case .screw(let trajectory): return [trajectory.diameter, trajectory.length]
        case .pointToPlane(let point, let id):
            return perpendicular(from: point.position, to: id).map { [$0.signedMM] } ?? []
        case .circle(let circle): return [circle.radius]
        case .sphere(let sphere): return [sphere.radius] + (sphere.rms.map { [$0] } ?? [])
        case .sphereCenters(let a, let b):
            guard let a = center(of: a), let b = center(of: b) else { return [] }
            return [simd_distance(a, b)]
        case .profile(let profile): return profile.offsets.map(\.signedMM)
        }
    }
}
