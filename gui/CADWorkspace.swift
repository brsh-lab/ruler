import AppKit
import SceneKit
import SwiftUI
import simd

struct CADBody: Identifiable, Equatable {
    struct Record: Codable, Equatable {
        let id: Int
        var name: String
        let bounds: [Double]
        var hidden = false
        var feature: CADFeature? = nil
        var anatomyID: Int? = nil
        var importRevision: UUID? = nil

        var isValid: Bool {
            id >= 0 && id < Int.max - 1 && bounds.count == 6 && bounds.allSatisfy(\.isFinite)
                && (0..<3).allSatisfy { bounds[$0] <= bounds[$0 + 3] } && feature?.isValid != false
        }
    }

    struct Files: Equatable {
        let step: URL
        let mesh: URL
        let edges: URL

        init(folder: URL, prefix: String = "shape") {
            step = folder.appendingPathComponent(prefix + ".step")
            mesh = folder.appendingPathComponent(prefix + ".obj")
            edges = folder.appendingPathComponent(prefix + ".edges.json")
        }

        var urls: [URL] { [step, mesh, edges] }
    }

    var record: Record
    let files: Files
    var id: Int { record.id }
    var name: String { record.name }
    var hidden: Bool { record.hidden }

    static func bounds<S: Sequence>(of bodies: S) -> (low: SIMD3<Double>, high: SIMD3<Double>)?
        where S.Element == CADBody {
        var lo = SIMD3<Double>(repeating: .infinity)
        var hi = SIMD3<Double>(repeating: -.infinity)
        for body in bodies where body.record.isValid {
            let coordinates = body.record.bounds
            lo = simd_min(lo, SIMD3(coordinates[0], coordinates[1], coordinates[2]))
            hi = simd_max(hi, SIMD3(coordinates[3], coordinates[4], coordinates[5]))
        }
        return lo.x.isFinite ? (lo, hi) : nil
    }
}

enum CADAxis: String, CaseIterable, Identifiable {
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

enum CADAction: String, Encodable {
    case add = "import", readSTEP, exportModels, split, knife, cutGuide, cutSection, surfaceArch, surfacePatch, rotate, move, subtract, fuse, sleeve, guideSleeve, emboss, chamfer, box, cylinder, trajectoryCylinder, extrude, combineSketches, sectionSolid, paintSolid, buildFeatures, export

    var previewsSolid: Bool { self == .cutGuide || self == .surfaceArch || self == .surfacePatch }
}

struct CADRequest: Encodable {
    struct BrushStroke: Encodable {
        let radius: Double
        let erase: Bool
        let points: [[Double]]
        var normals: [[Double]]? = nil
    }

    struct Input: Encodable {
        let name: String
        let path: String

        let revision: UUID?
        init(_ name: String, _ url: URL, revision: UUID? = nil) {
            self.revision = revision
            self.name = name
            path = url.path
        }
    }

    let action: CADAction
    var inputs: [Input] = []
    var values: [Double] = []
    var name: String? = nil
    var segments: [[[Double]]]? = nil
    var programs: [CADFeature.Program]? = nil
    var outlines: [[[[Double]]]]? = nil
    var surfacePoints: [[[Double]]]? = nil
    var modelTrim: [Double]? = nil
    var previewOnly: Bool = false
    var rawSegments: [[[Double]]]? = nil
    var plannedSleeve: [Double]? = nil
    var roundUpper = true
    var rimLimit = 0.8
    var brush: [BrushStroke]? = nil
    var autoJunction = false
    var autoRim = false
    var anatomyPath: String? = nil
}

struct CADResponse: Decodable {
    struct Body: Decodable {
        let name: String
        let bounds: [Double]
        let volume: Double
        let source: Int?
    }
    struct Failure: Decodable {
        let name: String
        let error: String
    }
    var bodies: [Body]?
    var failures: [Failure]?
    var error: String?
    var detail: String?
    var junctionRadius: Double? = nil
    var contactArea: Double? = nil
    var usedRawOutline: Bool? = nil
    var rimRadii: [Double]? = nil
    var guideDimensions: [Double]? = nil
    var sectionPaths: [[[Double]]]? = nil
}

enum CADIssue: LocalizedError {
    case runtime, cancelled
    case engine(String, String? = nil)

    static func message(_ code: String) -> String {
        switch code {
        case "no_solid": ui("The STEP file has no closed solid.")
        case "invalid": ui("Open Cascade found an invalid solid.")
        case "empty": ui("The operation would leave no solid.")
        case "read": ui("Open Cascade could not read the STEP file.")
        case "write", "export": ui("Open Cascade could not write the STEP file.")
        case "cut_section": ui("Could not load the saved STEP cut boundary.")
        case "guide_outline": ui("The two outlines must enclose a single blank.")
        case "guide_disconnected": ui("The fitting operation produced separate bodies. Adjust the outlines.")
        case "guide_edge": ui("The blank must meet the saved cut plane.")
        case "cutGuide": ui("Could not build the guide from the current outlines.")
        case "arch_points": ui("Space the points out and pick them in order on one side of the solid.")
        case "arch_fit": ui("The fit did not leave one arch. Try narrower dimensions or different points.")
        case "patch_fit", "surfacePatch": ui("Could not fit the entire selected outline. Your selection is saved.")
        case "surfaceArch": ui("Could not build an arch from these points.")
        case "knife_path": ui("Draw an open cut line with at least two distinct points.")
        case "knife_no_split": ui("The line did not split the selected bodies. Move it through a body or extend it beyond the outline.")
        case "no_split": ui("Move the plane so that it crosses the interior of the body.")
        case "split": ui("Open Cascade could not split the body into valid solids.")
        case "no_cut": ui("The cutter removes no material from the target.")
        case "subtract", "boolean": ui("Open Cascade could not complete the subtraction.")
        case "fuse": ui("Open Cascade could not unite the two bodies.")
        case "fuse_disconnected": ui("Unite requires overlapping bodies or bodies that share a face.")
        case "outline_contact": ui("Could not fit the entire selected outline. Your selection is saved.")
        case "mark_name": ui("Use a short body name such as L1 or T12.")
        case "mark_space", "emboss": ui("No supported outer area for the label. Check the source and guide.")
        case "guide_cylinder": ui("Select a solid STEP cylinder with flat ends.")
        case "guide_height": ui("Increase total height to clear the entire guide surface.")
        case "guide_crossing": ui("The axis must cross the guide exactly twice.")
        case "guide_footprint": ui("The sleeve crosses the guide edge. Reduce its diameter or widen the guide.")
        case "upper_fillet": ui("Cannot round the upper rim. Smooth the outline or increase thickness.")
        case "guide_single_base": ui("Select one connected area for the guide.")
        case "guide_fillet": ui("Cannot round this junction. Reduce the radius or use zero.")
        case "sleeve_axis": ui("The screw axis does not cross the selected guide body.")
        case "sleeve_join": ui("The sleeve must overlap and extend the guide body.")
        case "sleeve_trim": ui("The relief body removes or splits the sleeve.")
        case "sleeve_bore": ui("The result must be one solid with an open bore.")
        case "sleeve": ui("Open Cascade could not build the sleeve.")
        case "chamfer": ui("The edge does not support that chamfer. Try a smaller distance or another edge.")
        case "dimensions": ui("Enter valid dimensions.")
        case "loft": ui("The sections could not be joined into a solid. Check the profile positions and matching points.")
        case "profile": ui("Close a profile without crossing its edges.")
        case "extrude": ui("Open Cascade could not extrude this profile.")
        case "sketch_overlap": ui("The contours have no common volume. Adjust the contours or the depth.")
        case "section_face", "sectionSolid": ui("This cut has no area that can be extruded.")
        case "paint_collision": ui("The sleeve intersects the anatomy. Check the axis and footprint.")
        case "paint_contact": ui("Could not build a guide with reliable contact. Your selection is saved.")
        case "paint_empty": ui("Nothing remains after erasing. Add a stroke or undo.")
        case "paint_fit", "paintSolid": ui("Could not build a solid from the selected area. Your selection is saved.")
        case "mesh": ui("Could not create a preview of the STEP solid.")
        default: ui("The CAD operation failed.")
        }
    }

    var errorDescription: String? {
        switch self {
        case .cancelled: ui("CAD operation cancelled.")
        case .runtime: ui("CAD requires a Python interpreter with the Open Cascade OCP package.")
        case .engine(let code, let detail):
            [Self.message(code), detail?.split(separator: "\n").first.map(String.init)]
                .compactMap { $0 }.joined(separator: " ")
        }
    }
}

enum CADWorker {
    static let runtimePreference = "cadPythonInterpreter"
    private static let path = Bundle.main.resourceURL?.appendingPathComponent("engine/cad-python-path")
    private static let tool = Bundle.main.resourceURL?.appendingPathComponent("engine/tools/cad_workspace.py")
    private static var bundledPython: URL? {
        guard let python = Bundle.main.resourceURL?.appendingPathComponent("engine/python/bin/python3"),
              FileManager.default.isExecutableFile(atPath: python.path) else { return nil }
        return python
    }
    static var applicationPython: URL { bundledPython ?? URL(fileURLWithPath: "/usr/bin/python3") }

    final class Session: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func launch(_ process: Process) throws {
            try lock.withLock {
                if cancelled { throw CADIssue.cancelled }
                try process.run()
                self.process = process
            }
        }

        func finished() throws {
            try lock.withLock {
                process = nil
                if cancelled { throw CADIssue.cancelled }
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                if let process, process.isRunning { process.terminate() }
            }
        }
    }

    static func run(_ request: CADRequest, directory: URL, session: Session) throws -> CADResponse {
        guard let tool else { throw CADIssue.runtime }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("request.json")
        try JSONEncoder().encode(request).write(to: file)
        let log = directory.appendingPathComponent("worker.log")
        let response = directory.appendingPathComponent("response.json")
        let configured = UserDefaults.standard.string(forKey: runtimePreference)
        let localBuild = path.flatMap { try? String(contentsOf: $0, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) }
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let searchPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }.map { "\($0)/python3" }
        let candidates = [configured, ProcessInfo.processInfo.environment["MTBO_CAD_PYTHON"], bundledPython?.path,
                          localBuild, support?.appendingPathComponent("BRSH Ruler/CAD/bin/python3").path,
                          support?.appendingPathComponent("MtBO/CAD/bin/python3").path]
            .compactMap { $0 } + ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"] + searchPath

        var tried = Set<String>()
        for python in candidates where tried.insert(python).inserted && manager.isExecutableFile(atPath: python) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = ["-I", "-B", tool.path, file.path]
            process.qualityOfService = .utility
            try Data().write(to: log)
            let output = try FileHandle(forWritingTo: log)
            defer { try? output.close() }
            process.standardOutput = output
            process.standardError = output
            do { try session.launch(process) }
            catch CADIssue.cancelled { throw CADIssue.cancelled }
            catch { continue }
            process.waitUntilExit()
            try session.finished()
            if process.terminationStatus == 0, let data = try? Data(contentsOf: response) {
                let result = try JSONDecoder().decode(CADResponse.self, from: data)
                if let error = result.error { throw CADIssue.engine(error, result.detail) }
                return result
            }
            let message = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            if !message.contains("No module named 'OCP'") {
                throw CADIssue.engine(request.action.rawValue, message.split(separator: "\n").last.map(String.init))
            }
        }
        throw CADIssue.runtime
    }
}

struct CADKnifePreview: Equatable {
    let sources: [CADBody]
    let pieces: [CADBody]
    let folder: URL
    let plane: CADCutPlane?

    var sourceIDs: Set<Int> { Set(sources.map(\.id)) }
}

@MainActor
final class CADWorkspace: ObservableObject {
    @Published private(set) var bodies: [CADBody] = []
    @Published private(set) var construction = CADConstruction()
    @Published private(set) var busy = false
    @Published private(set) var status: String?
    @Published private(set) var needsRuntime = false
    @Published private(set) var initialized = false
    @Published private(set) var knifePreview: CADKnifePreview?
    @Published private(set) var cuts: [CADRecordedCut] = []
    @Published private(set) var modelPreview: [CADBody]?
    @Published private(set) var junctionRadius: Double?
    @Published private(set) var contactArea: Double?
    @Published private(set) var rimRadii: [Double]?
    @Published private(set) var guideDimensions: [Double]?
    private var modelPreviewSources: [CADBody] = []

    let camera = PreviewCamera(presentation: true)
    var didEdit: (() -> Void)?
    private var history: [(bodies: [CADBody], construction: CADConstruction, cuts: [CADRecordedCut])] = []
    private var nextID = 0
    private var directory: URL?
    private var batches = Set<URL>()
    private var session: CADWorker.Session?

    func configure(directory: URL) {
        self.directory = directory
    }

    func restore(_ restored: [CADBody]?, construction: CADConstruction? = nil, cuts: [CADRecordedCut] = []) {
        discardKnifePreview()
        discardModelPreview()
        self.cuts = cuts
        self.construction = construction ?? CADConstruction()
        initialized = restored != nil
        bodies = restored ?? []
        nextID = ((bodies.map(\.id) + cuts.map { $0.source.id }).max() ?? -1) + 1
        history.removeAll()
        status = nil
    }

    func toggleVisibility(_ id: Int) {
        guard !busy, let index = bodies.firstIndex(where: { $0.id == id }) else { return }
        commit(bodies.enumerated().map { item in
            var body = item.element
            if item.offset == index { body.record.hidden.toggle() }
            return body
        })
    }

    func showAll() {
        guard !busy, bodies.contains(where: \.hidden) else { return }
        commit(bodies.map { item in
            var body = item
            body.record.hidden = false
            return body
        })
    }

    var canUndo: Bool { !history.isEmpty }

    func remove(_ selection: Set<Int>) -> Bool {
        guard !busy, bodies.contains(where: { selection.contains($0.id) }) else { return false }
        discardKnifePreview()
        discardModelPreview()
        let kept = bodies.filter { !selection.contains($0.id) }
        status = ui("Removed %ld · ⌘Z to undo", bodies.count - kept.count)
        commit(kept)
        return true
    }

    func undo() -> Bool {
        guard !busy, let previous = history.popLast() else { return false }
        bodies = previous.bodies
        construction = previous.construction
        cuts = previous.cuts
        status = ui("CAD edit undone.")
        cleanBatches()
        didEdit?()
        return true
    }

    func apply(_ request: CADRequest, replacing ids: Set<Int> = [], export destination: URL? = nil,
               features: [CADFeature?] = [], construction: CADConstruction? = nil,
               onComplete: ((Bool) -> Void)? = nil) {
        guard !busy, let directory else { return }
        let cutPlane = CADCutPlane(request: request)
        let planeSource = request.action == .split ? bodies.first(where: { ids.contains($0.id) }) : nil
        let knifeSources: [CADBody]
        let previewsSolid = request.previewOnly || request.action.previewsSolid
        if previewsSolid { discardModelPreview() }
        let previewSources = previewsSolid ? bodies.filter { ids.contains($0.id) } : []
        if request.action == .knife {
            discardKnifePreview()
            knifeSources = request.inputs.compactMap { input in
                bodies.first { $0.files.step.path == input.path }
            }
            guard !knifeSources.isEmpty, knifeSources.count == request.inputs.count,
                  Set(knifeSources.map(\.id)).count == knifeSources.count else { return }
        } else {
            knifeSources = []
        }
        let session = CADWorker.Session()
        self.session = session
        let output = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        busy = true
        needsRuntime = false
        status = ui(request.action == .knife ? "Calculating cut preview…" : "Running CAD operation…")
        Task {
            let result = await Task.detached(priority: .utility) {
                Result {
                    let response: CADResponse
                    do {
                        response = try CADWorker.run(request, directory: output, session: session)
                    } catch CADIssue.engine(let code, let detail) {
                        // A failed native blend or STEP round-trip must not lose the valid blank.
                        guard ["upper_fillet", "invalid", "mesh", "write", "read", request.action.rawValue].contains(code)
                        else { throw CADIssue.engine(code, detail) }
                        var plain = request
                        if request.autoJunction && (request.action == .guideSleeve || request.plannedSleeve != nil) {
                            plain.autoJunction = false
                            if request.action == .guideSleeve { plain.values[3] = 0 }
                            else { plain.plannedSleeve?[3] = 0 }
                        } else if request.roundUpper && [.surfacePatch, .surfaceArch, .paintSolid].contains(request.action) {
                            plain.roundUpper = false
                        } else { throw CADIssue.engine(code, detail) }
                        var fallback = try CADWorker.run(plain, directory: output, session: session)
                        if !plain.roundUpper { fallback.rimRadii = [0] }
                        response = fallback
                    }
                    if let destination {
                        let file = output.appendingPathComponent("export.step")
                        try Data(contentsOf: file, options: .mappedIfSafe).write(to: destination, options: .atomic)
                    }
                    return response
                }
            }.value
            busy = false
            self.session = nil
            var committed = false
            defer {
                if !batches.contains(output), knifePreview?.folder != output,
                   modelPreview?.first?.files.step.deletingLastPathComponent() != output {
                    try? FileManager.default.removeItem(at: output)
                }
                onComplete?(committed)
            }
            switch result {
            case .success(let response):
                if let destination {
                    committed = true
                    status = ui("STEP exported · %@", destination.lastPathComponent)
                    return
                }
                let incoming: [CADBody] = (response.bodies ?? []).enumerated().compactMap { index, item in
                    let feature = features.indices.contains(index) ? features[index] : nil
                    let bone = [.paintSolid, .surfacePatch].contains(request.action)
                        ? bodies.first { $0.files.step.path == request.inputs.first?.path }?.id : nil
                    let revision = item.source.flatMap { request.inputs.indices.contains($0) ? request.inputs[$0].revision : nil }
                    let record = CADBody.Record(id: nextID, name: item.name, bounds: item.bounds, feature: feature, anatomyID: bone, importRevision: revision)
                    guard record.isValid, item.volume.isFinite, item.volume > 0 else { return nil }
                    nextID += 1
                    return CADBody(record: record, files: CADBody.Files(folder: output, prefix: String(index)))
                }
                let failures = response.failures ?? []
                if incoming.isEmpty {
                    status = failures.first.map { "\($0.name) · \(CADIssue.message($0.error))" }
                        ?? CADIssue.message("empty")
                    return
                }
                let orderedReplacement = request.action == .rotate || request.action == .move
                    || request.action == .buildFeatures && !ids.isEmpty
                guard incoming.count == response.bodies?.count, !orderedReplacement || incoming.count == ids.count else {
                    status = CADIssue.message("invalid")
                    return
                }
                if previewsSolid {
                    guard failures.isEmpty else { status = CADIssue.message("invalid"); return }
                    modelPreviewSources = previewSources
                    junctionRadius = response.junctionRadius
                    contactArea = response.contactArea
                    rimRadii = response.rimRadii
                    guideDimensions = response.guideDimensions
                    modelPreview = incoming
                    status = nil
                    committed = true
                    return
                }
                if request.action == .knife {
                    let indices = (response.bodies ?? []).compactMap(\.source)
                    guard indices.count == incoming.count, indices.allSatisfy(knifeSources.indices.contains),
                          failures.isEmpty else {
                        status = CADIssue.message("invalid")
                        return
                    }
                    let cutSources = Set(indices)
                    guard cutSources.allSatisfy({ index in indices.filter { $0 == index }.count >= 2 }) else {
                        status = CADIssue.message("invalid")
                        return
                    }
                    knifePreview = CADKnifePreview(sources: cutSources.sorted().map { knifeSources[$0] },
                                                   pieces: incoming, folder: output, plane: cutPlane)
                    committed = true
                    status = nil
                    return
                }
                batches.insert(output)
                let replacement: [CADBody]
                if orderedReplacement {
                    let byID = Dictionary(uniqueKeysWithValues: zip(bodies.filter { ids.contains($0.id) }, incoming).map {
                        (old, new) in
                        (old.id, CADBody(record: .init(id: old.id, name: old.name, bounds: new.record.bounds,
                                                       hidden: old.hidden, feature: new.record.feature, anatomyID: old.record.anatomyID, importRevision: old.record.importRevision), files: new.files))
                    })
                    replacement = bodies.map { byID[$0.id] ?? $0 }
                } else if let id = ids.first, ids.count == 1, incoming.count == 1, request.action != .split,
                          let old = bodies.first(where: { $0.id == id }), let new = incoming.first {
                    replacement = bodies.map { item in
                        item.id == id
                            ? CADBody(record: .init(id: old.id, name: old.name, bounds: new.record.bounds,
                                                    hidden: old.hidden, feature: new.record.feature, anatomyID: old.record.anatomyID, importRevision: old.record.importRevision), files: new.files)
                            : item
                    }
                } else {
                    replacement = bodies.filter { !ids.contains($0.id) } + incoming
                }
                let records = planeSource.flatMap { source in
                    cutPlane.map { plane in cuts + [CADRecordedCut(id: UUID(), plane: plane, source: source)] }
                }
                commit(replacement, construction: construction, cuts: records)
                committed = true
                status = failures.isEmpty ? nil : ui("%ld STEP files could not be opened. %@",
                    failures.count, "\(failures[0].name) · \(CADIssue.message(failures[0].error))")
            case .failure(let error):
                if case CADIssue.runtime = error { needsRuntime = true }
                status = error.localizedDescription
            }
        }
    }

    func discardKnifePreview() {
        guard !busy, let preview = knifePreview else { return }
        knifePreview = nil
        try? FileManager.default.removeItem(at: preview.folder)
    }

    func confirmKnifePreview() -> [Int]? {
        guard !busy, let preview = knifePreview else { return nil }
        guard preview.sources.allSatisfy(bodies.contains) else {
            discardKnifePreview()
            status = ui("The selected bodies changed. Generate a new cut preview.")
            return nil
        }
        let sources = preview.sourceIDs
        batches.insert(preview.folder)
        knifePreview = nil
        let records = preview.plane.map { plane in
            cuts + preview.sources.map { CADRecordedCut(id: UUID(), plane: plane, source: $0) }
        }
        commit(bodies.filter { !sources.contains($0.id) } + preview.pieces, cuts: records)
        status = nil
        return preview.pieces.map(\.id)
    }

    func clearOperationStatus() {
        guard !busy, status != nil else { return }
        status = nil
    }

    func discardModelPreview() {
        guard !busy, let first = modelPreview?.first else { return }
        junctionRadius = nil
        contactArea = nil
        rimRadii = nil
        guideDimensions = nil
        modelPreview = nil
        modelPreviewSources = []
        try? FileManager.default.removeItem(at: first.files.step.deletingLastPathComponent())
    }

    func confirmModelPreview() -> [Int]? {
        guard !busy, let preview = modelPreview, let first = preview.first else { return nil }
        guard modelPreviewSources.allSatisfy(bodies.contains) else {
            discardModelPreview()
            status = ui("The selected bodies changed. Generate a new preview.")
            return nil
        }
        let updated: [CADBody], ids: [Int]
        if let source = modelPreviewSources.first, modelPreviewSources.count == 1, preview.count == 1 {
            let record = CADBody.Record(id: source.id, name: source.name,
                                        bounds: first.record.bounds, hidden: source.hidden, anatomyID: source.record.anatomyID)
            updated = bodies.map { $0.id == source.id ? CADBody(record: record, files: first.files) : $0 }
            ids = [source.id]
        } else {
            updated = bodies + preview
            ids = preview.map(\.id)
        }
        batches.insert(first.files.step.deletingLastPathComponent())
        junctionRadius = nil
        contactArea = nil
        rimRadii = nil
        guideDimensions = nil
        modelPreview = nil
        modelPreviewSources = []
        commit(updated)
        status = nil
        return ids
    }

    func cancel() { session?.cancel() }

    func updateConstruction(_ updated: CADConstruction) {
        guard !busy, updated != construction else { return }
        commit(bodies, construction: updated)
    }

    private func commit(_ updated: [CADBody], construction: CADConstruction? = nil, cuts: [CADRecordedCut]? = nil) {
        history.append((bodies, self.construction, self.cuts))
        if history.count > 3 { history.removeFirst() }
        bodies = updated
        if let construction { self.construction = construction }
        if let cuts { self.cuts = cuts }
        initialized = true
        cleanBatches()
        didEdit?()
    }

    private func cleanBatches() {
        let allBodies = history.flatMap { $0.bodies + $0.cuts.map(\.source) } + bodies + cuts.map(\.source)
        let reachable = Set(allBodies.map { $0.files.step.deletingLastPathComponent() })
        for batch in batches.subtracting(reachable) {
            try? FileManager.default.removeItem(at: batch)
            batches.remove(batch)
        }
    }
}

struct CADPolyline: Decodable {
    let id: Int
    let points: [[Double]]
}

struct CADDisplay {
    struct Body {
        let node: SCNNode
        let mesh: PreviewMesh
        let edges: [Int: [SIMD3<Float>]]

        func closestEdge(to position: SIMD3<Float>, tolerance: Float) -> Int? {
            var index: Int?
            var best = tolerance * tolerance
            for (edge, points) in edges {
                for (start, end) in zip(points, points.dropFirst()) {
                    let span = end - start
                    let length = simd_length_squared(span)
                    guard length > 0 else { continue }
                    let t = simd_clamp(simd_dot(position - start, span) / length, 0, 1)
                    let distance = simd_length_squared(position - start - span * t)
                    if distance < best || (distance == best && edge < (index ?? .max)) {
                        index = edge
                        best = distance
                    }
                }
            }
            return index
        }
    }

    static func make(_ files: CADBody.Files, id: Int, frame: PreviewMesh.Frame) throws -> Body {
        var mesh = try PreviewMesh.load(files.mesh)
        mesh.edges = []
        let display = try mesh.makeDisplay(in: frame, part: id)
        let polylines = try JSONDecoder().decode([CADPolyline].self, from: Data(contentsOf: files.edges))
        var edges: [Int: [SIMD3<Float>]] = [:]
        for line in polylines {
            let points = line.points.compactMap { point -> SIMD3<Float>? in
                guard point.count == 3 else { return nil }
                let local = (SIMD3(Float(point[0]), Float(point[1]), Float(point[2])) - frame.center) / frame.diameter * 2
                return simd_length_squared(local).isFinite ? local : nil
            }
            if points.count >= 2 { edges[line.id] = points }
        }
        if let wire = makeWire(Array(edges.values), color: NSColor(white: 0.08, alpha: 0.75), name: "meshEdges") {
            display.node.addChildNode(wire)
        }
        return Body(node: display.node, mesh: mesh, edges: edges)
    }

    static func makeWire(_ paths: [[SIMD3<Float>]], color: NSColor, name: String) -> SCNNode? {
        var vertices: [SCNVector3] = []
        var indices: [Int32] = []
        for points in paths where points.count > 1 {
            let start = Int32(vertices.count)
            vertices.append(contentsOf: points.map { SCNVector3($0.x, $0.y, $0.z) })
            for index in 1..<Int32(points.count) { indices += [start + index - 1, start + index] }
        }
        guard !indices.isEmpty else { return nil }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color
        material.writesToDepthBuffer = false
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = name
        node.categoryBitMask = 2
        node.renderingOrder = name == "meshEdges" ? 2 : 3
        return node
    }
}
