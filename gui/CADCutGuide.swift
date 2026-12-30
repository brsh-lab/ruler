import Foundation
import simd

struct CADCutPlane: Codable, Equatable {
    let origin: SIMD3<Double>
    let normal: SIMD3<Double>

    init?(origin: SIMD3<Double>, normal: SIMD3<Double>) {
        let length = simd_length(normal)
        guard simd_length_squared(origin).isFinite, length.isFinite, length > 1e-8 else { return nil }
        self.origin = origin
        self.normal = normal / length
    }

    var isValid: Bool {
        simd_length_squared(origin).isFinite && abs(simd_length_squared(normal) - 1) < 1e-6
    }

    init?(request: CADRequest) {
        func vector(_ coordinates: ArraySlice<Double>) -> SIMD3<Double> {
            let v = Array(coordinates)
            return SIMD3(v[0], v[1], v[2])
        }
        if request.action == .split, request.values.count == 6 {
            self.init(origin: vector(request.values[0..<3]), normal: vector(request.values[3..<6]))
        } else if request.action == .knife, request.values.count == 4, request.values[3] == 1,
                  let line = request.segments?.first, line.count == 2, line.allSatisfy({ $0.count == 3 }) {
            let a = vector(line[0][0..<3]), b = vector(line[1][0..<3])
            self.init(origin: a, normal: simd_cross(vector(request.values[0..<3]), b - a))
        } else {
            return nil
        }
    }
}

struct CADRecordedCut: Equatable, Identifiable {
    struct Record: Codable, Equatable, Identifiable {
        let id: UUID
        let plane: CADCutPlane
        let source: CADBody.Record
    }

    let id: UUID
    let plane: CADCutPlane
    let source: CADBody
    var record: Record { .init(id: id, plane: plane, source: source.record) }
}

struct CADCutGuideDraft {
    var front: CADSketch
    var side: CADSketch
    let plane: CADCutPlane

    init?(stroke: [CADSurfacePoint], facing: SIMD3<Double>, plane: CADCutPlane, thickness: Double) {
        guard stroke.count >= 3, stroke.first?.snapped == true, stroke.last?.snapped == true,
              thickness.isFinite, thickness > 1e-6,
              let raised = stroke.map({ simd_dot($0.position - plane.origin, plane.normal) })
                  .max(by: { abs($0) < abs($1) }), abs(raised) > 1e-5 else { return nil }
        let up = raised >= 0 ? plane.normal : -plane.normal
        let view = facing - up * simd_dot(facing, up)
        guard simd_length_squared(view) > 1e-6 else { return nil }
        let outward = simd_normalize(view)
        let right = simd_normalize(simd_cross(up, outward))
        let first = stroke[0].position
        let origin = first - up * simd_dot(first - plane.origin, up)

        var points: [SIMD2<Double>] = []
        let step = max(1, (stroke.count - 2 + 117) / 118)
        for (i, point) in stroke.enumerated() {
            guard i == 0 || i == stroke.count - 1 || i.isMultiple(of: step) else { continue }
            let v = point.position - origin
            let p = SIMD2(simd_dot(v, right), point.snapped ? 0 : simd_dot(v, up))
            guard p.y >= -1e-5 else { return nil }
            if let last = points.last, simd_distance_squared(last, p) < 1e-12 { continue }
            points.append(p)
        }
        // Collapse runs on the cut plane. Their exact edge is recovered by the B-Rep cut.
        while points.count > 2, points[1].y == 0 { points.remove(at: 1) }
        while points.count > 2, points[points.count - 2].y == 0 { points.remove(at: points.count - 2) }
        guard points.count >= 3, let top = points.map(\.y).max(), top > 1e-5,
              abs(points[0].x - points[points.count - 1].x) > 1e-5,
              let retained = CADCutPlane(origin: plane.origin, normal: up) else { return nil }
        let depths = stroke.map { simd_dot($0.position - origin, outward) }
        guard let near = depths.min(), let far = depths.max() else { return nil }
        self.plane = retained
        front = CADSketch(origin: origin, right: right, up: up, points: points, smooth: false)
        guard front.isSimple() else { return nil }
        side = CADSketch(origin: origin, right: outward, up: up,
                         points: [SIMD2(near - thickness, 0), SIMD2(far + thickness, 0),
                                  SIMD2(far + thickness, top), SIMD2(near - thickness, top)], smooth: false)
    }

    static func snapped(_ point: SIMD3<Double>, on paths: [[SIMD3<Double>]], within tolerance: Double) -> SIMD3<Double>? {
        var best = tolerance * tolerance
        var result: SIMD3<Double>?
        for path in paths {
            for (a, b) in zip(path, path.dropFirst()) {
                let d = b - a
                let span = simd_length_squared(d)
                guard span > 1e-18 else { continue }
                let p = a + d * simd_clamp(simd_dot(d, point - a) / span, 0, 1)
                let distance = simd_distance_squared(p, point)
                if distance < best { best = distance; result = p }
            }
        }
        return result
    }

    func request(source: CADBody, name: String) -> CADRequest? {
        guard front.isSimple(), side.isSimple() else { return nil }
        let xs = front.samples(closed: true).map(\.x)
        let zs = side.samples(closed: true).map(\.x)
        guard let lo = xs.min(), let hi = xs.max(), let near = zs.min(), let far = zs.max() else { return nil }
        let margin = max(0.01, max(hi - lo, far - near) * 0.01)
        var frontWall = front, sideWall = side
        frontWall.offset = near - margin
        // side.normal points opposite to front.right.
        sideWall.offset = -hi - margin
        func xyz(_ point: SIMD3<Double>) -> [Double] { [point.x, point.y, point.z] }
        let depth = xyz(front.normal) + [far - near + 2 * margin]
        let across = xyz(side.normal) + [hi - lo + 2 * margin]
        let cut = xyz(plane.origin) + xyz(plane.normal)
        let outlines = [frontWall, sideWall].map { profile in
            profile.segments(closed: true).map { $0.map { xyz(profile.world($0)) } }
        }
        return CADRequest(action: .cutGuide, inputs: [.init(source.name, source.files.step)],
                          values: depth + across + cut, name: name, outlines: outlines)
    }
}

struct CADSurfaceDraft {
    let source: CADBody
    let basis: CADWorkPlane
    var points: [CADSurfacePoint] = []

    var center: SIMD3<Double> {
        guard !points.isEmpty else { return basis.origin }
        return points.reduce(.zero) { $0 + ($1.position - basis.origin) } / Double(points.count) + basis.origin
    }

    func patchOutline(smooth: Bool, spacing: Double) -> CADSketch {
        var outline = basis.sketch()
        outline.smooth = false
        let sourcePoints = smooth ? points : reduced(to: 96)
        for sample in sourcePoints {
            let p = basis.coordinates(sample.position)
            if let last = outline.points.last, simd_distance(last, p) < 1e-5 { continue }
            outline.points.append(p)
        }
        if outline.points.count > 3, let first = outline.points.first, let last = outline.points.last,
           simd_distance(first, last) <= 1e-4 { outline.points.removeLast() }
        guard smooth, outline.points.count >= 3, spacing.isFinite, spacing > 0 else { return outline }
        // Sample by arc length so a slow drag has no more weight than a fast one.
        let ring = outline.points + [outline.points[0]]
        var distances = [0.0]
        for i in 1..<ring.count {
            distances.append(distances[i-1] + simd_distance(ring[i-1], ring[i]))
        }
        let length = distances[ring.count-1]
        guard length.isFinite, length > 1e-5 else { return outline }
        let count = Int(min(96, max(8, (length / spacing).rounded())))
        let step = length / Double(count)
        var index = 0
        func sample(_ position: Double) -> SIMD2<Double> {
            while index + 2 < ring.count && distances[index+1] < position { index += 1 }
            let t = (position - distances[index]) / (distances[index+1] - distances[index])
            return ring[index] + (ring[index+1] - ring[index]) * t
        }
        var controls: [SIMD2<Double>] = []
        for i in 0..<count {
            let at = Double(i) * step
            let a = sample(at)
            let b = sample(at + step * 0.25)
            let c = sample(at + step * 0.5)
            let d = sample(at + step * 0.75)
            controls.append((a + b + c + d) / 4)
        }
        outline.points = controls
        outline.smooth = true
        outline.periodicSpline = true
        return outline
    }

    func patchRequest(thickness: Double, smooth: Bool, spacing: Double = 2, trim: CADCutPlane?) -> CADRequest? {
        guard thickness.isFinite, thickness > 1e-6 else { return nil }
        let outline = patchOutline(smooth: smooth, spacing: spacing)
        let raw = patchOutline(smooth: false, spacing: spacing)
        let chosen = outline.isSimple() ? outline : raw
        guard chosen.isSimple() else { return nil }
        let direction = basis.normal
        let depth = simd_dot(basis.origin, direction)
        guard let low = points.map({ simd_dot($0.position, direction) }).min() else { return nil }
        let segments = chosen.segments(closed: true).map { $0.map { cadXYZ(chosen.world($0)) } }
        let fallback = smooth && chosen != raw && raw.isSimple()
            ? raw.segments(closed: true).map { $0.map { cadXYZ(raw.world($0)) } } : nil
        return CADRequest(action: .surfacePatch, inputs: [.init(source.name, source.files.step)],
                          values: cadXYZ(direction) + [thickness, depth, low],
                          name: ui("Surface Patch"), segments: segments,
                          surfacePoints: reduced(to: 96).map { [cadXYZ($0.position), cadXYZ($0.normal)] },
                          modelTrim: trim?.modelValues, rawSegments: fallback)
    }

    func archRequest(width: Double, thickness: Double, trim: CADCutPlane?) -> CADRequest? {
        guard width.isFinite, thickness.isFinite, width > 1e-6, thickness > 1e-6, points.count >= 3 else { return nil }
        let samples = reduced(to: 24).map { [cadXYZ($0.position), cadXYZ($0.normal)] }
        return CADRequest(action: .surfaceArch, inputs: [.init(source.name, source.files.step)],
                          values: [width, thickness], name: ui("Surface Arch"), surfacePoints: samples,
                          modelTrim: trim?.modelValues)
    }

    func paintRequest(strokes: [CADPaintStroke], thickness: Double, trim: CADCutPlane?, conform: Bool = true) -> CADRequest? {
        guard thickness.isFinite, thickness > 1e-6, strokes.contains(where: { !$0.erase }) else { return nil }
        let direction = basis.normal
        let depth = simd_dot(basis.origin, direction)
        let samples = strokes.filter { !$0.erase }.flatMap(\.points)
        guard let low = samples.map({ simd_dot($0.position, direction) }).min() else { return nil }
        let brush = strokes.map { stroke in
            CADRequest.BrushStroke(radius: stroke.radius, erase: stroke.erase, points: stroke.points.map {
                let p = $0.position
                return cadXYZ(conform ? p : p - direction * (simd_dot(p, direction) - depth))
            }, normals: conform ? stroke.points.map { cadXYZ($0.normal) } : nil)
        }
        return CADRequest(action: .paintSolid, inputs: [.init(source.name, source.files.step)],
                          values: cadXYZ(direction) + [thickness, depth, low],
                          name: ui("Painted Solid"), modelTrim: trim?.modelValues, brush: brush)
    }

    private func reduced(to limit: Int) -> [CADSurfacePoint] {
        guard points.count > limit else { return points }
        var distances = [0.0]
        for (first, second) in zip(points, points.dropFirst()) {
            distances.append(distances[distances.count - 1] + simd_distance(first.position, second.position))
        }
        let length = distances[distances.count - 1]
        var index = 0
        return (0..<limit).map { step in
            let target = length * Double(step) / Double(limit - 1)
            while index + 1 < distances.count,
                  abs(distances[index + 1] - target) < abs(distances[index] - target) { index += 1 }
            return points[index]
        }.reduce(into: []) { result, point in
            if result.last?.position != point.position { result.append(point) }
        }
    }
}

struct CADPaintStroke: Equatable {
    let radius: Double
    let erase: Bool
    var points: [CADSurfacePoint]
}

extension CADCutPlane {
    var modelValues: [Double] { cadXYZ(origin) + cadXYZ(normal) }
}

private func cadXYZ(_ point: SIMD3<Double>) -> [Double] { [point.x, point.y, point.z] }
