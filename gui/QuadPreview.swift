import AppKit
import Metal
import SceneKit
import SwiftUI
import simd

struct PreviewMesh {
    var points: [SIMD3<Float>]
    var triangles: [UInt32]
    var edges: [UInt32]
    var faceCount: Int
    var openEdges: [UInt32] = []

    struct Frame: Codable, Equatable {
        let center: SIMD3<Float>
        let diameter: Float
    }

    struct Display {
        let node: SCNNode
        let frame: Frame
        let faceCount: Int

        static func group(_ models: [Display], in frame: Frame) -> Display {
            let root = SCNNode()
            for model in models { root.addChildNode(model.node) }
            return Display(node: root, frame: frame, faceCount: models.reduce(0) { $0 + $1.faceCount })
        }
    }

    static func load(_ url: URL, requireQuads: Bool = false) throws -> PreviewMesh {
        if url.pathExtension.lowercased() == "stl" {
            do { return try binarySTL(url) }
            catch PreviewError.binarySTL { return try textSTL(url) }
        }

        let text = try String(contentsOf: url, encoding: .utf8)
        var points: [SIMD3<Float>] = []
        var triangles: [UInt32] = []
        var edges: [UInt32] = []
        var boundaries: [UInt32] = []
        var faceCount = 0
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.first == "v", fields.count == 4,
               let x = Float(fields[1]), let y = Float(fields[2]), let z = Float(fields[3]) {
                points.append(SIMD3(x, y, z))
            } else if fields.first == "f" || fields.first == "l" {
                let indices = fields.dropFirst().compactMap { UInt32($0) }
                guard indices.count == fields.count - 1,
                      indices.allSatisfy({ $0 > 0 && Int($0) <= points.count }) else {
                    throw PreviewError.badGeometry
                }
                let ids = indices.map { $0 - 1 }
                if fields.first == "l" {
                    guard ids.count >= 2 else { throw PreviewError.badGeometry }
                    for (a, b) in zip(ids, ids.dropFirst()) { boundaries += [a, b] }
                } else {
                    guard ids.count == 4 || (!requireQuads && ids.count == 3) else {
                        throw PreviewError.badGeometry
                    }
                    let a = ids[0], b = ids[1], c = ids[2]
                    triangles += [a, b, c]
                    edges += [a, b, b, c]
                    if ids.count == 4 {
                        let d = ids[3]
                        triangles += [a, c, d]
                        edges += [c, d, d, a]
                    } else {
                        edges += [c, a]
                    }
                    faceCount += 1
                }
            }
        }
        guard !triangles.isEmpty else { throw PreviewError.badGeometry }
        return PreviewMesh(points: points, triangles: triangles,
                           edges: boundaries.isEmpty ? edges : boundaries, faceCount: faceCount)
    }

    static func stlTriangleCount(_ url: URL) throws -> Int {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let header = try input.read(upToCount: 84), header.count == 84 else { throw PreviewError.binarySTL }
        return header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self))) }
    }

    static func objTriangleCount(_ url: URL) throws -> Int {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var count = 0
            var fields = 0
            var inWord = false
            var face = false
            for byte in bytes {
                if byte == 10 || byte == 13 {
                    if face { count += max(0, fields - 3) }
                    fields = 0
                    inWord = false
                    face = false
                } else if byte == 32 || byte == 9 {
                    inWord = false
                } else if !inWord {
                    if fields == 0 { face = byte == 102 }
                    fields += 1
                    inWord = true
                }
            }
            return count + (face ? max(0, fields - 3) : 0)
        }
    }

    private static func binarySTL(_ url: URL) throws -> PreviewMesh {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 84 else { throw PreviewError.binarySTL }
        return try data.withUnsafeBytes { bytes in
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            let count = Int(word(80))
            guard count > 0, data.count == 84 + 50 * count else { throw PreviewError.binarySTL }
            guard count <= 3_000_000 else { throw PreviewError.previewBudget }
            var points: [SIMD3<Float>] = []
            var edges: [UInt32] = []
            points.reserveCapacity(count * 3)
            edges.reserveCapacity(count * 6)
            for index in 0..<count {
                let start = 84 + index * 50 + 12
                let a = UInt32(points.count)
                edges += [a, a + 1, a + 1, a + 2, a + 2, a]
                for corner in 0..<3 {
                    let p = start + corner * 12
                    let point = SIMD3(Float(bitPattern: word(p)), Float(bitPattern: word(p + 4)),
                                      Float(bitPattern: word(p + 8)))
                    guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { throw PreviewError.badGeometry }
                    points.append(point)
                }
            }
            return PreviewMesh(points: points, triangles: (0..<points.count).map(UInt32.init),
                               edges: edges, faceCount: count)
        }
    }

    private static func textSTL(_ url: URL) throws -> PreviewMesh {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw PreviewError.binarySTL }
        var points: [SIMD3<Float>] = []
        var edges: [UInt32] = []
        var start: Int?
        var hasSolid = false
        var ended = false
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            switch fields.first?.lowercased() {
            case "solid": hasSolid = true
            case "endsolid": ended = true
            case "facet":
                guard hasSolid, start == nil else { throw PreviewError.binarySTL }
                start = points.count
            case "vertex":
                guard let start, points.count - start < 3, fields.count == 4,
                      let x = Float(fields[1]), let y = Float(fields[2]), let z = Float(fields[3]),
                      x.isFinite, y.isFinite, z.isFinite else { throw PreviewError.badGeometry }
                points.append(SIMD3(x, y, z))
            case "endfacet":
                guard let first = start, points.count - first == 3 else { throw PreviewError.badGeometry }
                guard points.count / 3 <= 3_000_000 else { throw PreviewError.previewBudget }
                let a = UInt32(first)
                edges += [a, a + 1, a + 1, a + 2, a + 2, a]
                start = nil
            default: break
            }
        }
        guard hasSolid, ended, start == nil, !points.isEmpty else { throw PreviewError.binarySTL }
        return PreviewMesh(points: points, triangles: (0..<points.count).map(UInt32.init),
                           edges: edges, faceCount: points.count / 3)
    }

    func stlComponents() -> [PreviewMesh] {
        var vertices: [SIMD3<Float>: UInt32] = [:]
        // Store the first triangle corner; a negative value marks a shared edge.
        var edgeOwners: [UInt64: Int] = [:]
        var parent = Array(0..<faceCount)
        func root(_ face: Int) -> Int {
            var face = face
            while parent[face] != face {
                parent[face] = parent[parent[face]]
                face = parent[face]
            }
            return face
        }

        for face in 0..<faceCount {
            let corners = (0..<3).map { corner -> UInt32 in
                let point = points[Int(triangles[face * 3 + corner])]
                let next = UInt32(vertices.count)
                if let vertex = vertices[point] { return vertex }
                vertices[point] = next
                return next
            }
            for corner in 0..<3 {
                let a = corners[corner], b = corners[(corner + 1) % 3]
                guard a != b else { continue }
                let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                if let owner = edgeOwners[key] {
                    let firstCorner = owner >= 0 ? owner : ~owner
                    let left = root(face), right = root(firstCorner / 3)
                    parent[max(left, right)] = min(left, right)
                    if owner >= 0 { edgeOwners[key] = ~owner }
                } else {
                    edgeOwners[key] = face * 3 + corner
                }
            }
        }
        let groups = Dictionary(grouping: 0..<faceCount, by: root)
        let exteriorCorners = edgeOwners.values.filter { $0 >= 0 }
        if groups.count == 1 {
            var mesh = self
            mesh.openEdges = exteriorCorners.flatMap { corner in
                [triangles[corner], triangles[corner / 3 * 3 + (corner + 1) % 3]]
            }
            return [mesh]
        }
        let openSides = Dictionary(grouping: exteriorCorners, by: { $0 / 3 })
        return groups.keys.sorted().compactMap { key in
            guard let faces = groups[key] else { return nil }
            let points = faces.flatMap { face in
                (0..<3).map { self.points[Int(triangles[face * 3 + $0])] }
            }
            let edges = stride(from: 0, to: points.count, by: 3).flatMap { index -> [UInt32] in
                let a = UInt32(index)
                return [a, a + 1, a + 1, a + 2, a + 2, a]
            }
            let openEdges = faces.enumerated().flatMap { index, face in
                (openSides[face] ?? []).flatMap { corner -> [UInt32] in
                    let base = index * 3
                    return [UInt32(base + corner % 3), UInt32(base + (corner + 1) % 3)]
                }
            }
            return PreviewMesh(points: points, triangles: (0..<points.count).map(UInt32.init),
                               edges: edges, faceCount: faces.count, openEdges: openEdges)
        }
    }

    func writeSTL(_ url: URL) throws {
        try Self.writeSTL([self], to: url)
    }

    static func writeSTL(_ meshes: [PreviewMesh], to url: URL) throws {
        let count = meshes.reduce(0) { $0 + $1.triangles.count / 3 }
        guard let triangleCount = UInt32(exactly: count), triangleCount > 0 else { throw PreviewError.badGeometry }
        var data = Data(count: 80)
        data.reserveCapacity(84 + count * 50)
        let emptyNormal = Data(count: 12)
        func append(_ value: UInt32) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        append(triangleCount)
        for mesh in meshes {
            for start in stride(from: 0, to: mesh.triangles.count, by: 3) {
                data.append(emptyNormal)
                for corner in 0..<3 {
                    let point = mesh.points[Int(mesh.triangles[start + corner])]
                    append(point.x.bitPattern)
                    append(point.y.bitPattern)
                    append(point.z.bitPattern)
                }
                data.append(contentsOf: [0, 0])
            }
        }
        try data.write(to: url, options: .atomic)
    }

    static func frame(for meshes: [PreviewMesh]) throws -> Frame {
        guard let first = meshes.first?.points.first else { throw PreviewError.badGeometry }
        var lo = first
        var hi = first
        for mesh in meshes {
            for point in mesh.points {
                guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { throw PreviewError.badGeometry }
                lo = simd_min(lo, point)
                hi = simd_max(hi, point)
            }
        }
        let span = hi - lo
        let diameter = max(span.x, span.y, span.z)
        guard diameter.isFinite, diameter > 0 else { throw PreviewError.badGeometry }
        return Frame(center: lo + span * 0.5, diameter: diameter)
    }

    static func normals(_ local: [SIMD3<Float>], _ triangles: [UInt32]) -> SCNGeometrySource {
        var normals = Array(repeating: SIMD3<Float>.zero, count: local.count)
        for i in stride(from: 0, to: triangles.count, by: 3) {
            let a = Int(triangles[i]), b = Int(triangles[i + 1]), c = Int(triangles[i + 2])
            let normal = simd_cross(local[b] - local[a], local[c] - local[a])
            normals[a] += normal
            normals[b] += normal
            normals[c] += normal
        }
        return PreviewSurface.source(normals.map {
            simd_length_squared($0) > 0 ? simd_normalize($0) : SIMD3(0, 0, 1)
        }, as: .normal)

    }

    func makeDisplay(in reference: Frame? = nil, part: Int? = nil) throws -> Display {
        let frame = try reference ?? Self.frame(for: [self])
        let local = points.map { ($0 - frame.center) / frame.diameter * 2 }
        guard local.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
            throw PreviewError.badGeometry
        }
        let vertices = PreviewSurface.source(local, as: .vertex)
        let normalSource = Self.normals(local, triangles)
        let triangleData = triangles.withUnsafeBytes { Data($0) }
        let surface = SCNGeometry(sources: [vertices, normalSource],
                                  elements: [SCNGeometryElement(data: triangleData, primitiveType: .triangles,
                                                                primitiveCount: triangles.count / 3,
                                                                bytesPerIndex: MemoryLayout<UInt32>.size)])
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.isDoubleSided = true
        material.diffuse.contents = BodyColor.standard.nsColor
        surface.materials = [material]
        let root = PreviewSurface(positions: vertices, triangles: triangleData, surface: surface,
                                  openEdges: openEdges)
        root.name = part.map(String.init)

        if !edges.isEmpty {
            let wire = SCNGeometry(sources: [vertices],
                                   elements: [SCNGeometryElement(indices: edges, primitiveType: .line)])
            let ink = SCNMaterial()
            ink.lightingModel = .constant
            ink.diffuse.contents = NSColor(red: 0.07, green: 0.15, blue: 0.22, alpha: 0.85)
            ink.writesToDepthBuffer = false
            wire.materials = [ink]
            let overlay = SCNNode(geometry: wire)
            overlay.name = "meshEdges"
            overlay.categoryBitMask = 2
            overlay.renderingOrder = 2
            root.addChildNode(overlay)
        }
        return Display(node: root, frame: frame, faceCount: faceCount)
    }
}

enum PreviewError: LocalizedError {
    case binarySTL, badGeometry, previewBudget

    var errorDescription: String? {
        switch self {
        case .binarySTL: return ui("Choose a valid STL file.")
        case .badGeometry: return ui("Could not load the geometry preview.")
        case .previewBudget: return ui("Preview unavailable for STL files with more than 3 million triangles.")
        }
    }
}

struct MeasureHit {
    let body: Int
    let point: SIMD3<Float>
    let normal: SIMD3<Float>
    let bodySpan: Float
    let faceIndex: Int
    let triangle: [SIMD3<Float>]
    var unitsPerPoint: Double = 0.002
    var pickedEdge: [SIMD3<Float>]?
    var edgeRequested = false
}

struct SectionPick {
    let position: SIMD2<Double>
    let cut: SectionCut
    let paths: [[SIMD2<Float>]]?
    let pathBodies: [Int]
    let generation: UUID
    let snapRadius: Double
}

enum MeasureHandle: String {
    case move, slide, tiltU, tiltV, spin, view

    static let category = 1 << 7
    static let planeCategory = 1 << 8
}

struct MeasurePointer {
    let position: SIMD2<Double>
    let rayOrigin: SIMD3<Double>
    let rayDirection: SIMD3<Double>
    let unitsPerPoint: Double
}

enum MeasureGizmoEvent {
    case begin(MeasureHandle, MeasurePointer, fine: Bool)
    case change(MeasurePointer)
    case end(MeasurePointer)
}

struct QuadPreview: NSViewRepresentable {
    let model: SCNNode?
    let showEdges: Bool
    let camera: PreviewCamera
    let selection: Set<Int>
    let partName: String?
    let isResult: Bool
    let deviation: [Int: DeviationSamples]
    let select: (Set<Int>, Bool, Bool) -> Void
    let rename: (Int, String) -> Void
    var bodyColors: [Int: BodyColor] = [:]
    var presentation = false
    var measurePick: ((MeasureHit) -> Void)? = nil
    var measureBrush: (([MeasureHit]) -> Void)? = nil
    var measureOverlay: MeasureOverlay? = nil
    var measureRotation: ((CGFloat, Bool) -> Void)? = nil
    var selectMeasurePlane: ((UUID, Bool) -> Void)? = nil
    var measureGizmo: ((MeasureGizmoEvent) -> Void)? = nil
    var emptyMeasurePick: ((SIMD3<Float>) -> Void)? = nil
    var section: SectionCut? = nil
    var sectionPick: ((SectionPick) -> Void)? = nil
    var constructionPick: ((UUID, Bool) -> Void)? = nil
    var planeMove: ((SIMD2<Double>, Bool) -> Void)? = nil
    var planeMoveCenter: SIMD3<Float>? = nil
    var cadOverlay: CADOverlay? = nil
    var cadPointer: ((CADPointerEvent) -> Void)? = nil
    var cadNavigation = false
    var cadHover: ((Int?) -> Void)? = nil
    var cadTrace: ((CADTraceEvent) -> Void)? = nil
    var paperFrame: PreviewMesh.Frame? = nil

    func makeNSView(context: Context) -> ModelView {
        ModelView(controls: camera, isResult: isResult, presentation: presentation)
    }

    func updateNSView(_ view: ModelView, context: Context) {
        view.setPaperFrame(paperFrame)
        view.selectPart = select
        view.renamePart = rename
        view.measurePick = measurePick
        view.measureBrush = measureBrush
        view.measureRotation = measureRotation
        view.selectMeasurePlane = selectMeasurePlane
        view.measureGizmo = measureGizmo
        view.emptyMeasurePick = emptyMeasurePick
        view.sectionPick = sectionPick
        view.constructionPick = constructionPick
        view.setPlaneMove(planeMove, center: planeMoveCenter)
        view.setMeasureOverlay(measureOverlay)
        view.display(model, showEdges: showEdges, selection: selection, name: partName,
                     deviation: deviation, bodyColors: bodyColors, section: section)
        view.cadPointer = cadPointer
        view.cadNavigation = cadNavigation
        view.cadHover = cadHover
        view.cadTrace = cadTrace
        view.setCADOverlay(cadOverlay)
    }

    static func dismantleNSView(_ view: ModelView, coordinator: ()) {
        view.clearSection()
    }
}

final class PreviewCamera: ObservableObject {
    struct State: Codable {
        let target: SIMD3<Float>
        let yaw: Float
        let pitch: Float
        let distance: Float
    }

    private let views = NSHashTable<ModelView>.weakObjects()
    private var target = SIMD3<Float>.zero
    private var yaw: Float = 0.6
    private var pitch: Float = 0.4
    private var distance: Float = 5.4
    private let presentation: Bool
    var reduceMotion = false
    var orientationLocked = false
    private(set) var orthographic = false
    private(set) var showsPaperGrid = false

    func toggleProjection() {
        orthographic.toggle()
        apply()
    }
    private var motionTimer: Timer?
    private var destination: (target: SIMD3<Float>, distance: Float)?
    private var autoRotating = false

    init(presentation: Bool = false) { self.presentation = presentation }
    deinit { motionTimer?.invalidate() }

    var right: SIMD3<Float> { orientation.act(SIMD3(1, 0, 0)) }
    var up: SIMD3<Float> { orientation.act(SIMD3(0, 1, 0)) }

    var towardViewer: SIMD3<Float> { orientation.act(SIMD3(0, 0, 1)) }

    var state: State { State(target: target, yaw: yaw, pitch: pitch, distance: distance) }

    func restore(_ state: State) {
        guard state.target.x.isFinite, state.target.y.isFinite, state.target.z.isFinite,
              state.yaw.isFinite, abs(state.pitch) <= .pi / 2,
              (0.12...45).contains(state.distance) else { return }
        target = state.target
        yaw = state.yaw
        pitch = state.pitch
        distance = state.distance
        showsPaperGrid = false
        destination = nil
        apply()
    }

    func attach(_ view: ModelView) {
        views.add(view)
        apply()
    }

    func frame() {
        destination = nil
        target = .zero
        yaw = 0.6
        pitch = 0.4
        distance = 5.4
        showsPaperGrid = false
        apply()
    }

    func rotate(dx: Float, dy: Float, around pivot: SIMD3<Float>? = nil) {
        guard !orientationLocked, dx != 0 || dy != 0 else { return }
        showsPaperGrid = false
        let old = orientation
        let sensitivity: Float = presentation ? 0.0065 : 0.009
        yaw -= dx * sensitivity
        pitch = min(1.53, max(-1.53, pitch + dy * sensitivity))
        if let pivot {
            let delta = orientation * old.inverse
            target = pivot + delta.act(target - pivot)
            destination = nil
        }
        apply()
    }

    func orient(_ direction: SIMD3<Float>, fromViewCube: Bool = false) {
        guard !orientationLocked, simd_length_squared(direction) > 0 else { return }
        let unit = simd_normalize(direction)
        yaw = unit.x == 0 && unit.y == 0 ? 0 : atan2(unit.x, -unit.y)
        pitch = asin(unit.z)
        showsPaperGrid = fromViewCube && [direction.x, direction.y, direction.z].filter { $0 != 0 }.count == 1
        apply()
    }

    func snapOrbit(around pivot: SIMD3<Float>?) {
        guard !orientationLocked else { return }
        let old = orientation
        let direction = towardViewer
        let axes: [Float] = [-1, 0, 1]
        var closest = direction
        var alignment: Float = -1
        for x in axes {
            for y in axes {
                for z in axes where x != 0 || y != 0 || z != 0 {
                    let axis = simd_normalize(SIMD3(x, y, z))
                    let score = simd_dot(axis, direction)
                    if score > alignment { alignment = score; closest = axis }
                }
            }
        }
        yaw = closest.x == 0 && closest.y == 0 ? yaw : atan2(closest.x, -closest.y)
        pitch = asin(closest.z)
        if let pivot { target = pivot + (orientation * old.inverse).act(target - pivot) }
        destination = nil
        orthographic = true
        showsPaperGrid = false
        apply()
    }

    func pan(by direction: SIMD3<Float>, height: CGFloat) {
        let delta = direction * (distance * 0.66 / Float(max(height, 1)))
        target += delta
        destination?.target += delta
        apply()
    }

    func zoom(by delta: Float) {
        let current = destination?.distance ?? distance
        move(to: destination?.target ?? target,
             distance: min(45, max(0.12, current * exp(min(2, max(-2, delta))))))
    }

    func zoom(by delta: Float, toward anchor: SIMD3<Float>) {
        let current = destination?.distance ?? distance
        let from = destination?.target ?? target
        let next = min(45, max(0.12, current * exp(min(2, max(-2, delta)))))
        let planeOffset = anchor - from
        let planar = planeOffset - towardViewer * simd_dot(planeOffset, towardViewer)
        move(to: from + planar * (1 - next / current), distance: next)
    }

    func center(on position: SIMD3<Float>) {
        move(to: position, distance: distance)
    }

    func fit(_ model: SCNNode, selection: Set<Int>? = nil, aspect: CGFloat, rotating: Bool = false) {
        fit([model], selection: selection, aspect: aspect, rotating: rotating)
    }

    func fit(_ models: [SCNNode], selection: Set<Int>? = nil, aspect: CGFloat, rotating: Bool = false) {
        let nodes = models.flatMap(\.childNodes).filter { node in
            guard let id = node.name.flatMap(Int.init) else { return false }
            return selection?.contains(id) ?? true
        }
        let corners = nodes.flatMap { node -> [SIMD3<Float>] in
            let (lo, hi) = node.boundingBox
            return [lo.x, hi.x].flatMap { x in
                [lo.y, hi.y].flatMap { y in
                    [lo.z, hi.z].map { z in node.simdConvertPosition(SIMD3(Float(x), Float(y), Float(z)), to: nil) }
                }
            }
        }
        guard let first = corners.first else { return }
        let center = (corners.reduce(first, simd_min) + corners.reduce(first, simd_max)) / 2
        let inverse = orientation.inverse
        let tanY = tan(Float(35 * Double.pi / 360)) * 0.69
        let tanX = tanY * max(0.12, Float(aspect))
        let needed: Float
        if rotating {
            let radius = corners.reduce(Float(0)) { max($0, simd_distance($1, center)) }
            needed = radius / sin(atan(min(tanX, tanY)))
        } else {
            needed = corners.reduce(Float(0.12)) { distance, point in
                let p = inverse.act(point - center)
                return max(distance, p.z + max(abs(p.x) / tanX, abs(p.y) / tanY))
            }
        }
        move(to: center, distance: min(45, max(0.12, needed)))
    }

    func setAutoRotate(_ enabled: Bool) {
        autoRotating = enabled
        if enabled { startMotion() }
    }

    private func move(to center: SIMD3<Float>, distance: Float, animated: Bool = true) {
        if presentation && !reduceMotion && animated {
            destination = (center, distance)
            startMotion()
        } else {
            destination = nil
            target = center
            self.distance = distance
            apply()
        }
    }

    private func startMotion() {
        guard motionTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.stepMotion() }
        motionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stepMotion() {
        if autoRotating {
            showsPaperGrid = false
            yaw = (yaw + 0.0045).truncatingRemainder(dividingBy: 2 * .pi)
        }
        if let destination {
            target += (destination.target - target) * 0.20
            distance += (destination.distance - distance) * 0.20
            if simd_distance(target, destination.target) < 0.0005 && abs(distance - destination.distance) < 0.0005 {
                target = destination.target
                distance = destination.distance
                self.destination = nil
            }
        }
        apply()
        if !autoRotating && destination == nil {
            motionTimer?.invalidate()
            motionTimer = nil
        }
    }

    private var orientation: simd_quatf {
        simd_quatf(angle: yaw, axis: SIMD3(0, 0, 1)) *
            simd_quatf(angle: .pi / 2 - pitch, axis: SIMD3(1, 0, 0))
    }

    private func apply() {
        let orientation = self.orientation
        let position = target + orientation.act(SIMD3(0, 0, distance))
        for view in views.allObjects { view.updateCamera(position: position, orientation: orientation) }
        for cube in cubes.allObjects { cube.updateOrientation(orientation) }
    }

    private let cubes = NSHashTable<OrientationView>.weakObjects()

    func attach(_ cube: OrientationView) {
        cubes.add(cube)
        apply()
    }
}

private final class SelectionMarquee: NSView {
    var color = NSColor.systemYellow
    var rectangle = CGRect.zero { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !rectangle.isEmpty else { return }
        color.withAlphaComponent(0.14).setFill()
        NSBezierPath(rect: rectangle).fill()
        color.setStroke()
        let border = NSBezierPath(rect: rectangle)
        border.lineWidth = 1
        border.setLineDash([4, 3], count: 2, phase: 0)
        border.stroke()
    }
}

private final class ViewportPaper {
    private static let textures = NSCache<NSNumber, CGImage>()

    private static func texture(size: Int) -> CGImage? {
        let key = NSNumber(value: size)
        if let image = textures.object(forKey: key) { return image }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let side = CGFloat(size)
        context.setFillColor(DraftingPaper.background.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        for index in 0...5 {
            let major = index == 0 || index == 5
            let coordinate = side * CGFloat(index) / 5
            context.setStrokeColor((major ? DraftingPaper.majorGrid : DraftingPaper.minorGrid).cgColor)
            context.setLineWidth(major ? 2.2 : 1.5)
            context.move(to: CGPoint(x: coordinate, y: 0))
            context.addLine(to: CGPoint(x: coordinate, y: side))
            context.move(to: CGPoint(x: 0, y: coordinate))
            context.addLine(to: CGPoint(x: side, y: coordinate))
            context.strokePath()
        }
        guard let image = context.makeImage() else { return nil }
        textures.setObject(image, forKey: key)
        return image
    }

    private let material = SCNMaterial()
    private var textureSize = 0
    let node: SCNNode
    var unitsPerScene = 10.0

    init() {
        let geometry = SCNPlane(width: 1, height: 1)
        node = SCNNode(geometry: geometry)
        node.position.z = -80
        node.renderingOrder = -100
        node.categoryBitMask = 1 << 7
        material.lightingModel = .constant
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        node.isHidden = true
        material.diffuse.wrapS = .repeat
        material.diffuse.wrapT = .repeat
        material.diffuse.minificationFilter = .linear
        material.diffuse.magnificationFilter = .linear
        material.diffuse.mipFilter = .linear
        geometry.materials = [material]
    }

    func update(bounds: CGRect, lens: SCNCamera, target: SIMD3<Float>,
                distance: Float, right: SIMD3<Float>, up: SIMD3<Float>) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let tangent = tan(lens.fieldOfView * .pi / 360)
        let extent = lens.usesOrthographicProjection ? lens.orthographicScale : Double(distance) * tangent
        // In perspective, millimetre spacing is measured at the camera target depth.
        let heightMM = extent * 2 * unitsPerScene
        let aspect = bounds.width / bounds.height
        let pixelsPerMM = bounds.height / heightMM
        guard let step = DraftingPaper.step(pixelsPerMM: pixelsPerMM, longestSide: max(bounds.width, bounds.height)) else { return }
        let tileMM = step * 5
        let tilePixels = 2 * pixelsPerMM * tileMM
        let size = [64, 128, 256, 512, 1024, 2048].first { Double($0) >= tilePixels } ?? 2048
        if size != textureSize {
            guard let image = Self.texture(size: size) else { return }
            material.diffuse.contents = image
            textureSize = size
        }
        let widthMM = heightMM * aspect
        let centerU = Double(simd_dot(target, right)) * unitsPerScene
        let centerV = Double(simd_dot(target, up)) * unitsPerScene
        let u = (centerU - widthMM / 2).truncatingRemainder(dividingBy: tileMM) / tileMM
        let v = (centerV - heightMM / 2).truncatingRemainder(dividingBy: tileMM) / tileMM
        let planeHeight = lens.usesOrthographicProjection ? extent * 2 : Double(-node.position.z) * tangent * 2
        node.simdScale = SIMD3(Float(planeHeight * aspect), Float(planeHeight), 1)
        var transform = SCNMatrix4MakeScale(widthMM / tileMM, heightMM / tileMM, 1)
        transform.m41 = u
        transform.m42 = v
        material.diffuse.contentsTransform = transform
        if node.isHidden { node.isHidden = false }
    }
}

final class ModelView: SCNView, NSTextFieldDelegate {
    private let controls: PreviewCamera
    private let camera = SCNNode()
    private let paper = ViewportPaper()
    private let isResult: Bool
    private let presentation: Bool
    private lazy var outlineMaterial = SelectionContour.material(device: device ?? MTLCreateSystemDefaultDevice(),
                                                                 isResult: isResult, presentation: presentation)
    private var displayedModel: SCNNode?
    private var measureOverlay: SCNNode?
    private var measureOverlayState: MeasureOverlay?
    private var section: SectionCut?
    private let caps = SectionCaps()
    var emptyMeasurePick: ((SIMD3<Float>) -> Void)?
    var sectionPick: ((SectionPick) -> Void)?
    var constructionPick: ((UUID, Bool) -> Void)?
    var measurePick: ((MeasureHit) -> Void)?
    var measureBrush: (([MeasureHit]) -> Void)?
    var measureRotation: ((CGFloat, Bool) -> Void)?
    var selectMeasurePlane: ((UUID, Bool) -> Void)?
    var measureGizmo: ((MeasureGizmoEvent) -> Void)?
    var cadPointer: ((CADPointerEvent) -> Void)?
    var cadNavigation = false
    var cadHover: ((Int?) -> Void)?
    var cadTrace: ((CADTraceEvent) -> Void)?
    private var lastMeasureBrushPoint: CGPoint?
    private var lastCADTracePoint: CGPoint?
    private var surfaceWire: SCNNode?
    private var cadMiddleStart: CGPoint?
    private var orbitingTrace = false
    private var orbitPivot: SIMD3<Float>?
    private var cadOverlayView: CADOverlayView?
    private var cadOverlay: CADOverlay?
    private var brushCursorPoint: CGPoint?
    private var cadSurface: SCNNode?
    private var cadDragDepth: Float?
    private var dragSketchPoint: Int?
    private var strokingSketch = false
    private var cadTransform: CADVisualTransform?
    private var transformedNodes: [SCNNode] = []
    private weak var cadTransformModel: SCNNode?
    private var measureGizmoDepth: Float?
    private var rotatingMeasure = false
    private var displayedSelection: Set<Int> = []
    private var displayedShowsEdges = false
    private var displayedBodyColors: [Int: BodyColor] = [:]
    private var displayedDeviation: [Int: DeviationSamples] = [:]

    func setMeasureOverlay(_ overlay: MeasureOverlay?) {
        guard overlay != measureOverlayState else { return }
        measureOverlayState = overlay
        measureOverlay?.removeFromParentNode()
        measureOverlay = overlay.map(MeasureDrawing.draw)
        if let measureOverlay {
            scene?.rootNode.addChildNode(measureOverlay)
            positionMeasureGizmo()
        }
    }
    private var selectedPart: Int?
    private weak var selectedNode: SCNNode?
    private var editedPart: Int?
    private var currentName = ""
    private var dragStart: CGPoint?
    private var dragExtendsSelection = false
    private let marquee = SelectionMarquee()
    private let probe = DeviationProbe()
    private var pointerTracking: NSTrackingArea?
    private var planeMove: ((SIMD2<Double>, Bool) -> Void)?
    private var planeMoveOrigin: CGPoint?
    private var sceneUnitsPerPoint = 0.0
    private var canProbe = false
    private let nameField = NSTextField(string: "")
    var selectPart: (Set<Int>, Bool, Bool) -> Void = { _, _, _ in }
    var renamePart: (Int, String) -> Void = { _, _ in }

    init(controls: PreviewCamera, isResult: Bool, presentation: Bool = false) {
        self.controls = controls
        self.isResult = isResult
        self.presentation = presentation
        super.init(frame: .zero, options: nil)
        let scene = SCNScene()
        self.scene = scene
        backgroundColor = DraftingPaper.background
        if presentation { preferredFramesPerSecond = 60 }
        antialiasingMode = .multisampling4X
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 35
        camera.camera?.projectionDirection = .vertical
        camera.camera?.zNear = 0.01
        camera.camera?.zFar = 100
        camera.addChildNode(paper.node)
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(caps.node)
        pointOfView = camera

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 450
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 950
        key.eulerAngles = SCNVector3(-0.45, 0.55, 0)
        camera.addChildNode(key)

        let accent: NSColor = presentation ? PresentationStyle.accentColor
            : (isResult ? NSColor(srgbRed: 0.13, green: 0.46, blue: 0.77, alpha: 1) : PresentationStyle.accentColor)
        marquee.color = accent
        marquee.autoresizingMask = [.width, .height]
        addSubview(marquee)
        if isResult {
            probe.autoresizingMask = [.width, .height]
            addSubview(probe)
        }
        nameField.delegate = self
        nameField.font = .systemFont(ofSize: 12, weight: .semibold)
        nameField.textColor = accent
        nameField.backgroundColor = NSColor(white: 0.10, alpha: 0.94)
        nameField.alignment = .center
        nameField.usesSingleLineMode = true
        nameField.cell?.lineBreakMode = .byTruncatingTail
        nameField.focusRingType = .none
        nameField.isBordered = false
        nameField.drawsBackground = true
        nameField.toolTip = ui("Click to rename the part")
        nameField.setAccessibilityLabel(ui("Part Name"))
        nameField.isHidden = true
        addSubview(nameField)
        controls.attach(self)
    }

    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { true }

    func display(_ model: SCNNode?, showEdges: Bool, selection: Set<Int>, name: String?,
                 deviation: [Int: DeviationSamples], bodyColors: [Int: BodyColor] = [:],
                 section nextCut: SectionCut? = nil) {
        let newModel = displayedModel !== model
        let edgesChanged = displayedShowsEdges != showEdges
        let deviationChanged = displayedDeviation.count != deviation.count ||
            !deviation.allSatisfy { displayedDeviation[$0.key] === $0.value }
        let nextName = name ?? ""
        guard newModel || edgesChanged || deviationChanged || section != nextCut ||
                displayedSelection != selection || displayedBodyColors != bodyColors ||
                currentName != nextName else { return }
        displayedSelection = selection
        displayedShowsEdges = showEdges
        displayedBodyColors = bodyColors
        displayedDeviation = deviation
        section = nextCut
        caps.show(nextCut, model: model)
        if newModel || deviation.isEmpty { probe.sample = nil }
        canProbe = !deviation.isEmpty
        if newModel {
            displayedModel?.removeFromParentNode()
            displayedModel = model
            if let model { scene?.rootNode.addChildNode(model) }
        }
        if let model {
            for node in model.childNodes {
                guard let id = node.name.flatMap(Int.init) else { continue }
                if let surface = node as? PreviewSurface {
                    surface.setAppearance(presentation: presentation, color: bodyColors[id])
                    let cut = nextCut.flatMap { $0.applies(to: id) ? $0 : nil }
                    surface.setSection(cut)
                    if isResult { surface.setDeviation(deviation[id]) }
                    let outlined = selection.contains(id) && cut == nil
                    surface.setOutlined(outlined, material: outlined ? outlineMaterial : nil,
                                        color: marquee.color)
                }
            }
            if newModel || edgesChanged {
                model.enumerateChildNodes { node, _ in
                    if node.name == "meshEdges", node.isHidden == showEdges {
                        node.isHidden = !showEdges
                    }
                }
            }
        }
        let single = selection.count == 1 ? selection.first : nil
        if single != selectedPart {
            if nameField.currentEditor() != nil { window?.makeFirstResponder(self) }
            selectedPart = single
        }
        selectedNode = presentation ? nil : single.flatMap { model?.childNode(withName: String($0), recursively: false) }
        currentName = nextName
        if nameField.currentEditor() == nil, nameField.stringValue != currentName {
            nameField.stringValue = currentName
        }
        placeName()
    }

    func clearSection() {
        guard section != nil else { return }
        caps.show(nil, model: nil)
        for case let body as PreviewSurface in displayedModel?.childNodes ?? [] { body.setSection(nil) }
        section = nil
    }

    func setPaperFrame(_ frame: PreviewMesh.Frame?) {
        let units = frame.map { Double($0.diameter) * 0.5 } ?? 10
        guard units.isFinite, units > 0, paper.unitsPerScene != units else { return }
        paper.unitsPerScene = units
        updatePaper()
    }

    private func updatePaper() {
        guard controls.showsPaperGrid else {
            if !paper.node.isHidden { paper.node.isHidden = true }
            return
        }
        guard let lens = camera.camera else { return }
        let state = controls.state
        paper.update(bounds: bounds, lens: lens, target: state.target, distance: state.distance,
                     right: controls.right, up: controls.up)
    }

    func updateCamera(position: SIMD3<Float>, orientation: simd_quatf) {
        probe.sample = nil
        camera.simdPosition = position
        camera.simdOrientation = orientation
        if let lens = camera.camera {
            lens.usesOrthographicProjection = controls.orthographic
            lens.orthographicScale = Double(controls.state.distance) * tan(lens.fieldOfView * .pi / 360)
        }
        updatePaper()
        positionMeasureGizmo()
        positionCADOverlay()
        placeName()
    }

    override func layout() {
        super.layout()
        marquee.frame = bounds
        probe.frame = bounds
        updatePaper()
        positionMeasureGizmo()
        positionCADOverlay()
        placeName()
    }

    func setCADOverlay(_ overlay: CADOverlay?) {
        if cadTransform != overlay?.transform || cadTransformModel !== displayedModel && cadTransform != nil {
            for node in transformedNodes { node.simdTransform = matrix_identity_float4x4 }
            transformedNodes.removeAll()
            cadTransform = overlay?.transform
            cadTransformModel = displayedModel
            if let transform = cadTransform {
                transformedNodes = transform.ids.compactMap {
                    displayedModel?.childNode(withName: String($0), recursively: false)
                }
                for node in transformedNodes { node.simdTransform = transform.matrix }
            }
        }
        guard cadOverlay != overlay else { return }
        if cadOverlay?.surfaceTraces != overlay?.surfaceTraces {
            surfaceWire?.removeFromParentNode()
            surfaceWire = overlay.flatMap {
                CADDisplay.makeWire($0.surfaceTraces, color: .systemOrange, name: "surfaceTrace")
            }
            if let surfaceWire { scene?.rootNode.addChildNode(surfaceWire) }
        }
        if cadOverlay?.surfaces != overlay?.surfaces {
            cadSurface?.removeFromParentNode()
            cadSurface = nil
            if let surfaces = overlay?.surfaces, !surfaces.isEmpty {
                let root = SCNNode()
                let colors: [NSColor] = [PresentationStyle.accentColor, .systemOrange, .systemPurple, .systemMint]
                for (index, surface) in surfaces.enumerated() {
                    root.addChildNode(makeCADPreview(surface, color: colors[index % colors.count]))
                }
                cadSurface = root
                scene?.rootNode.addChildNode(root)
            }
        }
        if overlay?.brush == nil {
            brushCursorPoint = nil
        } else if cadOverlay?.brush == nil, let window, window.isKeyWindow {
            brushCursorPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        }
        cadOverlay = overlay
        if overlay == nil {
            cadOverlayView?.removeFromSuperview()
            cadOverlayView = nil
        } else if cadOverlayView == nil {
            let layer = CADOverlayView(frame: bounds)
            layer.autoresizingMask = [.width, .height]
            addSubview(layer)
            cadOverlayView = layer
        }
        if cadPointer == nil { cadDragDepth = nil }
        positionCADOverlay()
    }

    private func makeCADPreview(_ surface: CADOverlay.Surface, color: NSColor) -> SCNNode {
        let points = PreviewSurface.source(surface.points, as: .vertex)
        let normals = PreviewMesh.normals(surface.points, surface.triangles)
        let geometry = SCNGeometry(sources: [points, normals],
                                   elements: [SCNGeometryElement(indices: surface.triangles, primitiveType: .triangles)])
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.diffuse.contents = color
        material.transparency = surface.shaded ? 0.94 : 0.40
        material.isDoubleSided = true
        material.writesToDepthBuffer = surface.shaded
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.categoryBitMask = 2
        node.renderingOrder = 4
        return node
    }

    private func positionCADOverlay() {
        guard let overlay = cadOverlay, let canvas = cadOverlayView else { return }
        let accent = PresentationStyle.accentColor
        var paths: [CADOverlayView.DrawnPath] = []
        var badges: [CADOverlayView.Badge] = []
        for grid in overlay.grids {
            let color: NSColor = grid.active ? .systemTeal : .systemBlue
            let projectedOrigin = project(grid.origin)
            if overlay.gridBadges, let projectedOrigin { badges.append(.init(id: grid.id, name: grid.name, point: projectedOrigin, color: color)) }
            let gridTarget = controls.state.target - grid.origin
            let radius = grid.active ? min(grid.radius, max(grid.step * 6, controls.state.distance * 0.45)) : grid.radius
            let scale = grid.step
            guard scale.isFinite, scale > 0, radius > 0 else { continue }
            let strideSize = max(1, ceil(radius / scale / 90))
            let spacing = scale * strideSize
            let count = Int(min(90, ceil(radius / spacing)))
            let extent = Float(count) * spacing
            let uShift = grid.active ? (simd_dot(gridTarget, grid.right) / spacing).rounded() * spacing : 0
            let vShift = grid.active ? (simd_dot(gridTarget, grid.up) / spacing).rounded() * spacing : 0
            let gridCenter = grid.origin + grid.right * uShift + grid.up * vShift
            for line in -count...count {
                let offset = Float(line) * spacing
                for (u, v, shift) in [(grid.right, grid.up, uShift), (grid.up, grid.right, vShift)] {
                    let axis = abs(offset + shift) < spacing * 0.1
                    let alpha: CGFloat = grid.active ? (axis ? 0.62 : 0.30) : (axis ? 0.44 : 0.18)
                    let start = gridCenter + u * offset
                    if let endpoints = clipProjectedLine(start - v * extent, start + v * extent) {
                        paths.append(.init(points: endpoints, ink: color.withAlphaComponent(alpha), width: axis ? 1.2 : 0.7))
                    }
                }
            }
        }
        paths += overlay.paths.compactMap { item in
            let points = item.points.compactMap(project)
            guard points.count == item.points.count else { return nil }
            let ink = item.cutLine ? NSColor.systemRed : (item.reference ? NSColor.systemTeal : accent)
            if let id = item.ctID, let label = item.ctLabel, points.count == 2 {
                let mid = CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
                badges.append(.init(id: id, name: label, point: mid, isMeasurement: true,
                                     color: item.reference ? .systemTeal : .systemYellow))
            }
            return .init(points: points, ink: ink.withAlphaComponent(item.muted ? 0.52 : 0.95),
                         width: item.muted ? 1.1 : 1.9, closed: item.closed, fill: item.fill)
        }
        if let gizmo = overlay.gizmo, let lens = camera.camera, let origin = project(gizmo.center) {
            let depth = Double(simd_dot(camera.simdPosition - gizmo.center, controls.towardViewer))
            let extent = controls.orthographic ? lens.orthographicScale : depth * tan(lens.fieldOfView * .pi / 360)
            let scale = Float(2 * extent / Double(max(bounds.height, 1)))
            for handle in gizmo.handles {
                let axis = gizmo.direction(handle)
                let color = handle.color.withAlphaComponent(gizmo.active == nil || gizmo.active == handle ? 0.97 : 0.65)
                if handle.rotates {
                    let up: SIMD3<Float> = abs(axis.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)
                    let u = simd_normalize(simd_cross(up, axis))
                    let v = simd_cross(axis, u)
                    let points = (0...64).compactMap { step -> CGPoint? in
                        let theta = Float(step) * .pi / 32
                        return project(gizmo.center + (u * cos(theta) + v * sin(theta)) * (scale * 53))
                    }
                    if points.count == 65 {
                        paths.append(.init(points: points, ink: color, width: gizmo.active == handle ? 3 : 2, handle: handle))
                    }
                } else if let end = project(gizmo.center + axis * (scale * 83)) {
                    let delta = SIMD2(Double(end.x - origin.x), Double(end.y - origin.y))
                    let span = simd_length(delta)
                    let u = span < 15 ? SIMD2<Double>(0, 1) : delta / span
                    let v = SIMD2(-u.y, u.x)
                    let base = SIMD2(Double(origin.x), Double(origin.y))
                    let tip = base + u * max(38, span)
                    func point(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x, y: p.y) }
                    let start = base + u * (span < 15 ? 16 : 11)
                    paths.append(.init(points: [point(start), point(tip)], ink: color, width: 2.6, handle: handle))
                    paths.append(.init(points: [point(tip - u * 10 + v * 5), point(tip), point(tip - u * 10 - v * 5)],
                                       ink: color, width: 2.3))
                }
            }
        }
        canvas.paths = paths
        canvas.paint = overlay.paint.compactMap { stroke in
            guard let anchor = stroke.points.first, let first = project(anchor),
                  let edge = project(anchor + stroke.radius) else { return nil }
            return CADOverlayView.PaintedPath(points: stroke.points.compactMap(project),
                                             radius: hypot(edge.x - first.x, edge.y - first.y), erase: stroke.erase)
        }
        canvas.badges = badges
        canvas.marks = overlay.marks.compactMap(project)
        canvas.needsDisplay = true
        positionBrushCursor()
    }

    private func moveBrushCursor(to point: CGPoint?) {
        guard cadOverlay?.brush != nil else { return }
        brushCursorPoint = point
        positionBrushCursor()
    }

    private func positionBrushCursor() {
        guard let canvas = cadOverlayView else { return }
        guard let brush = cadOverlay?.brush, !brush.orbitOnly, let point = brushCursorPoint, bounds.contains(point),
              let target = traceHit(at: point)?.position,
              let center = project(target), let edge = project(target + controls.right * brush.radius) else {
            canvas.setBrushCursor(center: nil)
            return
        }
        canvas.setBrushCursor(center: point, radius: hypot(edge.x - center.x, edge.y - center.y), erasing: brush.erasing)
    }

    private func clipProjectedLine(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> [CGPoint]? {
        guard let lens = camera.camera else { return nil }
        let da = simd_dot(camera.simdPosition - a, controls.towardViewer)
        let db = simd_dot(camera.simdPosition - b, controls.towardViewer)
        let nearest = Float(lens.zNear * 1.5)
        guard max(da, db) >= nearest else { return nil }
        let first = da < nearest ? a + (b - a) * ((nearest - da) / (db - da)) : a
        let second = db < nearest ? b + (a - b) * ((nearest - db) / (da - db)) : b
        guard let p = project(first), let q = project(second) else { return nil }
        return [p, q]
    }

    private func positionMeasureGizmo() {
        guard let lens = camera.camera, bounds.height > 0,
              let gizmo = measureOverlay?.childNode(withName: MeasureDrawing.gizmoName, recursively: false) else { return }
        let offset = camera.simdOrientation.inverse.act(gizmo.simdPosition - camera.simdPosition)
        let depth = Double(-offset.z)
        gizmo.isHidden = depth <= lens.zNear || depth >= lens.zFar
        guard !gizmo.isHidden else { return }
        let unitsPerPoint = 2 * depth * tan(lens.fieldOfView * .pi / 360) / Double(bounds.height)
        gizmo.simdScale = SIMD3(repeating: Float(unitsPerPoint * 51))
        gizmo.childNode(withName: MeasureDrawing.viewRingName, recursively: false)?.simdOrientation = camera.simdOrientation
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard isResult || presentation else { return }
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking)
        pointerTracking = tracking
    }

    func setPlaneMove(_ action: ((SIMD2<Double>, Bool) -> Void)?, center: SIMD3<Float>?) {
        if planeMove == nil, action != nil, let center, let lens = camera.camera {
            if let window {
                let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                planeMoveOrigin = bounds.contains(point) ? point : nil
            }
            let depth = max(lens.zNear, Double(simd_dot(camera.simdPosition - center, controls.towardViewer)))
            sceneUnitsPerPoint = 2 * depth * tan(lens.fieldOfView * .pi / 360) / Double(max(bounds.height, 1))
        } else if action == nil {
            planeMoveOrigin = nil
        }
        planeMove = action
    }

    private func movePlane(at point: CGPoint, finished: Bool) {
        let origin = planeMoveOrigin ?? point
        planeMoveOrigin = origin
        let offset = SIMD2(Double(point.x - origin.x), Double(point.y - origin.y))
        planeMove?(offset * sceneUnitsPerPoint, finished)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if cadOverlay?.brush != nil {
            moveBrushCursor(to: point)
            return
        }
        if let plane = cadOverlay?.sketchPlaneCenter {
            cadPointer?(.sketchMove(sketchPointer(at: point, plane: plane)))
            return
        }
        if let cadHover {
            cadHover(measurementHit(at: point, category: 1)?.node.name.flatMap(Int.init))
            return
        }
        if planeMove != nil {
            movePlane(at: point, finished: false)
            return
        }
        guard canProbe else { return }
        let hit = hitTest(point, options: [.categoryBitMask: 1, .ignoreHiddenNodes: true,
                                          .searchMode: SCNHitTestSearchMode.closest.rawValue]).first
        guard let hit, (hit.node as? PreviewSurface)?.showsDeviation == true else {
            probe.sample = nil
            return
        }
        let uv = hit.textureCoordinates(withMappingChannel: 0)
        probe.sample = (point, max(0, Float(uv.x)) * DeviationScale.tolerance)
    }

    override func mouseEntered(with event: NSEvent) {
        moveBrushCursor(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        probe.sample = nil
        cadHover?(nil)
        moveBrushCursor(to: nil)
    }

    private func placeName() {
        var outline = CGRect.zero
        if let selectedNode, let projected = screenBounds(boxCorners(selectedNode)), projected.intersects(bounds) {
            let width = max(84, projected.width + 14)
            let labelY = min(bounds.maxY - 28, projected.maxY + 3)
            outline = CGRect(x: projected.midX - width / 2, y: labelY,
                             width: width, height: 22).intersection(bounds.insetBy(dx: 7, dy: 7))
        }
        nameField.isHidden = outline.isNull || outline.width < 35 || outline.height < 19
        if !nameField.isHidden {
            let width = min(outline.width, max(72, ceil(nameField.intrinsicContentSize.width) + 16))
            nameField.frame = CGRect(x: outline.midX - width / 2, y: outline.minY, width: width, height: 19)
        }
    }

    private func boxCorners(_ node: SCNNode) -> [CGPoint] {
        let (lo, hi) = node.boundingBox
        return [lo.x, hi.x].flatMap { x in
            [lo.y, hi.y].flatMap { y in
                [lo.z, hi.z].compactMap { z in self.project(SIMD3(Float(x), Float(y), Float(z))) }
            }
        }
    }

    private func screenBounds(_ points: [CGPoint]) -> CGRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x)
            minY = min(minY, p.y)
            maxX = max(maxX, p.x)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func project(_ point: SIMD3<Float>) -> CGPoint? {
        guard let lens = camera.camera else { return nil }
        let local = camera.simdOrientation.inverse.act(point - camera.simdPosition)
        let distance = CGFloat(-local.z)
        guard distance > lens.zNear, distance < lens.zFar else { return nil }
        // Use the updated camera immediately, before SceneKit renders the next frame.
        let extent = controls.orthographic ? lens.orthographicScale : tan(lens.fieldOfView * .pi / 360) * distance
        let scale = bounds.height / (2 * extent)
        return CGPoint(x: bounds.midX + CGFloat(local.x) * scale, y: bounds.midY + CGFloat(local.y) * scale)
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        probe.sample = nil
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        if planeMove != nil {
            dragStart = nil
            movePlane(at: location, finished: true)
            return
        }
        dragStart = location
        if measureBrush != nil {
            lastMeasureBrushPoint = location
            measureBrush?(measureBrushHits(at: location))
            return
        }
        if let cadTrace {
            orbitingTrace = event.modifierFlags.contains(.option) || cadOverlay?.brush?.orbitOnly == true
            if orbitingTrace {
                orbitPivot = traceHit(at: location)?.position ?? controls.state.target
                moveBrushCursor(to: nil)
                return
            }
            moveBrushCursor(to: location)
            lastCADTracePoint = location
            cadTrace(.begin(traceHit(at: location)))
            return
        }
        if let cadPointer, let gizmo = cadOverlay?.gizmo, let (handle, tangent) = cadOverlayView?.handle(at: location) {
            let p = gizmo.center
            let depth = Float(projectPoint(SCNVector3(p.x, p.y, p.z)).z)
            cadDragDepth = depth
            cadPointer(.begin(CADPress(handle: handle, center: SIMD3<Double>(p),
                axis: SIMD3<Double>(gizmo.direction(handle)), tangent: tangent,
                pointer: measurePointer(at: location, depth: depth))))
            return
        }
        if cadOverlay?.sketchPlaneCenter != nil {
            if let view = cadOverlayView, let point = view.mark(at: location),
               point != view.marks.indices.last || event.modifierFlags.contains(.option) {
                dragSketchPoint = point
            } else {
                dragSketchPoint = nil
            }
            strokingSketch = false
            return
        }
        rotatingMeasure = measureRotation != nil
        dragExtendsSelection = event.modifierFlags.contains(.shift)
        if !rotatingMeasure, let measureGizmo,
           let hit = visiblePlaneHit(at: location, category: MeasureHandle.category),
           let name = hit.node.name, let handle = MeasureHandle(rawValue: name) {
            let depth = Float(projectPoint(hit.worldCoordinates).z)
            measureGizmoDepth = depth
            measureGizmo(.begin(handle, measurePointer(at: location, depth: depth), fine: dragExtendsSelection))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let end = convert(event.locationInWindow, from: nil)
        if measureBrush != nil {
            updateMeasureBrush(to: end)
            return
        }
        if orbitingTrace {
            controls.rotate(dx: Float(event.deltaX), dy: Float(event.deltaY), around: orbitPivot)
            return
        }
        if cadTrace != nil {
            moveBrushCursor(to: end)
            updateCADTrace(to: end)
            return
        }
        if let depth = cadDragDepth {
            cadPointer?(.change(measurePointer(at: end, depth: depth)))
            return
        }
        if let plane = cadOverlay?.sketchPlaneCenter {
            guard strokingSketch || hypot(end.x - start.x, end.y - start.y) >= 4 else { return }
            if let index = dragSketchPoint {
                cadPointer?(.sketchPoint(index, sketchPointer(at: end, plane: plane)))
            } else {
                if !strokingSketch { cadPointer?(.sketchStroke(sketchPointer(at: start, plane: plane), finishing: false)) }
                cadPointer?(.sketchStroke(sketchPointer(at: end, plane: plane), finishing: false))
            }
            strokingSketch = true
            return
        }
        if let depth = measureGizmoDepth {
            measureGizmo?(.change(measurePointer(at: end, depth: depth)))
            return
        }
        if rotatingMeasure {
            measureRotation?(end.x - start.x, false)
            return
        }
        guard measurePick == nil else { return }
        let rectangle = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                               width: abs(start.x - end.x), height: abs(start.y - end.y))
        marquee.rectangle = max(rectangle.width, rectangle.height) >= 4 ? rectangle.intersection(bounds) : .zero
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        dragStart = nil
        let location = convert(event.locationInWindow, from: nil)
        if measureBrush != nil {
            updateMeasureBrush(to: location)
            lastMeasureBrushPoint = nil
            return
        }
        if orbitingTrace {
            orbitingTrace = false
            orbitPivot = nil
            lastCADTracePoint = nil
            moveBrushCursor(to: location)
            return
        }
        if cadTrace != nil {
            moveBrushCursor(to: location)
            updateCADTrace(to: location)
            lastCADTracePoint = nil
            return
        }
        if let depth = cadDragDepth {
            cadDragDepth = nil
            cadPointer?(.end(measurePointer(at: location, depth: depth)))
            return
        }
        if hypot(location.x - start.x, location.y - start.y) < 4, let id = cadOverlayView?.plane(at: location) {
            cadPointer?(.activatePlane(id))
            return
        }
        if let plane = cadOverlay?.sketchPlaneCenter {
            let pointer = sketchPointer(at: location, plane: plane)
            if strokingSketch {
                if let index = dragSketchPoint { cadPointer?(.sketchPoint(index, pointer)) }
                else { cadPointer?(.sketchStroke(pointer, finishing: true)) }
            } else if hypot(location.x - start.x, location.y - start.y) < 5 {
                cadPointer?(.sketchClick(pointer, double: event.clickCount > 1))
            }
            dragSketchPoint = nil
            strokingSketch = false
            return
        }
        if let depth = measureGizmoDepth {
            measureGizmoDepth = nil
            measureGizmo?(.end(measurePointer(at: location, depth: depth)))
            return
        }
        if rotatingMeasure {
            rotatingMeasure = false
            measureRotation?(convert(event.locationInWindow, from: nil).x - start.x, true)
            return
        }
        if !marquee.rectangle.isEmpty {
            let rectangle = marquee.rectangle
            marquee.rectangle = .zero
            let selected = displayedModel?.childNodes.compactMap { node -> Int? in
                guard let body = node as? PreviewSurface, !body.isHidden, intersects(body, rectangle) else { return nil }
                return body.name.flatMap(Int.init)
            } ?? []
            selectPart(Set(selected), dragExtendsSelection, false)
            return
        }
        if hypot(location.x - start.x, location.y - start.y) < 4 {
            if let sectionPick, let cut = section {
                pickSection(at: location, cut: cut, action: sectionPick)
                return
            }
            if let constructionPick, let hit = measurementHit(at: location, category: MeasureDrawing.constructionCategory),
               let id = hit.node.name.flatMap(UUID.init(uuidString:)) {
                constructionPick(id, dragExtendsSelection)
                return
            }
        }
        if measurePick == nil, let selectMeasurePlane,
           let name = visiblePlaneHit(at: location, category: MeasureHandle.planeCategory)?.node.name,
           let id = UUID(uuidString: name) {
            selectMeasurePlane(id, dragExtendsSelection)
            return
        }
        let hit = measurementHit(at: location, category: 1)
        let id = hit?.node.name.flatMap(Int.init)
        if let measurePick {
            guard hypot(location.x - start.x, location.y - start.y) < 4 else { return }
            if let hit, let id {
                var picked = makeMeasureHit(hit, body: id, at: location)
                if dragExtendsSelection {
                    picked.edgeRequested = true
                    picked.pickedEdge = nearestTriangleEdge(picked.triangle, to: location)
                }
                measurePick(picked)
            } else if let emptyMeasurePick, let position = locationOnViewPlane(at: location) {
                emptyMeasurePick(position)
            }
            return
        }
        selectPart(id.map { [$0] } ?? [], dragExtendsSelection, dragExtendsSelection)
    }

    private func makeMeasureHit(_ hit: SCNHitTestResult, body id: Int, at location: CGPoint,
                                includeDetails: Bool = true) -> MeasureHit {
        let point = hit.worldCoordinates
        let normal = hit.worldNormal
        var triangle: [SIMD3<Float>] = []
        if let surface = hit.node as? PreviewSurface, hit.faceIndex >= 0 {
            triangle = surface.triangleIndices.withUnsafeBytes { data in
                let indices = data.bindMemory(to: UInt32.self)
                guard hit.faceIndex < indices.count / 3 else { return [] }
                let start = hit.faceIndex * 3
                return surface.positions.data.withUnsafeBytes { positions in
                    let vertices = positions.bindMemory(to: SIMD3<Float>.self)
                    return indices[start..<(start + 3)].compactMap { id in
                        guard Int(id) < vertices.count else { return nil }
                        return surface.simdConvertPosition(vertices[Int(id)], to: nil)
                    }
                }
            }
        }
        let (low, high) = includeDetails ? hit.node.boundingBox : (SCNVector3Zero, SCNVector3Zero)
        return MeasureHit(body: id,
            point: SIMD3(Float(point.x), Float(point.y), Float(point.z)),
            normal: SIMD3(Float(normal.x), Float(normal.y), Float(normal.z)),
            bodySpan: Float(max(high.x - low.x, high.y - low.y, high.z - low.z)),
            faceIndex: hit.faceIndex, triangle: triangle,
            unitsPerPoint: includeDetails
                ? measurePointer(at: location, depth: Float(projectPoint(point).z)).unitsPerPoint : 0)
    }

    private func nearestTriangleEdge(_ triangle: [SIMD3<Float>], to location: CGPoint) -> [SIMD3<Float>]? {
        guard triangle.count == 3 else { return nil }
        let pointer = SIMD2(Double(location.x), Double(location.y))
        var nearest: [SIMD3<Float>]?
        var best = 10.0
        for index in triangle.indices {
            let a = triangle[index], b = triangle[(index + 1) % 3]
            guard let first = project(a), let second = project(b) else { continue }
            let p = SIMD2(Double(first.x), Double(first.y))
            let delta = SIMD2(Double(second.x), Double(second.y)) - p
            let squared = simd_length_squared(delta)
            guard squared > 1 else { continue }
            let t = min(1, max(0, simd_dot(pointer - p, delta) / squared))
            let distance = simd_distance(pointer, p + delta * t)
            if distance < best {
                best = distance
                nearest = [a, b]
            }
        }
        return nearest
    }

    private func updateMeasureBrush(to end: CGPoint) {
        guard let start = lastMeasureBrushPoint else { return }
        let dx = end.x - start.x, dy = end.y - start.y
        let distance = hypot(dx, dy)
        guard distance >= 3 else { return }
        let steps = min(12, max(1, Int(ceil(distance / 7))))
        var hits: [MeasureHit] = []
        for index in 1...steps {
            let t = CGFloat(index) / CGFloat(steps)
            hits += measureBrushHits(at: CGPoint(x: start.x + dx * t, y: start.y + dy * t))
        }
        measureBrush?(hits)
        lastMeasureBrushPoint = end
    }

    private func measureBrushHits(at center: CGPoint) -> [MeasureHit] {
        let offsets: [(CGFloat, CGFloat)] = [(0, 0), (7, 0), (-7, 0), (0, 7), (0, -7),
                                             (5, 5), (-5, 5), (5, -5), (-5, -5)]
        return offsets.compactMap { x, y in
            let location = CGPoint(x: center.x + x, y: center.y + y)
            guard let hit = measurementHit(at: location, category: 1),
                  let id = hit.node.name.flatMap(Int.init) else { return nil }
            return makeMeasureHit(hit, body: id, at: location, includeDetails: false)
        }
    }

    private func pickSection(at location: CGPoint, cut: SectionCut, action: (SectionPick) -> Void) {
        let depth = Float(projectPoint(SCNVector3(cut.center.x, cut.center.y, cut.center.z)).z)
        let ray = measurePointer(at: location, depth: depth)
        let normal = SIMD3<Double>(cut.normal)
        let slope = simd_dot(ray.rayDirection, normal)
        guard abs(slope) > 1e-6 else { return }
        let along = simd_dot(SIMD3<Double>(cut.center) - ray.rayOrigin, normal) / slope
        guard along.isFinite, along >= 0 else { return }
        let point = SIMD3<Float>(ray.rayOrigin + ray.rayDirection * along)
        let position = SIMD2<Double>(cut.inPlane(point))
        guard simd_length_squared(position).isFinite else { return }
        let sampleDepth = Float(projectPoint(SCNVector3(point.x, point.y, point.z)).z)
        let radius = measurePointer(at: location, depth: sampleDepth).unitsPerPoint * 14 / max(0.3, abs(slope))
        action(SectionPick(position: position, cut: cut, paths: caps.paths, pathBodies: caps.pathBodies,
                           generation: caps.generation, snapRadius: radius))
    }

    private func visiblePlaneHit(at location: CGPoint, category: Int) -> SCNHitTestResult? {
        guard let plane = measurementHit(at: location, category: category) else { return nil }
        func depth(_ hit: SCNHitTestResult) -> Float {
            let p = hit.worldCoordinates
            return simd_dot(camera.simdPosition - SIMD3(Float(p.x), Float(p.y), Float(p.z)), controls.towardViewer)
        }
        let planeDepth = depth(plane)
        if let model = measurementHit(at: location, category: 1), depth(model) < planeDepth - 0.00001 { return nil }
        if section != nil,
           let cap = measurementHit(at: location, category: SectionCaps.category), depth(cap) < planeDepth - 0.00001 {
            return nil
        }
        return plane
    }

    private func updateCADTrace(to end: CGPoint) {
        guard let cadTrace, let start = lastCADTracePoint else { return }
        let dx = end.x - start.x, dy = end.y - start.y
        let distance = hypot(dx, dy)
        guard distance >= 3 else { return }
        let steps = min(96, max(1, Int(ceil(distance / 5))))
        for index in 1...steps {
            let fraction = CGFloat(index) / CGFloat(steps)
            let point = CGPoint(x: start.x + dx * fraction, y: start.y + dy * fraction)
            cadTrace(.sample(traceHit(at: point)))
        }
        lastCADTracePoint = end
    }

    private func traceHit(at location: CGPoint) -> CADTraceHit? {
        guard let hit = measurementHit(at: location, category: 1), let id = hit.node.name.flatMap(Int.init) else { return nil }
        let p = hit.worldCoordinates
        let n = hit.worldNormal
        let scale = measurePointer(at: location, depth: Float(projectPoint(p).z)).unitsPerPoint
        return CADTraceHit(body: id, position: SIMD3(Float(p.x), Float(p.y), Float(p.z)),
                           normal: SIMD3(Float(n.x), Float(n.y), Float(n.z)), unitsPerPoint: scale)
    }

    private func measurementHit(at location: CGPoint, category: Int) -> SCNHitTestResult? {
        let cut = category == 1 ? section : nil
        let hits = hitTest(location, options: [.categoryBitMask: category, .ignoreHiddenNodes: true,
                                              .searchMode: (cut == nil ? SCNHitTestSearchMode.closest : .all).rawValue,
                                              .backFaceCulling: false])
        guard let cut else { return hits.first }
        func position(_ hit: SCNHitTestResult) -> SIMD3<Float> {
            let p = hit.worldCoordinates
            return SIMD3(Float(p.x), Float(p.y), Float(p.z))
        }
        return hits.lazy.filter {
            guard let id = $0.node.name.flatMap(Int.init), cut.applies(to: id) else { return true }
            return cut.includes(position($0))
        }.min {
            simd_distance_squared(position($0), camera.simdPosition) < simd_distance_squared(position($1), camera.simdPosition)
        }
    }

    private func locationOnViewPlane(at point: CGPoint) -> SIMD3<Float>? {
        guard let lens = camera.camera, bounds.height > 0 else { return nil }
        let selected = presentation && displayedSelection.count == 1 ? displayedSelection.first : nil
        let reference = selected.flatMap { displayedModel?.childNode(withName: String($0), recursively: false) }.map {
            let (lo, hi) = $0.boundingBox
            return SIMD3(Float(lo.x + hi.x), Float(lo.y + hi.y), Float(lo.z + hi.z)) * 0.5
        } ?? controls.state.target
        let depth = simd_dot(camera.simdPosition - reference, controls.towardViewer)
        guard depth.isFinite, depth > 0.01 else { return nil }
        let half = controls.orthographic ? Float(lens.orthographicScale) : tan(Float(lens.fieldOfView) * .pi / 360) * depth
        let units = 2 * half / Float(bounds.height)
        return camera.simdPosition - controls.towardViewer * depth
            + controls.right * (Float(point.x - bounds.midX) * units)
            + controls.up * (Float(point.y - bounds.midY) * units)
    }

    private func sketchPointer(at point: CGPoint, plane: SIMD3<Float>) -> MeasurePointer {
        let depth = Float(projectPoint(SCNVector3(plane.x, plane.y, plane.z)).z)
        return measurePointer(at: point, depth: depth)
    }

    private func measurePointer(at location: CGPoint, depth: Float) -> MeasurePointer {
        func at(_ y: CGFloat, _ z: Float) -> SIMD3<Double> {
            let point = unprojectPoint(SCNVector3(Float(location.x), Float(y), z))
            return SIMD3(Double(point.x), Double(point.y), Double(point.z))
        }
        let near = at(location.y, 0), far = at(location.y, 1)
        return MeasurePointer(position: SIMD2(Double(location.x), Double(location.y)), rayOrigin: near,
                              rayDirection: simd_normalize(far - near),
                              unitsPerPoint: simd_distance(at(location.y, depth), at(location.y + 1, depth)))
    }

    private func intersects(_ body: PreviewSurface, _ rectangle: CGRect) -> Bool {
        let corners = boxCorners(body)
        if corners.count == 8, let projected = screenBounds(corners) {
            if !rectangle.intersects(projected) { return false }
            if rectangle.contains(projected) { return true }
        }
        let points = body.positions.data.withUnsafeBytes { data in
            data.bindMemory(to: SIMD3<Float>.self).map { project($0) }
        }
        return body.triangleIndices.withUnsafeBytes { data in
            let ids = data.bindMemory(to: UInt32.self)
            for i in stride(from: 0, to: ids.count, by: 3) {
                guard let a = points[Int(ids[i])], let b = points[Int(ids[i + 1])],
                      let c = points[Int(ids[i + 2])] else { continue }
                if triangleIntersects(a, b, c, rectangle) { return true }
            }
            return false
        }
    }

    private func triangleIntersects(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ r: CGRect) -> Bool {
        guard max(a.x, b.x, c.x) >= r.minX, min(a.x, b.x, c.x) <= r.maxX,
              max(a.y, b.y, c.y) >= r.minY, min(a.y, b.y, c.y) <= r.maxY else { return false }
        func side(_ from: CGPoint, _ to: CGPoint, _ p: CGPoint) -> CGFloat {
            (to.x - from.x) * (p.y - from.y) - (to.y - from.y) * (p.x - from.x)
        }
        let sign: CGFloat = side(a, b, c) < 0 ? -1 : 1
        for (u, v) in [(a, b), (b, c), (c, a)] {
            let x = (u.y - v.y) * sign > 0 ? r.maxX : r.minX
            let y = (v.x - u.x) * sign > 0 ? r.maxY : r.minY
            if side(u, v, CGPoint(x: x, y: y)) * sign < 0 { return false }
        }
        return true
    }

    func controlTextDidBeginEditing(_ notification: Notification) { editedPart = selectedPart }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let editedPart else { return }
        self.editedPart = nil
        let text = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        nameField.stringValue = text.isEmpty ? currentName : text
        renamePart(editedPart, nameField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        return window?.makeFirstResponder(self) ?? false
    }

    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {
        guard cadNavigation, event.buttonNumber == 2 else { return }
        cadMiddleStart = event.locationInWindow
        let point = convert(event.locationInWindow, from: nil)
        orbitPivot = measurementHit(at: point, category: 1).map { hit in
            let p = hit.worldCoordinates
            return SIMD3(Float(p.x), Float(p.y), Float(p.z))
        } ?? locationOnViewPlane(at: point)
    }

    override func otherMouseUp(with event: NSEvent) {
        defer { cadMiddleStart = nil; orbitPivot = nil }
        guard cadNavigation, event.buttonNumber == 2, event.modifierFlags.contains(.option),
              let start = cadMiddleStart else { return }
        if hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4 {
            controls.snapOrbit(around: orbitPivot)
        } else if let orbitPivot {
            controls.center(on: orbitPivot)
        }
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard planeMove == nil else { return }
        if cadNavigation { pan(dx: Float(event.deltaX), dy: Float(event.deltaY)) }
        else if NavigationStyle.current == .mtbo { controls.rotate(dx: Float(event.deltaX), dy: Float(event.deltaY)) }
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard planeMove == nil, event.buttonNumber == 2 else { return }
        let dx = Float(event.deltaX), dy = Float(event.deltaY)
        if cadNavigation {
            if event.modifierFlags.contains(.control) { zoom(by: dy * 0.009, event: event) }
            else if event.modifierFlags.contains(.shift) { pan(dx: dx, dy: dy) }
            else { controls.rotate(dx: dx, dy: dy, around: orbitPivot) }
        } else if NavigationStyle.current == .mtbo || event.modifierFlags.contains(.shift) {
            pan(dx: dx, dy: dy)
        } else {
            controls.rotate(dx: dx, dy: dy)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard planeMove == nil else { return }
        if NavigationStyle.usesTrackpadNavigation(event) {
            guard event.momentumPhase.isEmpty else { return }
            let dx = Float(event.scrollingDeltaX), dy = -Float(event.scrollingDeltaY)
            guard dx != 0 || dy != 0 else { return }
            if event.modifierFlags.contains(.shift) || cadNavigation && controls.orientationLocked { pan(dx: dx, dy: dy) }
            else { controls.rotate(dx: dx * 0.65, dy: dy * 0.65) }
        } else {
            let sensitivity: Float = event.hasPreciseScrollingDeltas ? 0.009 : 0.07
            zoom(by: -Float(event.scrollingDeltaY) * sensitivity, event: event)
        }
    }

    private func pan(dx: Float, dy: Float) {
        let direction = camera.simdWorldRight * -dx + camera.simdWorldUp * dy
        controls.pan(by: direction, height: bounds.height)
    }

    override func magnify(with event: NSEvent) {
        guard planeMove == nil else { return }
        zoom(by: -Float(event.magnification), event: event)
    }

    private func zoom(by delta: Float, event: NSEvent) {
        if cadNavigation, let anchor = locationOnViewPlane(at: convert(event.locationInWindow, from: nil)) {
            controls.zoom(by: delta, toward: anchor)
        } else {
            controls.zoom(by: delta)
        }
    }
}
