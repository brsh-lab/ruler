import AppKit
import SwiftUI
import simd

struct DICOMAlignment: Equatable {
    let rotation: simd_double3x3
    let translation: SIMD3<Double>
    var landmarkError: Double? = nil

    static let lps = Self(rotation: matrix_identity_double3x3, translation: .zero)
    static let ras = Self(rotation: simd_double3x3(diagonal: SIMD3(-1, -1, 1)), translation: .zero)

    nonisolated static func fromSTLHeaders(_ urls: [URL]) -> Self? {
        let meshes = urls.filter { $0.pathExtension.lowercased() == "stl" }
        let frames: [Self] = meshes.compactMap { url in
            guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            guard let data = try? file.read(upToCount: 80) else { return nil }
            let header = String(decoding: data, as: UTF8.self)
            let lps = header.contains("SPACE=LPS")
            let ras = header.contains("SPACE=RAS")
            guard lps != ras else { return nil }
            return lps ? .lps : .ras
        }
        guard let first = frames.first, frames.count == meshes.count,
              frames.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    struct Pair {
        let patient: SIMD3<Double>
        let model: SIMD3<Double>
    }

    func modelPoint(_ patientPoint: SIMD3<Double>) -> SIMD3<Double> {
        rotation * patientPoint + translation
    }

    func patientPoint(_ modelPoint: SIMD3<Double>) -> SIMD3<Double> {
        rotation.transpose * (modelPoint - translation)
    }

    static func fit(_ pairs: [Pair]) -> Self? {
        guard pairs.count == 3, let patientBasis = basis(pairs.map(\.patient)),
              let modelBasis = basis(pairs.map(\.model)) else { return nil }

        let rotation = modelBasis * patientBasis.transpose
        let translation = pairs.reduce(SIMD3<Double>.zero) {
            $0 + ($1.model - rotation * $1.patient)
        } / 3
        let error = sqrt(pairs.reduce(0.0) {
            $0 + simd_length_squared(rotation * $1.patient + translation - $1.model)
        } / 3)
        guard error.isFinite else { return nil }
        return Self(rotation: rotation, translation: translation, landmarkError: error)
    }

    private static func basis(_ points: [SIMD3<Double>]) -> simd_double3x3? {
        let first = points[1] - points[0]
        let second = points[2] - points[0]
        let span = simd_length(first)
        guard span > 0.1, simd_length(second) > 0.1 else { return nil }
        let x = first / span
        let perpendicular = simd_cross(x, second)
        guard simd_length(perpendicular) > max(0.1, simd_length(second) * 0.05) else { return nil }
        let z = simd_normalize(perpendicular)
        return simd_double3x3(columns: (x, simd_cross(z, x), z))
    }
}

extension DICOMLength {
    func modelEndpoints(in volume: DICOMVolume, using alignment: DICOMAlignment) -> [SIMD3<Double>] {
        [start, end].map { alignment.modelPoint(volume.coordinates($0, on: plane, slice: slice)) }
    }
}

// Source slice coordinates are retained for editing. 3D views use patient millimetres.
struct CTPlan: Codable, Equatable {
    struct Line: Codable, Equatable {
        let source: DICOMLength
        let a, b: SIMD3<Double>
        let trajectory: Bool

        init(_ line: DICOMLength, volume: DICOMVolume, trajectory: Bool) {
            source = line
            self.trajectory = trajectory
            a = volume.coordinates(line.start, on: line.plane, slice: line.slice)
            b = volume.coordinates(line.end, on: line.plane, slice: line.slice)
        }
    }

    let series: String
    let size: SIMD3<Int>
    let grid: [SIMD3<Double>]
    let lines: [Line]

    private static func basis(_ volume: DICOMVolume) -> [SIMD3<Double>] {
        [SIMD3<Int>.zero, SIMD3(1,0,0), SIMD3(0,1,0), SIMD3(0,0,1)].map(volume.coordinates)
    }

    init(series: String, volume: DICOMVolume, lengths: [DICOMLength], trajectories: [DICOMLength]) {
        self.series = series
        size = volume.size
        grid = Self.basis(volume)
        lines = lengths.map { Line($0, volume: volume, trajectory: false) }
            + trajectories.map { Line($0, volume: volume, trajectory: true) }
    }

    func matches(_ id: String, _ volume: DICOMVolume) -> Bool {
        series == id && volume.calibrated && volume.patientGeometry && size == volume.size &&
        grid.count == 4 && zip(grid, Self.basis(volume)).allSatisfy { simd_distance($0, $1) < 1e-7 }
    }

    func overlay(frame: PreviewMesh.Frame, alignment: DICOMAlignment, active: UUID?) -> CADOverlay? {
        guard !lines.isEmpty else { return nil }
        var result = CADOverlay()
        for line in lines {
            let points = [line.a, line.b].map { frame.scenePoint(fromModel: alignment.modelPoint($0)) }
            let selected = active == line.source.id
            let mm = simd_distance(line.a, line.b)
            let label = ui("%@ mm", mm.formatted(.number.precision(.fractionLength(1))))
            result.paths.append(.init(points: points, muted: line.trajectory && !selected,
                                      reference: line.trajectory, ctID: line.source.id, ctLabel: label))
            if selected || !line.trajectory { result.marks += points }
        }
        return result
    }
}

extension PreviewMesh.Frame {
    func scenePoint(fromModel point: SIMD3<Double>) -> SIMD3<Float> {
        SIMD3<Float>((point - SIMD3<Double>(center)) * (2 / Double(diameter)))
    }

    func modelPoint(fromScene point: SIMD3<Float>) -> SIMD3<Double> {
        SIMD3<Double>(point) * (Double(diameter) / 2) + SIMD3<Double>(center)
    }
}

struct DICOMModelPreview: View {
    @ObservedObject var workspace: DICOMWorkspace
    @ObservedObject var job: Conversion
    @Binding var side: Conversion.Side
    let volume: DICOMVolume
    let importModels: () -> Void
    let alignCursor: () -> Void

    @StateObject private var camera = PreviewCamera(presentation: true)
    @WorkspaceState private var landmarks: [DICOMAlignment.Pair] = []
    @WorkspaceState private var pendingLandmark: SIMD3<Double>?
    @WorkspaceState private var rejectedLandmarks = false
    @WorkspaceState private var activeBody: Int?

    private var display: PreviewMesh.Display? { job.dicomPreview(side) }
    private var alignment: DICOMAlignment? { workspace.alignment(for: job, side: side) }
    private var otherSide: Conversion.Side { side == .stl ? .step : .stl }
    private var canAlign: Bool {
        display != nil && volume.patientGeometry && volume.calibrated && !workspace.loading
            && workspace.matchesSegmentationSeries(job)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(ui("3D Model")).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Picker(ui("Model format"), selection: $side) {
                    Text("STL").tag(Conversion.Side.stl).disabled(job.dicomPreview(.stl) == nil)
                    Text("STEP").tag(Conversion.Side.step).disabled(job.dicomPreview(.step) == nil)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 105)
                .disabled(display == nil)
                Button(ui("Import"), systemImage: "square.and.arrow.down", action: importModels)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(ui("Import STL or STEP"))
                    .disabled(!job.canClose)
            }
            .padding(.horizontal, 8).frame(height: 32)

            GeometryReader { geometry in
                if let display {
                    QuadPreview(model: display.node, showEdges: false, camera: camera, selection: activeBody.map { [$0] } ?? [],
                                partName: nil, isResult: side == .step, deviation: [:],
                                select: { _, _, _ in }, rename: { _, _ in }, bodyColors: job.bodyColors,
                                presentation: true,
                                measurePick: pendingLandmark == nil ? nil : { addLandmark($0, frame: display.frame) },
                                cadOverlay: overlay(in: display.frame), paperFrame: display.frame)
                        .id(side)
                        .overlay(alignment: .topTrailing) {
                            HStack(spacing: 5) {
                                if job.segmentationSeriesID != nil, canAlign {
                                    Menu {
                                        ForEach(job.rows(in: side).filter { !$0.hidden }) { body in
                                            Button(body.name) { focus(body.id, display: display, size: geometry.size) }
                                        }
                                    } label: { Text(ui("Structures")) }
                                    .menuStyle(.borderlessButton).fixedSize()
                                }
                                Button(ui("Fit All"), systemImage: "viewfinder") {
                                    activeBody = nil
                                    fit(display, size: geometry.size)
                                }
                                .labelStyle(.iconOnly).buttonStyle(MatteButtonStyle(compact: true))
                            }
                            .padding(5)
                        }
                        .onChange(of: ObjectIdentifier(display.node), initial: true) { _, _ in
                            fit(display, size: geometry.size)
                        }
                } else {
                    VStack(spacing: 6) {
                        if job.loading { ProgressView().controlSize(.small) }
                        else {
                            Button(ui("Import STL or STEP"), action: importModels).buttonStyle(.bordered)
                            if let message = job.sourcePreviewNote ?? job.displayStatus {
                                Text(message).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if display != nil { controls }
        }
        .background(Palette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border).allowsHitTesting(false))
        .onChange(of: side) { _, _ in
            activeBody = nil
            resetLandmarks()
        }
        .onChange(of: ObjectIdentifier(volume)) { _, _ in resetLandmarks() }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Menu(ui("Alignment")) {
                Button(ui("3D Slicer export · LPS (mm)")) { setAlignment(.lps) }
                Button(ui("Model uses RAS (mm)")) { setAlignment(.ras) }
                if let other = workspace.alignment(for: job, side: otherSide) {
                    Button(ui("Use alignment from %@", otherSide == .stl ? "STL" : "STEP")) { setAlignment(other) }
                }
                Button(ui("Align with three landmarks")) {
                    resetLandmarks()
                    alignCursor()
                    pendingLandmark = volume.coordinates(workspace.position)
                }
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(!canAlign || job.ctPlan != nil)
            if let pendingLandmark {
                Text(ui("Click the matching point in 3D (%ld/3)", landmarks.count + 1))
                    .help(ui("DICOM landmark: %@", coordinates(pendingLandmark)))
                cancelLandmarks
            } else if !landmarks.isEmpty {
                Button(ui("Pair DICOM cursor (%ld/3)", landmarks.count + 1)) {
                    alignCursor()
                    pendingLandmark = volume.coordinates(workspace.position)
                }
                .buttonStyle(.borderless)
                cancelLandmarks
            } else if rejectedLandmarks {
                Text(ui("Choose three distinct, non-collinear points."))
            } else if let alignment, let error = alignment.landmarkError {
                Text(ui("Landmark RMS: %@ mm", error.formatted(.number.precision(.fractionLength(2)))))
            } else if alignment == .lps {
                Text(ui("Aligned · LPS"))
            } else if alignment == .ras {
                Text(ui("Aligned · RAS"))
            } else {
                Text(ui("Choose model coordinates"))
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .padding(6)
    }

    private var cancelLandmarks: some View {
        Button(ui("Cancel"), systemImage: "xmark.circle", action: resetLandmarks)
            .labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    private func coordinates(_ point: SIMD3<Double>) -> String {
        [point.x, point.y, point.z].map { $0.formatted(.number.precision(.fractionLength(1))) }.joined(separator: ", ")
    }

    private func overlay(in frame: PreviewMesh.Frame) -> CADOverlay? {
        var overlay = workspace.ctOverlay(for: job, side: side, in: frame) ?? CADOverlay()
        if let alignment, canAlign {
            overlay.marks.append(frame.scenePoint(fromModel: alignment.modelPoint(volume.coordinates(workspace.position))))
        }
        overlay.marks += landmarks.map { frame.scenePoint(fromModel: $0.model) }
        return overlay
    }

    private func fit(_ display: PreviewMesh.Display, size: CGSize) {
        camera.fit(display.node, aspect: max(1, size.width) / max(1, size.height))
    }

    private func focus(_ id: Int, display: PreviewMesh.Display, size: CGSize) {
        guard let body = display.node.childNode(withName: String(id), recursively: false) else { return }
        activeBody = id
        camera.fit(display.node, selection: [id], aspect: max(1, size.width) / max(1, size.height))
        let (low, high) = body.boundingBox
        let midpoint = SIMD3(Float(low.x + high.x), Float(low.y + high.y), Float(low.z + high.z)) / 2
        if let alignment, let index = volume.nearestVoxel(to: alignment.patientPoint(display.frame.modelPoint(fromScene: midpoint))) {
            workspace.position = index
        }
    }

    private func addLandmark(_ hit: MeasureHit, frame: PreviewMesh.Frame) {
        guard let point = pendingLandmark else { return }
        landmarks.append(.init(patient: point, model: frame.modelPoint(fromScene: hit.point)))
        pendingLandmark = nil
        guard landmarks.count == 3 else { return }
        if let alignment = DICOMAlignment.fit(landmarks) { setAlignment(alignment) }
        else {
            resetLandmarks()
            rejectedLandmarks = true
        }
    }

    private func setAlignment(_ alignment: DICOMAlignment) {
        workspace.setAlignment(alignment, for: job, side: side)
        resetLandmarks()
    }

    private func resetLandmarks() {
        pendingLandmark = nil
        landmarks = []
        rejectedLandmarks = false
    }
}
