import Foundation
import simd

struct MeasurePoint: Codable, Equatable {
    let body: Int
    let position: SIMD3<Double>
}

struct MeasuredSection: Codable, Equatable {
    let center: SIMD3<Double>
    let normal: SIMD3<Double>
    let tangent: SIMD3<Double>
    let cutBody: Int?
    let planeID: UUID?
    let body: Int
    let revision: UUID
}

struct MeasureLength: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case distance, polyline
        var titleKey: String { self == .distance ? "Distance" : "Polyline Length" }
    }

    var id = UUID()
    let kind: Kind
    let points: [MeasurePoint]
    var hidden = false
    var section: MeasuredSection? = nil

    var chord: Double? {
        guard section != nil, let first = points.first, let last = points.last else { return nil }
        let length = simd_distance(first.position, last.position)
        return length.isFinite ? length : nil
    }

    var sagitta: (point: SIMD3<Double>, foot: SIMD3<Double>, signedMM: Double)? {
        guard let section, let chord, chord > 1e-6,
              let first = points.first, let last = points.last,
              let normal = unitVector(section.normal) else { return nil }
        let direction = (last.position - first.position) / chord
        guard let side = unitVector(simd_cross(normal, direction)) else { return nil }
        let offsets = points.map { point in
            let delta = point.position - first.position
            return (point: point.position, foot: first.position + simd_dot(delta, direction) * direction,
                    signedMM: simd_dot(delta, side))
        }
        guard offsets.allSatisfy({ $0.signedMM.isFinite }) else { return nil }
        return offsets.max { abs($0.signedMM) < abs($1.signedMM) }
    }

    var titleKey: String { section == nil ? kind.titleKey : "Section Polyline" }

    var millimetres: Double? {
        guard points.count >= 2, kind == .polyline || points.count == 2 else { return nil }
        let sum = zip(points, points.dropFirst()).reduce(0.0) {
            $0 + simd_distance($1.0.position, $1.1.position)
        }
        return sum.isFinite && sum > 1e-6 ? sum : nil
    }

    var components: SIMD3<Double>? {
        guard kind == .distance, points.count == 2, millimetres != nil else { return nil }
        let delta = points[1].position - points[0].position
        return SIMD3(abs(delta.x), abs(delta.y), abs(delta.z))
    }
}

enum MeasureProjection: String, Codable, CaseIterable, Identifiable {
    case view = "Current View", spatial = "3D", xy = "XY", xz = "XZ", yz = "YZ"
    var id: Self { self }
    var normal: SIMD3<Double>? {
        switch self {
        case .view, .spatial: nil
        case .xy: SIMD3(0, 0, 1)
        case .xz: SIMD3(0, 1, 0)
        case .yz: SIMD3(1, 0, 0)
        }
    }
}

enum MeasureAxis: String, CaseIterable, Identifiable {
    case x = "X", y = "Y", z = "Z"

    var id: Self { self }
    var vector: SIMD3<Double> {
        switch self {
        case .x: SIMD3(1, 0, 0)
        case .y: SIMD3(0, 1, 0)
        case .z: SIMD3(0, 0, 1)
        }
    }

}

struct MeasureSurface: Codable, Equatable {
    var anchor: MeasurePoint
    var normal: SIMD3<Double>
    var tangent: SIMD3<Double>
    let size: Double

    init?(anchor: MeasurePoint, normal: SIMD3<Double>, preferredAxis: SIMD3<Double>, size: Double) {
        let length = simd_length(normal)
        guard length.isFinite, length > 1e-6, size.isFinite, size > 1e-6,
              simd_length_squared(preferredAxis).isFinite,
              anchor.position.x.isFinite, anchor.position.y.isFinite, anchor.position.z.isFinite else { return nil }
        let unit = normal / length
        var tangent = preferredAxis - unit * simd_dot(preferredAxis, unit)
        if simd_length(tangent) < 1e-6 {
            let fallback: SIMD3<Double> = abs(unit.z) < 0.85 ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)
            tangent = simd_cross(fallback, unit)
        }
        self.anchor = anchor
        self.normal = unit
        self.tangent = simd_normalize(tangent)
        self.size = size
    }

    var samplePoints: [MeasurePoint] {
        let half = size * 0.5
        return [anchor,
                MeasurePoint(body: anchor.body, position: anchor.position + tangent * half),
                MeasurePoint(body: anchor.body, position: anchor.position + simd_cross(normal, tangent) * half)]
    }
}

struct MeasurePlane: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var points: [MeasurePoint]
    var surface: MeasureSurface?
    var hidden = false
    var attachment: PlaneAttachment?
    var fitStatistics: PlaneFitStatistics?

    mutating func translate(alongNormal distance: Double) {
        guard let geometry, distance.isFinite, distance != 0 else { return }
        translate(by: geometry.normal * distance)
    }

    mutating func translate(by delta: SIMD3<Double>) {
        guard simd_length_squared(delta).isFinite, delta != .zero else { return }
        if var surface {
            surface.anchor = MeasurePoint(body: surface.anchor.body, position: surface.anchor.position + delta)
            self.surface = surface
        } else {
            points = points.map { MeasurePoint(body: $0.body, position: $0.position + delta) }
        }
    }

    mutating func rotate(around axis: SIMD3<Double>, degrees: Double) {
        guard let geometry else { return }
        let rotation = simd_quatd(angle: degrees * .pi / 180, axis: axis)
        if var surface {
            surface.normal = rotation.act(surface.normal)
            surface.tangent = rotation.act(surface.tangent)
            self.surface = surface
        } else {
            points = points.map { point in
                MeasurePoint(body: point.body,
                             position: geometry.center + rotation.act(point.position - geometry.center))
            }
        }
    }

    var geometry: (center: SIMD3<Double>, normal: SIMD3<Double>, tangent: SIMD3<Double>, size: Double)? {
        if let surface {
            return (surface.anchor.position, surface.normal, surface.tangent, surface.size)
        }
        guard points.count == 3 else { return nil }
        let a = points[0].position, b = points[1].position, c = points[2].position
        let ab = b - a, ac = c - a
        let size = max(simd_length(ab), simd_length(ac), simd_length(b - c))
        let cross = simd_cross(ab, ac)
        let area = simd_length(cross)
        guard size.isFinite, size > 1e-6, area.isFinite, area > size * size * 1e-5 else { return nil }
        return ((a + b + c) / 3, cross / area, simd_normalize(ab), size)
    }
}

enum PlaneLocalAxis: String, Codable, CaseIterable, Identifiable {
    case u = "U", v = "V"
    var id: Self { self }
    var vector: SIMD3<Double> { self == .u ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0) }
}

struct PlaneTilt: Codable, Equatable {
    var axis: PlaneLocalAxis
    var degrees: Double
}

struct PlaneAttachment: Codable, Equatable {
    let parent: UUID
    var offset: SIMD3<Double>
    var normal: SIMD3<Double>
    var tangent: SIMD3<Double>
    var tilt: PlaneTilt?

    init?(plane: MeasurePlane, parent: MeasurePlane, tilt: PlaneTilt? = nil) {
        guard let child = plane.geometry, let base = parent.geometry else { return nil }
        let inverse = Self.basis(normal: base.normal, tangent: base.tangent).transpose
        self.parent = parent.id
        offset = inverse * (child.center - base.center)
        normal = inverse * child.normal
        tangent = inverse * child.tangent
        self.tilt = tilt
        if let tilt { setTilt(tilt) }
    }

    mutating func setTilt(_ tilt: PlaneTilt) {
        let rotation = simd_quatd(angle: tilt.degrees.remainder(dividingBy: 360) * .pi / 180, axis: tilt.axis.vector)
        normal = rotation.act(SIMD3(0, 0, 1))
        tangent = rotation.act(SIMD3(1, 0, 0))
        self.tilt = tilt
    }

    func surface(for plane: MeasurePlane, parent: MeasurePlane) -> MeasureSurface? {
        guard let child = plane.geometry, let base = parent.geometry else { return nil }
        let basis = Self.basis(normal: base.normal, tangent: base.tangent)
        let body = plane.surface?.anchor.body ?? plane.points.first?.body ?? -1
        return MeasureSurface(anchor: MeasurePoint(body: body, position: base.center + basis * offset),
                              normal: basis * normal, preferredAxis: basis * tangent, size: child.size)
    }

    private static func basis(normal: SIMD3<Double>, tangent: SIMD3<Double>) -> simd_double3x3 {
        simd_double3x3(columns: (tangent, simd_cross(normal, tangent), normal))
    }
}

struct PlaneFitStatistics: Codable, Equatable {
    let area: Double?
    let rms: Double
}

struct PlaneCursorMotion {
    let original: MeasurePlane
    let right: SIMD3<Double>
    let up: SIMD3<Double>
    let millimetresPerSceneUnit: Double

    func plane(offset: SIMD2<Double>) -> MeasurePlane {
        var moved = original
        moved.translate(by: (right * offset.x + up * offset.y) * millimetresPerSceneUnit)
        return moved
    }
}

struct SectionCut: Equatable {
    // Positions are in the preview's shared, normalized scene coordinates.
    let center: SIMD3<Float>
    let normal: SIMD3<Float>
    let tangent: SIMD3<Float>
    var body: Int? = nil

    static let epsilon: Float = 0.000002

    var bitangent: SIMD3<Float> { simd_cross(normal, tangent) }

    var equation: SIMD4<Float> {
        SIMD4(normal.x, normal.y, normal.z, -simd_dot(normal, center) - Self.epsilon)
    }

    func includes(_ point: SIMD3<Float>) -> Bool {
        simd_dot(normal, point - center) <= Self.epsilon
    }

    func applies(to id: Int) -> Bool { body == nil || body == id }

    func flipping(_ flipped: Bool) -> Self {
        flipped ? Self(center: center, normal: -normal, tangent: tangent, body: body) : self
    }

    func depthRange(min low: SIMD3<Float>, max high: SIMD3<Float>) -> ClosedRange<Float>? {
        let half = abs(high - low) * 0.5
        let middle = (low + high) * 0.5
        let radius = simd_dot(abs(normal), half)
        let distance = simd_dot(normal, middle - center)
        let near = distance - radius, far = distance + radius
        guard near.isFinite, far.isFinite else { return nil }
        return near...far
    }

    func meetsBox(min low: SIMD3<Float>, max high: SIMD3<Float>) -> Bool {
        guard let range = depthRange(min: low, max: high) else { return false }
        return range.lowerBound <= Self.epsilon && range.upperBound > Self.epsilon
    }

    func inPlane(_ point: SIMD3<Float>) -> SIMD2<Float> {
        let offset = point - center
        return SIMD2(simd_dot(offset, tangent), simd_dot(offset, bitangent))
    }
}

struct SectionAdjustment: Equatable {
    var depthMM = 0.0
    var tiltU = 0.0
    var tiltV = 0.0

    func tilted(_ reference: SectionCut) -> SectionCut {
        guard tiltU != 0 || tiltV != 0, tiltU.isFinite, tiltV.isFinite else { return reference }
        let u = simd_quatf(angle: Float(tiltU * .pi / 180), axis: reference.tangent)
        let v = simd_quatf(angle: Float(tiltV * .pi / 180), axis: reference.bitangent)
        let rotation = v * u
        return SectionCut(center: reference.center, normal: rotation.act(reference.normal),
                          tangent: rotation.act(reference.tangent), body: reference.body)
    }

    func cut(from reference: SectionCut, millimetresPerSceneUnit: Double, flipped: Bool) -> SectionCut {
        let pose = tilted(reference)
        let depth = Float(depthMM / millimetresPerSceneUnit)
        let moved = SectionCut(center: depth.isFinite ? pose.center + pose.normal * depth : pose.center,
                               normal: pose.normal, tangent: pose.tangent, body: pose.body)
        return moved.flipping(flipped)
    }
}

struct MeasureAngle: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var points: [MeasurePoint] = []
    var planes: [UUID] = []
    var projection: MeasureProjection = .spatial
    var viewNormal: SIMD3<Double>?
    var placement: MeasureAnglePlacement?
    var hidden = false
    var lineAxes: [UUID]?
    var signedPlane: UUID?
    var reverseSign: Bool?
}

struct MeasureAnglePlacement: Codable, Equatable {
    var offset = SIMD3<Double>.zero
    // Older versions encoded a free annotation rotation alongside this offset.
    private var orientation: SIMD4<Double>? = SIMD4(0, 0, 0, 1)
}

struct PlaneAngleConstruction {
    let sectionNormal: SIMD3<Double>
    let firstTrace: SIMD3<Double>
    let secondTrace: SIMD3<Double>
    let firstAnchor: SIMD3<Double>
    let secondAnchor: SIMD3<Double>
    let firstFoot: SIMD3<Double>
    let secondFoot: SIMD3<Double>
    let traceIntersection: SIMD3<Double>?
}

struct AngleGeometry {
    let center: SIMD3<Double>
    let first: SIMD3<Double>
    let second: SIMD3<Double>
    let extent: Double
    let radians: Double
    var construction: PlaneAngleConstruction? = nil
    var degrees: Double { radians * 180 / .pi }
}

struct Measurements: Codable, Equatable {
    var planes: [MeasurePlane] = []
    var angles: [MeasureAngle] = []
    var cobbAngles: [PlaneAngleMeasurement] = []
    var anatomicalFrame: AnatomicalFrame?
    var lengths: [MeasureLength] = []
    var constructions: [MeasureConstruction] = []
    var isEmpty: Bool { planes.isEmpty && angles.isEmpty && cobbAngles.isEmpty && lengths.isEmpty && constructions.isEmpty }

    init(planes: [MeasurePlane] = [], angles: [MeasureAngle] = [],
         cobbAngles: [PlaneAngleMeasurement] = [], anatomicalFrame: AnatomicalFrame? = nil,
         lengths: [MeasureLength] = [], constructions: [MeasureConstruction] = []) {
        self.planes = planes
        self.angles = angles
        self.cobbAngles = cobbAngles
        self.anatomicalFrame = anatomicalFrame
        self.lengths = lengths
        self.constructions = constructions
    }

    private enum CodingKeys: String, CodingKey { case planes, angles, cobbAngles, anatomicalFrame, lengths, constructions }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        planes = try values.decodeIfPresent([MeasurePlane].self, forKey: .planes) ?? []
        angles = try values.decodeIfPresent([MeasureAngle].self, forKey: .angles) ?? []
        cobbAngles = try values.decodeIfPresent([PlaneAngleMeasurement].self, forKey: .cobbAngles) ?? []
        anatomicalFrame = try values.decodeIfPresent(AnatomicalFrame.self, forKey: .anatomicalFrame)
        lengths = try values.decodeIfPresent([MeasureLength].self, forKey: .lengths) ?? []
        constructions = try values.decodeIfPresent([MeasureConstruction].self, forKey: .constructions) ?? []
        resolveAttachments()
    }

    func geometry(for angle: MeasureAngle) -> AngleGeometry? {
        if let axes = angle.lineAxes { return lineAngle(axes, for: angle) }
        if angle.planes.count == 2 {
            return planeAngle(for: angle)
        }
        guard angle.points.count == 3 else { return nil }
        let center = angle.points[1].position
        let first = angle.points[0].position - center
        let second = angle.points[2].position - center
        let a = simd_length(first), b = simd_length(second)
        guard a.isFinite, b.isFinite, a > 1e-6, b > 1e-6 else { return nil }
        let u = first / a, v = second / b
        return AngleGeometry(center: center, first: u, second: v, extent: min(a, b),
                             radians: atan2(simd_length(simd_cross(u, v)), simd_dot(u, v)))
    }

    func axis(_ id: UUID) -> (first: MeasurePoint, second: MeasurePoint)? {
        guard let item = constructions.first(where: { $0.id == id }),
              case .axis(let first, let second) = item.geometry else { return nil }
        return (first, second)
    }

    func lineAngle(_ axes: [UUID], for angle: MeasureAngle) -> AngleGeometry? {
        guard axes.count == 2, let a = axis(axes[0]), let b = axis(axes[1]) else { return nil }
        let first = a.second.position - a.first.position
        let second = b.second.position - b.first.position
        guard let u = unitVector(first), let v = unitVector(second) else { return nil }
        let center = (a.first.position + a.second.position + b.first.position + b.second.position) / 4
        let extent = min(simd_length(first), simd_length(second))
        if let id = angle.signedPlane {
            guard let n = planes.first(where: { $0.id == id })?.geometry?.normal else { return nil }
            let p = u - n * simd_dot(u, n), q = v - n * simd_dot(v, n)
            guard simd_length(p) > 1e-3, simd_length(q) > 1e-3 else { return nil }
            let x = simd_normalize(p), y = simd_normalize(q)
            let sign = angle.reverseSign == true ? -1.0 : 1.0
            return AngleGeometry(center: center, first: x, second: y, extent: extent,
                                 radians: sign * atan2(simd_dot(n, simd_cross(x, y)), simd_dot(x, y)))
        }
        let dot = simd_dot(u, v)
        return AngleGeometry(center: center, first: u, second: dot < 0 ? -v : v, extent: extent,
                             radians: atan2(simd_length(simd_cross(u, v)), abs(dot)))
    }

    func canAttach(_ child: UUID, to parent: UUID) -> Bool {
        guard planes.contains(where: { $0.id == parent && $0.geometry != nil }) else { return false }
        var visited = Set([child])
        var ancestor: UUID? = parent
        while let id = ancestor {
            guard visited.insert(id).inserted else { return false }
            ancestor = planes.first(where: { $0.id == id })?.attachment?.parent
        }
        return true
    }

    mutating func resolveAttachments() {
        guard planes.contains(where: { $0.attachment != nil }) else { return }
        let indices = planes.enumerated().reduce(into: [UUID: Int]()) { $0[$1.element.id] = $1.offset }
        var visiting: Set<UUID> = [], resolved: Set<UUID> = []
        var updated = planes
        func resolve(_ index: Int) -> Bool {
            let id = updated[index].id
            if resolved.contains(id) { return true }
            guard visiting.insert(id).inserted else { return false }
            defer { visiting.remove(id) }
            if let link = updated[index].attachment {
                guard let parent = indices[link.parent], resolve(parent),
                      let surface = link.surface(for: updated[index], parent: updated[parent]) else { return false }
                updated[index].surface = surface
            }
            resolved.insert(id)
            return true
        }
        for index in updated.indices { _ = resolve(index) }
        planes = updated
    }

    mutating func setEditedPlane(_ plane: MeasurePlane, previous: MeasurePlane) {
        guard let index = planes.firstIndex(where: { $0.id == plane.id }) else { return }
        var next = plane
        if next.points != previous.points || next.surface != previous.surface {
            if next.fitStatistics == previous.fitStatistics { next.fitStatistics = nil }
            if let link = next.attachment, link == previous.attachment,
               let parent = planes.first(where: { $0.id == link.parent }) {
                let orientationUnchanged = next.geometry?.normal == previous.geometry?.normal
                    && next.geometry?.tangent == previous.geometry?.tangent
                next.attachment = PlaneAttachment(plane: next, parent: parent,
                                                  tilt: orientationUnchanged ? link.tilt : nil)
            }
        }
        planes[index] = next
    }

    private func planeAngle(for angle: MeasureAngle) -> AngleGeometry? {
        guard let firstPlane = planes.first(where: { $0.id == angle.planes[0] }),
              let secondPlane = planes.first(where: { $0.id == angle.planes[1] }),
              let a = firstPlane.geometry, let b = secondPlane.geometry else { return nil }

        let cross = simd_cross(a.normal, b.normal)
        let section: SIMD3<Double>
        if angle.projection == .view {
            guard let normal = angle.viewNormal else { return nil }
            let length = simd_length(normal)
            guard length.isFinite, length > 1e-6 else { return nil }
            section = normal / length
        } else {
            section = angle.projection.normal ?? (simd_length(cross) > 1e-8
                ? simd_normalize(cross) : simd_cross(a.normal, a.tangent))
        }
        let middle = (a.center + b.center) / 2
        let extent = max((a.size + b.size) / 2, simd_distance(a.center, b.center) * 0.5)

        func sectionLine(center: SIMD3<Double>, normal: SIMD3<Double>)
            -> (anchor: SIMD3<Double>, perpendicular: SIMD3<Double>, trace: SIMD3<Double>)? {
            let planarNormal = normal - section * simd_dot(section, normal)
            let length = simd_length(planarNormal)
            guard length > 1e-6 else { return nil }
            let perpendicular = planarNormal / length
            let depth = simd_dot(section, center - middle)
            // Solve both plane equations to anchor the trace near the picked surface.
            let anchor = center - section * depth
                + perpendicular * (depth * simd_dot(section, normal) / length)
            return (anchor, perpendicular, simd_cross(section, perpendicular))
        }

        guard let first = sectionLine(center: a.center, normal: a.normal),
              let second = sectionLine(center: b.center, normal: b.normal) else { return nil }
        let u = first.perpendicular
        let sign = simd_dot(u, second.perpendicular) < 0 ? -1.0 : 1.0
        let v = second.perpendicular * sign
        var direction = simd_normalize(first.trace + second.trace * sign)
        let referenceRight = simd_cross(SIMD3<Double>(0, 0, 1), section)
        let hint = abs(simd_dot(direction, referenceRight)) > 0.1
            ? simd_dot(direction, referenceRight) : simd_dot(direction, SIMD3<Double>(0, 0, 1))
        if hint < 0 { direction = -direction }

        let determinant = simd_dot(simd_cross(first.trace, second.trace), section)
        var crossing: SIMD3<Double>?
        if abs(determinant) > 1e-8 {
            let offset = simd_dot(simd_cross(second.anchor - first.anchor, second.trace), section) / determinant
            let candidate = first.anchor + first.trace * offset
            let along = simd_dot(candidate - middle, direction)
            if abs(along) > extent * 0.12 && along < 0 { direction = -direction }
            // A near-parallel intersection can be outside the model's visible area.
            if simd_distance(candidate, middle) <= extent * 4 { crossing = candidate }
        }

        let offset = angle.placement?.offset ?? .zero
        let vertex = middle - direction * extent * 1.25 + (offset - section * simd_dot(offset, section))
        func foot(on anchor: SIMD3<Double>, perpendicular: SIMD3<Double>) -> SIMD3<Double> {
            vertex - perpendicular * simd_dot(vertex - anchor, perpendicular)
        }
        let drawing = PlaneAngleConstruction(
            sectionNormal: section, firstTrace: first.trace, secondTrace: second.trace,
            firstAnchor: first.anchor, secondAnchor: second.anchor,
            firstFoot: foot(on: first.anchor, perpendicular: u),
            secondFoot: foot(on: second.anchor, perpendicular: v),
            traceIntersection: crossing)
        // Pick the pair of rays enclosing the smaller angle, pointing toward the first trace.
        let facing = simd_dot(drawing.firstFoot - vertex, u) < 0 ? -1.0 : 1.0
        return AngleGeometry(center: vertex, first: u * facing, second: v * facing, extent: extent,
                             radians: atan2(simd_length(simd_cross(u, v)), simd_dot(u, v)),
                             construction: drawing)
    }

    func csv() -> String {
        let includeLengths = !lengths.isEmpty || !constructions.isEmpty
        let includeSection = lengths.contains { $0.section != nil }
        let header = "kind,name,projection,angle_degrees,body_indices,plane_ids,points_mm,hidden"
            + (includeLengths ? ",length_mm,delta_x_mm,delta_y_mm,delta_z_mm" : "")
            + (constructions.isEmpty ? "" : ",signed_offset_mm,radius_mm,fit_rms_mm,construction_ids")
            + (includeSection ? ",chord_mm,signed_sagitta_mm" : "")
        var records: [[String]] = []
        func points(_ list: [MeasurePoint]) -> String {
            list.map { "\($0.position.x) \($0.position.y) \($0.position.z)" }.joined(separator: "; ")
        }
        func bodies(_ list: [MeasurePoint]) -> String {
            list.map { $0.body < 0 ? "" : String($0.body + 1) }.joined(separator: "; ")
        }
        var sectionColumns: [Int: [String]] = [:]
        for plane in planes {
            let samples = plane.surface?.samplePoints ?? plane.points
            records.append(["plane", plane.name, "", "", bodies(samples), plane.id.uuidString,
                            points(samples), String(plane.hidden)])
        }
        for angle in angles {
            let kind = angle.lineAxes != nil ? "line angle" : (angle.planes.isEmpty ? "three-point angle" : "plane angle")
            let projection = angle.signedPlane.flatMap { id in planes.first(where: { $0.id == id })?.name }
                ?? angle.projection.rawValue
            let samples = angle.lineAxes?.compactMap { axis($0) }.flatMap { [$0.first, $0.second] } ?? angle.points
            records.append([kind, angle.name, projection,
                            geometry(for: angle).map { String($0.degrees) } ?? "",
                            bodies(samples), (angle.signedPlane.map { [$0] } ?? angle.planes).map(\.uuidString).joined(separator: "; "),
                            points(samples), String(angle.hidden)])
        }
        for angle in cobbAngles {
            for projection in CobbProjection.allCases {
                records.append(["Plane angle (\(angle.mode.rawValue))", angle.name, projection.title(in: .english),
                                degrees(for: angle, in: projection).map { String($0) } ?? "", "",
                                [angle.planeA.uuidString, angle.planeB.uuidString].joined(separator: "; "), "",
                                String(angle.hidden)])
            }
        }
        if includeLengths {
            for index in records.indices { records[index] += Array(repeating: "", count: 4) }
            for (index, length) in lengths.enumerated() {
                let components = length.components.map { [String($0.x), String($0.y), String($0.z)] } ?? ["", "", ""]
                if length.section != nil {
                    sectionColumns[records.count] = [length.chord.map { String($0) } ?? "",
                                                     length.sagitta.map { String($0.signedMM) } ?? ""]
                }
                records.append([length.section == nil ? length.kind.rawValue : "section_polyline",
                                "\(length.titleKey) \(index + 1)", "", "",
                                bodies(length.points), length.section?.planeID?.uuidString ?? "",
                                points(length.points), String(length.hidden),
                                length.millimetres.map { String($0) } ?? ""] + components)
            }
        }
        if !constructions.isEmpty {
            for index in records.indices { records[index] += Array(repeating: "", count: 4) }
            for item in constructions {
                let values = displayValues(for: item)
                var row = [item.titleKey, item.titleKey, "", "", "", "", "", String(item.hidden)] + Array(repeating: "", count: 8)
                func world(_ p: SIMD3<Double>) -> String { "\(p.x) \(p.y) \(p.z)" }
                switch item.geometry {
                case .axis(let a, let b):
                    row[4] = bodies([a, b])
                    row[6] = points([a, b])
                    row[8] = values.first.map { String($0) } ?? ""
                case .screw(let trajectory):
                    row[1] = trajectory.name
                    row[4] = bodies([trajectory.entry, trajectory.tip])
                    row[6] = points([trajectory.entry, trajectory.tip])
                    row[8] = String(trajectory.length)
                    row[13] = String(trajectory.diameter / 2)
                case .pointToPlane(let point, let id):
                    row[4] = bodies([point])
                    row[5] = id.uuidString
                    row[6] = points([point])
                    row[12] = values.first.map { String($0) } ?? ""
                case .circle(let circle):
                    row[6] = world(circle.center)
                    row[13] = String(circle.radius)
                case .sphere(let sphere):
                    row[6] = world(sphere.center)
                    row[13] = String(sphere.radius)
                    row[14] = sphere.rms.map { String($0) } ?? ""
                case .sphereCenters(let a, let b):
                    row[6] = [a, b].compactMap { center(of: $0) }.map(world).joined(separator: "; ")
                    row[8] = values.first.map { String($0) } ?? ""
                    row[15] = [a.uuidString, b.uuidString].joined(separator: "; ")
                case .profile(let profile):
                    for offset in profile.offsets {
                        var record = row
                        record[6] = [profile.top, profile.bottom, offset.foot, offset.point].map(world).joined(separator: "; ")
                        record[12] = String(offset.signedMM)
                        records.append(record)
                    }
                    continue
                }
                records.append(row)
            }
        }
        return ([header] + records.enumerated().map { index, row in
            let fields = includeSection ? row + (sectionColumns[index] ?? ["", ""]) : row
            return fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
        }).joined(separator: "\r\n") + "\r\n"
    }
}

enum CobbProjection: String, CaseIterable, Codable, Identifiable {
    case spatial = "3D", coronal = "Coronal", sagittal = "Sagittal", axial = "Axial"
    var id: Self { self }

    func title(in language: InterfaceLanguage) -> String {
        switch self {
        case .spatial: language.text("3D")
        case .coronal: language.text("Front")
        case .sagittal: language.text("Side")
        case .axial: language.text("Top")
        }
    }
}

enum CobbAngleMode: String, CaseIterable, Codable, Identifiable {
    case acute = "α", supplementary = "180° − α"
    var id: Self { self }
}

struct PlaneAngleMeasurement: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var planeA: UUID
    var planeB: UUID
    var mode = CobbAngleMode.acute
    var projection = CobbProjection.spatial
    var hidden = false

    func references(_ plane: UUID) -> Bool { planeA == plane || planeB == plane }
}

struct AnatomicalFrame: Codable, Equatable {
    let leftRight: SIMD3<Double>
    let superior: SIMD3<Double>

    static let modelAxes = AnatomicalFrame(front: SIMD3(0, -1, 0), up: SIMD3(0, 0, 1))!

    init?(front: SIMD3<Double>, up: SIMD3<Double>) {
        guard let normal = unitVector(front), let right = unitVector(simd_cross(up, normal)) else { return nil }
        leftRight = right
        superior = simd_cross(normal, right)
    }

    func sectionNormal(for projection: CobbProjection) -> SIMD3<Double>? {
        switch projection {
        case .spatial: nil
        case .coronal: simd_cross(leftRight, superior)
        case .sagittal: leftRight
        case .axial: superior
        }
    }
}

struct CobbGeometry {
    let arc: AngleGeometry
    let section: SIMD3<Double>
    let firstPath: [SIMD3<Double>]
    let secondPath: [SIMD3<Double>]
    let firstTrace: [SIMD3<Double>]
    let secondTrace: [SIMD3<Double>]
}

extension Measurements {
    private func cobbPlanes(_ angle: PlaneAngleMeasurement) -> (MeasurePlane, MeasurePlane)? {
        guard angle.planeA != angle.planeB,
              let a = planes.first(where: { $0.id == angle.planeA }),
              let b = planes.first(where: { $0.id == angle.planeB }) else { return nil }
        return (a, b)
    }

    private func cobbDirections(_ first: SIMD3<Double>, _ second: SIMD3<Double>, section: SIMD3<Double>?)
        -> (SIMD3<Double>, SIMD3<Double>)? {
        func direction(_ normal: SIMD3<Double>) -> SIMD3<Double>? {
            guard let normal = unitVector(normal) else { return nil }
            guard let section else { return normal }
            return unitVector(normal - section * simd_dot(normal, section))
        }
        guard let a = direction(first), let b = direction(second) else { return nil }
        return (a, b)
    }

    private func cobbRadians(_ a: SIMD3<Double>, _ b: SIMD3<Double>, mode: CobbAngleMode) -> Double {
        let acute = acos(min(1, max(0, abs(simd_dot(a, b)))))
        return mode == .acute ? acute : .pi - acute
    }

    func degrees(for angle: PlaneAngleMeasurement, in projection: CobbProjection) -> Double? {
        guard let (first, second) = cobbPlanes(angle),
              let a = first.geometry, let b = second.geometry else { return nil }
        let frame = anatomicalFrame ?? .modelAxes
        let section = frame.sectionNormal(for: projection)
        guard let (u, v) = cobbDirections(a.normal, b.normal, section: section) else { return nil }
        return cobbRadians(u, v, mode: angle.mode) * 180 / .pi
    }

    func cobbGeometry(for angle: PlaneAngleMeasurement) -> CobbGeometry? {
        guard let (first, second) = cobbPlanes(angle),
              let a = first.geometry, let b = second.geometry,
              let normalA = unitVector(a.normal), let normalB = unitVector(b.normal) else { return nil }

        let frame = anatomicalFrame ?? .modelAxes
        let middle = (a.center + b.center) / 2
        let span = max((a.size + b.size) / 2, simd_distance(a.center, b.center) / 2)
        let between = b.center - a.center
        let section = frame.sectionNormal(for: angle.projection)
            ?? unitVector(simd_cross(normalA, normalB))
            ?? unitVector(simd_cross(normalA, between))
            ?? simd_cross(normalA, a.tangent)
        guard let section = unitVector(section),
              let (u, v) = cobbDirections(normalA, normalB, section: section) else { return nil }
        let radians = angle.projection == .spatial
            ? cobbRadians(normalA, normalB, mode: angle.mode)
            : cobbRadians(u, v, mode: angle.mode)

        func projected(_ center: SIMD3<Double>) -> SIMD3<Double> {
            center - section * simd_dot(section, center - middle)
        }
        let anchorA = projected(a.center), anchorB = projected(b.center)
        let aligned = simd_dot(u, v) < 0 ? -v : v
        let traceA = simd_cross(section, u), traceB = simd_cross(section, v)
        var tangent = simd_normalize(simd_cross(section, u + aligned))
        let right = unitVector(simd_cross(frame.superior, section)) ?? frame.leftRight
        if simd_dot(tangent, right) < 0 { tangent = -tangent }
        let determinant = simd_dot(simd_cross(traceA, traceB), section)
        var crossing: SIMD3<Double>?
        if abs(determinant) > 1e-8 {
            let candidate = anchorA + traceA * (simd_dot(simd_cross(anchorB - anchorA, traceB), section) / determinant)
            if simd_distance(candidate, middle) < span * 5 {
                crossing = candidate
                if simd_dot(candidate - middle, tangent) < -span * 0.2 { tangent = -tangent }
            }
        }

        // Keep the angle legible beside the planes, even if the trace intersection lies far away.
        let vertex = middle - tangent * span * 1.5
        func guide(center: SIMD3<Double>, anchor: SIMD3<Double>, trace: SIMD3<Double>) ->
            (path: [SIMD3<Double>], trace: [SIMD3<Double>], foot: SIMD3<Double>) {
            let footOffset = simd_dot(vertex - anchor, trace)
            let foot = anchor + trace * footOffset
            let crossingOffset = crossing.map { simd_dot($0 - anchor, trace) } ?? 0
            let start = min(-span * 0.65, footOffset - span * 0.19, crossingOffset)
            let end = max(span * 0.65, footOffset + span * 0.19, crossingOffset)
            return ([center, anchor, foot, vertex], [anchor + trace * start, anchor + trace * end], foot)
        }
        let guideA = guide(center: a.center, anchor: anchorA, trace: traceA)
        let guideB = guide(center: b.center, anchor: anchorB, trace: traceB)
        let facing = simd_dot(guideA.foot - vertex, u) < 0 ? -1.0 : 1.0
        let other = angle.mode == .acute ? aligned : -aligned
        let extent = min(span, max(span * 0.65, min(simd_distance(guideA.foot, vertex),
                                                    simd_distance(guideB.foot, vertex))))
        return CobbGeometry(arc: AngleGeometry(center: vertex, first: u * facing, second: other * facing,
                                               extent: extent, radians: radians),
                            section: section, firstPath: guideA.path, secondPath: guideB.path,
                            firstTrace: guideA.trace, secondTrace: guideB.trace)
    }

    func cobbReport(_ angle: PlaneAngleMeasurement, in language: InterfaceLanguage = .english) -> String {
        let results = CobbProjection.allCases.map { projection in
            "\(projection.title(in: language)) \(cobbDegrees(degrees(for: angle, in: projection), in: language))"
        }
        return language.text("Plane Angle") + " · " + results.joined(separator: " · ") + " · " + angle.mode.rawValue
    }
}

func cobbDegrees(_ degrees: Double?, in language: InterfaceLanguage = .english) -> String {
    guard let degrees else { return "—" }
    return degrees.formatted(.number.precision(.fractionLength(1)).locale(language.locale)) + "°"
}

private func unitVector(_ value: SIMD3<Double>) -> SIMD3<Double>? {
    let length = simd_length(value)
    return length.isFinite && length > 1e-8 ? value / length : nil
}

struct PlaneFitSample {
    let point: MeasurePoint
    var weight = 1.0
}

enum PlaneFit {
    static func statistics(_ samples: [PlaneFitSample], for surface: MeasureSurface,
                           areaWeighted: Bool) -> PlaneFitStatistics? {
        let total = samples.reduce(0) { $0 + $1.weight }
        guard total.isFinite, total > 0 else { return nil }
        let meanSquare = samples.reduce(0.0) { sum, sample in
            let distance = simd_dot(sample.point.position - surface.anchor.position, surface.normal)
            return sum + distance * distance * sample.weight / total
        }
        guard meanSquare.isFinite else { return nil }
        return PlaneFitStatistics(area: areaWeighted ? total : nil, rms: sqrt(meanSquare))
    }

    static func triangle(_ a: MeasurePoint, _ b: MeasurePoint, _ c: MeasurePoint) -> [PlaneFitSample] {
        let weight = simd_length(simd_cross(b.position - a.position, c.position - a.position)) / 6
        guard weight.isFinite, weight > 0 else { return [] }
        // Three-point triangle quadrature integrates the covariance of a uniform triangle exactly.
        let middle = (a.position + b.position + c.position) / 6
        return [a, b, c].map {
            PlaneFitSample(point: MeasurePoint(body: $0.body, position: middle + $0.position / 2), weight: weight)
        }
    }

    static func surface(_ samples: [PlaneFitSample], normalHint: SIMD3<Double>,
                        preferredAxis: SIMD3<Double>) -> MeasureSurface? {
        guard samples.count >= 3, let first = samples.first?.point,
              samples.allSatisfy({ $0.point.body == first.body && $0.weight.isFinite && $0.weight > 0 }) else { return nil }
        let total = samples.reduce(0) { $0 + $1.weight }
        guard total.isFinite, total > 0 else { return nil }
        let center = first.position + samples.reduce(SIMD3<Double>.zero) {
            $0 + ($1.point.position - first.position) * ($1.weight / total)
        }
        let radius = samples.map { simd_distance(center, $0.point.position) }.max() ?? 0
        guard radius.isFinite, radius > 1e-6 else { return nil }
        var covariance = simd_double3x3(diagonal: .zero)
        for sample in samples {
            let d = (sample.point.position - center) / radius
            let weight = sample.weight / total
            for i in 0..<3 { covariance[i] += d * (d[i] * weight) }
        }
        var vectors = matrix_identity_double3x3
        for _ in 0..<24 {
            let (p, q) = [(0, 1), (0, 2), (1, 2)].max {
                abs(covariance[$0.0][$0.1]) < abs(covariance[$1.0][$1.1])
            }!
            guard abs(covariance[p][q]) > 1e-13 else { break }
            let theta = 0.5 * atan2(2 * covariance[p][q], covariance[q][q] - covariance[p][p])
            var rotation = matrix_identity_double3x3
            rotation[p][p] = cos(theta)
            rotation[p][q] = -sin(theta)
            rotation[q][p] = sin(theta)
            rotation[q][q] = cos(theta)
            covariance = rotation.transpose * covariance * rotation
            vectors = vectors * rotation
        }
        let indices = (0..<3).sorted { covariance[$0][$0] < covariance[$1][$1] }
        let low = covariance[indices[0]][indices[0]], middle = covariance[indices[1]][indices[1]]
        let high = covariance[indices[2]][indices[2]]
        guard high.isFinite, high > 0, middle - low > high * 1e-8 else { return nil }
        let axis = vectors[indices[0]]
        let normal = simd_dot(axis, normalHint) < 0 ? -axis : axis
        return MeasureSurface(anchor: MeasurePoint(body: first.body, position: center),
                              normal: normal, preferredAxis: preferredAxis, size: 2 * radius)
    }
}
