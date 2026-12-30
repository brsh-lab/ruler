import AppKit
import SwiftUI

@MainActor
final class DICOMWorkspace: ObservableObject {
    @Published private(set) var source: URL?
    @Published private(set) var series: [DICOMSeries] = []
    @Published private(set) var selected: DICOMSeries?
    @Published private(set) var volume: DICOMVolume?
    @Published private(set) var loading = false
    @Published var error: String?
    @Published var position = SIMD3<Int>.zero
    @Published var displayWindow = DICOMWindow(center: 0, width: 1)
    @Published var lengths: [DICOMLength] = []
    @Published var trajectories: [DICOMLength] = []
    @Published var activeTrajectory: UUID?
    @Published private var alignments: [UUID: [Conversion.Side: DICOMAlignment]] = [:]
    private var generation = UUID()
    private var segmentationSession: CADWorker.Session?
    @Published private(set) var segmentationStatus: String?

    var canSegment: Bool {
        !loading && segmentationStatus == nil && volume?.modality == "CT"
            && volume?.calibrated == true && volume?.patientGeometry == true
    }

    func segment(targets: Set<String>, prepareSTEP: Bool, deliver: @escaping (DICOMSegmentation.Output, String) -> Void) {
        guard canSegment, let source, let seriesID = selected?.id else { return }
        let session = CADWorker.Session()
        segmentationSession = session
        segmentationStatus = ui("Preparing high-resolution models…")
        let progress: @Sendable (String) async -> Void = { [weak self] status in
            await self?.segmentationStarted(session, status)
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    let output = try await DICOMSegmentation.run(source: source, seriesID: seriesID, session: session, targets: targets, prepareSTEP: prepareSTEP, progress: progress)
                    return Result<DICOMSegmentation.Output, Error>.success(output)
                } catch {
                    return .failure(error)
                }
            }.value
            guard segmentationSession === session, !stopping else {
                if segmentationSession === session {
                    segmentationSession = nil
                    segmentationStatus = nil
                    stopping = false
                }
                if case .success(let output) = result { try? FileManager.default.removeItem(at: output.directory) }
                return
            }
            segmentationSession = nil
            segmentationStatus = nil
            switch result {
            case .success(let output): deliver(output, seriesID)
            case .failure(CADIssue.cancelled): break
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }

    private var stopping = false
    private func segmentationStarted(_ session: CADWorker.Session, _ status: String) {
        guard segmentationSession === session, !stopping else { return }
        segmentationStatus = status
    }

    func cancelSegmentation() {
        guard segmentationSession != nil, !stopping else { return }
        stopping = true
        segmentationSession?.cancel()
        segmentationStatus = ui("Stopping segmentation…")
    }

    private func abandonSegmentation() {
        stopping = false
        segmentationSession?.cancel()
        segmentationSession = nil
        segmentationStatus = nil
    }

    func setAlignment(_ alignment: DICOMAlignment, for job: Conversion, side: Conversion.Side) {
        alignments[job.documentID, default: [:]][side] = alignment
    }

    func alignment(for job: Conversion, side: Conversion.Side) -> DICOMAlignment? {
        guard volume?.patientGeometry == true, volume?.calibrated == true,
              matchesSegmentationSeries(job) else { return nil }
        if job.ctPlan != nil { return side == .stl || job.dicomFormatsShareCoordinates ? .lps : nil }
        let formats = alignments[job.documentID]
        if let direct = formats?[side] { return direct }
        if job.dicomFormatsShareCoordinates, let shared = formats?[side == .stl ? .step : .stl] {
            return shared
        }
        guard side == .stl || job.dicomFormatsShareCoordinates else { return nil }
        return job.dicomSTLHeaderAlignment
    }

    func matchesSegmentationSeries(_ job: Conversion) -> Bool {
        guard let series = job.segmentationSeriesID else { return true }
        guard selected?.id == series, let volume else { return false }
        return job.ctPlan?.matches(series, volume) ?? true
    }

    var currentPlan: CTPlan? {
        guard let volume, let id = selected?.id, volume.calibrated, volume.patientGeometry else { return nil }
        return CTPlan(series: id, volume: volume, lengths: lengths, trajectories: trajectories)
    }

    func restoreLines(for job: Conversion) {
        guard let saved = job.ctPlan, let volume, let id = selected?.id, saved.matches(id, volume) else { return }
        lengths = saved.lines.filter { !$0.trajectory }.map(\.source)
        trajectories = saved.lines.filter { $0.trajectory }.map(\.source)
        if !trajectories.contains(where: { $0.id == activeTrajectory }) { activeTrajectory = trajectories.last?.id }
    }

    func syncLines(for job: Conversion) {
        guard job.ctPlan != nil, matchesSegmentationSeries(job), let plan = currentPlan else { return }
        job.ctPlan = plan
    }

    func ctOverlay(for job: Conversion, side: Conversion.Side, in frame: PreviewMesh.Frame) -> CADOverlay? {
        if let plan = job.ctPlan {
            guard selected == nil || matchesSegmentationSeries(job) else { return nil }
            guard side == .stl || job.dicomFormatsShareCoordinates else { return nil }
            return plan.overlay(frame: frame, alignment: .lps, active: activeTrajectory)
        }
        guard let alignment = alignment(for: job, side: side) else { return nil }
        return currentPlan?.overlay(frame: frame, alignment: alignment, active: activeTrajectory)
    }

    private func resetPlanning() {
        trajectories = []
        activeTrajectory = nil
        alignments = [:]
    }

    func chooseSource() {
        let picker = NSOpenPanel()
        picker.title = ui("Open DICOM")
        picker.canChooseDirectories = true
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = false
        if picker.runModal() == .OK, let url = picker.url { open(url) }
    }

    func open(_ url: URL) {
        let token = beginRequest()
        Task {
            do {
                let found = try await Task.detached(priority: .userInitiated) { try DICOMReader.scan(url) }.value
                guard generation == token else { return }
                if let first = found.first(where: { $0.preferred }) ?? (found.count == 1 ? found.first : nil) {
                    let decoded = try await Task.detached(priority: .userInitiated) { try DICOMReader.load(url, series: first) }.value
                    guard generation == token else { return }
                    source = url
                    series = found
                    apply(decoded, from: first)
                } else {
                    source = url
                    series = found
                    selected = nil
                    volume = nil
                    lengths = []
                    resetPlanning()
                }
                loading = false
            } catch { fail(error, token: token) }
        }
    }

    func select(_ item: DICOMSeries) {
        guard let source, item.id != selected?.id else { return }
        let token = beginRequest()
        Task {
            do {
                let decoded = try await Task.detached(priority: .userInitiated) { try DICOMReader.load(source, series: item) }.value
                guard generation == token else { return }
                apply(decoded, from: item)
                loading = false
            } catch { fail(error, token: token) }
        }
    }

    func close() {
        abandonSegmentation()
        generation = UUID()
        loading = false
        source = nil
        series = []
        selected = nil
        volume = nil
        lengths = []
        resetPlanning()
        error = nil
    }

    private func beginRequest() -> UUID {
        abandonSegmentation()
        generation = UUID()
        loading = true
        error = nil
        return generation
    }

    private func fail(_ failure: Error, token: UUID) {
        guard generation == token else { return }
        loading = false
        error = (failure as? DICOMFailure)?.errorDescription ?? DICOMFailure(code: "read").errorDescription
    }

    private func apply(_ decoded: DICOMVolume, from series: DICOMSeries) {
        position = decoded.size / SIMD3(repeating: 2)
        displayWindow = decoded.window
        lengths = []
        resetPlanning()
        selected = series
        volume = decoded
    }

    func step(_ plane: DICOMPlane, by amount: Int) {
        guard let volume else { return }
        let axis = plane.rawValue
        position[axis] = max(0, min(volume.size[axis] - 1, position[axis] + amount))
    }

    func adjustWindow(_ horizontal: Double, _ vertical: Double) {
        let sensitivity = max(displayWindow.width / 380, 0.3)
        displayWindow = DICOMWindow(center: min(1_000_000, max(-1_000_000, displayWindow.center + vertical * sensitivity)),
                                    width: min(2_000_000, max(1, displayWindow.width + horizontal * sensitivity)))
    }
}

private enum DICOMWindowPreset: String, CaseIterable {
    case original = "Series default", soft = "Soft tissue", bone = "Bone", lung = "Lung", brain = "Brain"

    @MainActor func apply(to workspace: DICOMWorkspace) {
        switch self {
        case .original:
            if let volume = workspace.volume { workspace.displayWindow = volume.window }
        case .soft: workspace.displayWindow = DICOMWindow(center: 40, width: 400)
        case .bone: workspace.displayWindow = DICOMWindow(center: 500, width: 2000)
        case .lung: workspace.displayWindow = DICOMWindow(center: -600, width: 1500)
        case .brain: workspace.displayWindow = DICOMWindow(center: 40, width: 80)
        }
    }
}

struct DICOMView: View {
    @ObservedObject var workspace: DICOMWorkspace
    @ObservedObject var job: Conversion
    @ObservedObject var cad: CADWorkspace
    let importModels: () -> Void
    let openCAD: () -> Void

    @WorkspaceState private var preferredSide = Conversion.Side.stl
    @WorkspaceState private var diameterText = ""
    @FocusState private var diameterFocused: Bool
    @WorkspaceState private var buildError: String?
    @WorkspaceState private var activePlane = DICOMPlane.axial
    @WorkspaceState private var focusedPlane: DICOMPlane?
    @WorkspaceState private var tool = DICOMTool.browse
    @WorkspaceState private var showCursor = true
    @WorkspaceState private var showInspector = true
    @WorkspaceState private var resetID = UUID()

    private var modelSide: Conversion.Side {
        if job.dicomPreview(preferredSide) != nil { return preferredSide }
        let other: Conversion.Side = preferredSide == .stl ? .step : .stl
        return job.dicomPreview(other) == nil ? preferredSide : other
    }

    private var modelReady: Bool {
        job.dicomPreview(modelSide) != nil && workspace.alignment(for: job, side: modelSide) != nil
    }

    private var diameter: Double? {
        guard let value = Double(diameterText.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")), value.isFinite, value > 1e-6 else { return nil }
        return value
    }

    var body: some View {
        VStack(spacing: 0) {
            if let volume = workspace.volume {
                HStack(spacing: 0) {
                    VStack(spacing: 9) {
                        if let focusedPlane {
                            tile(focusedPlane, volume: volume)
                        } else {
                            HStack(spacing: 9) {
                                tile(.axial, volume: volume)
                                tile(.coronal, volume: volume)
                            }
                            HStack(spacing: 9) {
                                tile(.sagittal, volume: volume)
                                if job.source == nil {
                                    locator(volume)
                                } else {
                                    DICOMModelPreview(workspace: workspace, job: job,
                                                      side: Binding(get: { modelSide }, set: { preferredSide = $0 }),
                                                      volume: volume, importModels: importModels,
                                                      alignCursor: { chooseTool(.cursor) })
                                }
                            }
                        }
                    }
                    .padding(10)
                    if showInspector { inspector(volume).frame(width: 215) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                dock
            } else if workspace.series.isEmpty {
                ContentUnavailableView {
                    Label(ui("Open a DICOM Series"), systemImage: "square.stack.3d.up")
                } description: {
                    Text(ui("Choose a DICOM file or the folder containing its slices."))
                } actions: {
                    Button(ui("Open DICOM…"), action: workspace.chooseSource).buttonStyle(.borderedProminent)
                        .disabled(workspace.loading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(ui("Choose a DICOM Series")).font(.title2.weight(.semibold))
                    WorkspaceInspectorCard { seriesList }
                }
                .frame(maxWidth: 470)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: Palette.canvas))
        .overlay(alignment: .top) {
            if workspace.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(ui("Reading DICOM…")).font(.callout)
                }
                .padding(9)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.border))
                .padding(.top, 12)
                .allowsHitTesting(false)
            }
        }
        .onChange(of: job.documentID, initial: true) { _, _ in workspace.restoreLines(for: job) }
        .onChange(of: workspace.volume.map(ObjectIdentifier.init)) { _, _ in workspace.restoreLines(for: job) }
        .onChange(of: job.loading) { _, busy in if !busy { workspace.restoreLines(for: job) } }
        .background(BodyShortcuts(undo: undoLength, keyDown: handleKey))
        .alert(ui("DICOM Viewer"), isPresented: Binding(get: { workspace.error != nil },
                                                       set: { if !$0 { workspace.error = nil } })) {
            Button(ui("OK"), role: .cancel) { workspace.error = nil }
        } message: { Text(workspace.error ?? "") }
        .alert(ui("Trajectory Cylinder"), isPresented: Binding(get: { buildError != nil },
                                                               set: { if !$0 { buildError = nil } })) {
            Button(ui("OK"), role: .cancel) { buildError = nil }
        } message: { Text(buildError ?? "") }
        .onChange(of: job.sourcePreview.map { ObjectIdentifier($0.node) }, initial: true) { _, node in
            if node != nil, job.segmentationSeriesID != nil, workspace.matchesSegmentationSeries(job) {
                focusedPlane = nil
                preferredSide = .stl
            }
        }
        .onChange(of: modelReady, initial: true) { _, ready in
            if ready && tool == .browse {
                chooseTool(.trajectory)
                showInspector = true
            }
        }
        .onChange(of: workspace.volume.map(ObjectIdentifier.init)) { _, _ in
            activePlane = .axial
            if !canUse(tool) { tool = .browse }
            focusedPlane = nil
            resetID = UUID()
            diameterText = ""
        }
    }

    private func tile(_ plane: DICOMPlane, volume: DICOMVolume) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(Color(nsColor: plane.color)).frame(width: 7, height: 7)
                Text(plane.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(workspace.position[plane.rawValue] + 1) / \(volume.size[plane.rawValue])")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                Button {
                    if focusedPlane == plane { focusedPlane = nil }
                    else { activePlane = plane; focusedPlane = plane }
                } label: {
                    Image(systemName: focusedPlane == plane ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11)).frame(width: 21, height: 21)
                }
                .buttonStyle(.plain)
                .help(ui(focusedPlane == plane ? "All views" : "Enlarge view"))
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            DICOMSliceView(volume: volume, plane: plane, position: workspace.position, displayWindow: workspace.displayWindow,
                           tool: tool, showCursor: showCursor, reset: resetID, lengths: workspace.lengths,
                           trajectories: workspace.trajectories,
                           activate: { activePlane = plane },
                           step: { workspace.step(plane, by: $0) },
                           moveCursor: { workspace.position = $0 },
                           applyWindow: workspace.adjustWindow,
                           addLine: { line, tool in
                               if tool == .trajectory {
                                   workspace.trajectories.append(line)
                                   workspace.syncLines(for: job)
                                   workspace.activeTrajectory = line.id
                                   showInspector = true
                                   diameterFocused = true
                               } else {
                                   workspace.lengths.append(line)
                                   workspace.syncLines(for: job)
                               }
                           })
        }
        .background(Palette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(activePlane == plane ? Palette.accent.opacity(0.65) : Palette.border)
            .allowsHitTesting(false))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func locator(_ volume: DICOMVolume) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(ui("3D Cursor Position")).font(.system(size: 12, weight: .semibold))
                Spacer()
                Button(ui("Import STL or STEP"), systemImage: "square.and.arrow.down", action: importModels)
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            Canvas { context, canvas in
                let extent = volume.spacing * SIMD3(Double(volume.size.x), Double(volume.size.y), Double(volume.size.z))
                let scale = min(canvas.width, canvas.height) * 0.60 / max(extent.x, extent.y, extent.z)
                func project(_ point: SIMD3<Double>) -> CGPoint {
                    let p = (point - extent / 2) * scale
                    return CGPoint(x: canvas.width / 2 + (p.x - p.y) * 0.77,
                                   y: canvas.height / 2 + (p.x + p.y) * 0.34 - p.z * 0.84)
                }
                let position = (SIMD3(Double(workspace.position.x), Double(workspace.position.y), Double(workspace.position.z)) + 0.5) * volume.spacing
                for plane in DICOMPlane.allCases {
                    let axis = plane.rawValue, a = plane.horizontal, b = plane.vertical
                    var corner = SIMD3<Double>.zero
                    corner[axis] = position[axis]
                    var path = Path()
                    path.move(to: project(corner))
                    corner[a] = extent[a]; path.addLine(to: project(corner))
                    corner[b] = extent[b]; path.addLine(to: project(corner))
                    corner[a] = 0; path.addLine(to: project(corner))
                    path.closeSubpath()
                    let color = Color(nsColor: plane.color)
                    context.fill(path, with: .color(color.opacity(showCursor ? 0.17 : 0.04)))
                    context.stroke(path, with: .color(color.opacity(showCursor ? 0.8 : 0.18)), lineWidth: 1)
                }
                if showCursor {
                    let cursor = project(position)
                    context.fill(Path(ellipseIn: CGRect(x: cursor.x - 3, y: cursor.y - 3, width: 6, height: 6)),
                                 with: .color(.white))
                }
            }
            .background(Color(red: 0.057, green: 0.058, blue: 0.063))
            .accessibilityLabel(ui("3D Cursor Position"))
        }
        .background(Palette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border).allowsHitTesting(false))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var dock: some View {
        WorkspaceDock {
            ForEach(DICOMTool.allCases, id: \.self) { item in
                Button { chooseTool(item) } label: { Image(systemName: item.symbol) }
                    .buttonStyle(MatteButtonStyle(highlighted: tool == item, compact: true))
                    .help(item.title)
                    .accessibilityLabel(item.title)
                    .disabled(!canUse(item))
            }
            Divider().frame(height: 19)
            Button {
                focusedPlane = focusedPlane == nil ? activePlane : nil
            } label: { Image(systemName: focusedPlane == nil ? "rectangle.inset.filled" : "square.grid.2x2") }
                .buttonStyle(MatteButtonStyle(compact: true)).help(ui("Toggle view layout"))
                .accessibilityLabel(ui("Toggle view layout"))
            Button(action: resetViews) { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(MatteButtonStyle(compact: true)).help(ui("Reset view"))
                .accessibilityLabel(ui("Reset view"))
            Button { showInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                .buttonStyle(MatteButtonStyle(highlighted: showInspector, compact: true))
                .help(ui("Inspector")).accessibilityLabel(ui("Inspector"))
        }
        .padding(.bottom, 9)
    }

    private var seriesList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(workspace.series) { series in
                    Button { workspace.select(series) } label: {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(series.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                Text("\(series.modality) · \(series.count)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 3)
                            if workspace.selected?.id == series.id {
                                Image(systemName: "checkmark").font(.caption).foregroundStyle(Palette.accent)
                            }
                        }
                        .padding(.vertical, 6).padding(.horizontal, 5)
                        .contentShape(Rectangle())
                        .background(workspace.selected?.id == series.id ? Palette.accent.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain).disabled(workspace.loading)
                }
            }
        }
        .frame(maxHeight: 180)
    }

    private func inspector(_ volume: DICOMVolume) -> some View {
        WorkspaceInspectorRail {
            WorkspaceInspectorCard {
                if workspace.trajectories.isEmpty { planningPrompt }
                else { trajectoryControls(volume) }
            }
            WorkspaceInspectorCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ui("Series")).font(.headline)
                    seriesList
                }
            }
            WorkspaceInspectorCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(ui("Image window")).font(.headline)
                    Menu(ui("Window presets")) {
                        ForEach(DICOMWindowPreset.allCases.filter { volume.modality == "CT" || $0 == .original },
                                id: \.self) { preset in
                            Button(ui(preset.rawValue)) { preset.apply(to: workspace) }
                        }
                    }
                    windowField(ui("Center"), value: $workspace.displayWindow.center, range: -1_000_000...1_000_000)
                    windowField(ui("Width"), value: $workspace.displayWindow.width, range: 1...2_000_000)
                }
            }
            WorkspaceInspectorCard {
                let p = volume.coordinates(workspace.position)
                VStack(alignment: .leading, spacing: 7) {
                    Toggle(ui("3D Cursor"), isOn: $showCursor)
                    if volume.patientGeometry {
                        Text("LPS · \(p.x.formatted(.number.precision(.fractionLength(1)))), \(p.y.formatted(.number.precision(.fractionLength(1)))), \(p.z.formatted(.number.precision(.fractionLength(1))))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            if !workspace.lengths.isEmpty {
                WorkspaceInspectorCard {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(ui("Measurements")).font(.headline)
                        ForEach(workspace.lengths) { item in
                            HStack {
                                Button {
                                    activePlane = item.plane
                                    if focusedPlane != nil { focusedPlane = item.plane }
                                    workspace.position[item.plane.rawValue] = item.slice
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(ui("%@ mm", item.millimeters(in: volume).formatted(.number.precision(.fractionLength(1)))))
                                        Text(item.plane.name).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.buttonStyle(.plain)
                                Spacer()
                                Button(role: .destructive) {
                                    workspace.lengths.removeAll { $0.id == item.id }
                                    workspace.syncLines(for: job)
                                } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(ui("Delete measurement"))
                            }
                        }
                    }
                }
            }
        }
    }

    private var planningPrompt: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(ui("Plan a Cylinder")).font(.headline)
            if let status = workspace.segmentationStatus {
                Text(status)
            } else if job.loading {
                Text(ui("Loading model…"))
            } else if job.dicomPreview(modelSide) == nil {
                Text(ui("Segment this CT or import its STL model."))
                Button(ui("Import STL or STEP"), action: importModels).buttonStyle(.borderless)
            } else if !workspace.matchesSegmentationSeries(job) {
                Text(ui("Choose the segmentation for this CT series."))
            } else if !modelReady {
                Text(ui("Check that the STL comes from this CT."))
                if modelSide == .stl, workspace.volume?.calibrated == true, workspace.volume?.patientGeometry == true {
                    Button(ui("Use Slicer LPS Export")) {
                        workspace.setAlignment(.lps, for: job, side: modelSide)
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Text(ui("Click two points on a slice, or drag to draw the axis."))
                if tool != .trajectory {
                    Button(ui("Draw Trajectory")) { chooseTool(.trajectory) }.buttonStyle(.borderedProminent)
                }
            }
        }
        .font(.callout)
    }

    private func trajectoryControls(_ volume: DICOMVolume) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(ui("Trajectories")).font(.headline)
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(workspace.trajectories.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 5) {
                            Button {
                                workspace.activeTrajectory = item.id
                                activePlane = item.plane
                                if focusedPlane != nil { focusedPlane = item.plane }
                                workspace.position[item.plane.rawValue] = item.slice
                            } label: {
                                Label(ui("Trajectory %ld · %@ mm", index + 1,
                                         item.millimeters(in: volume).formatted(.number.precision(.fractionLength(1)))),
                                      systemImage: workspace.activeTrajectory == item.id ? "largecircle.fill.circle" : "circle")
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            Button(ui("Delete trajectory"), systemImage: "trash", role: .destructive) {
                                removeTrajectory(item.id)
                            }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                }
            }
            .frame(maxHeight: min(105, CGFloat(workspace.trajectories.count) * 25))
            HStack {
                Text(ui("Diameter (mm)"))
                Spacer()
                TextField(ui("Diameter (mm)"), text: $diameterText, prompt: Text(ui("Enter")))
                    .labelsHidden().frame(width: 65).multilineTextAlignment(.trailing)
                    .focused($diameterFocused)
                    .onSubmit { createCylinder(volume) }
            }
            Button(ui("Create CAD Cylinder"), systemImage: "cylinder") { createCylinder(volume) }
                .buttonStyle(.borderedProminent)
                .disabled(!modelReady || diameter == nil || workspace.activeTrajectory == nil ||
                          !job.canClose || workspace.loading || workspace.segmentationStatus != nil)
            if !modelReady {
                Text(ui("Align the 3D model to build a cylinder."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if cad.busy { ProgressView().controlSize(.small) }
        }
        .disabled(cad.busy)
    }

    private func removeTrajectory(_ id: UUID) {
        workspace.trajectories.removeAll { $0.id == id }
        workspace.syncLines(for: job)
        if workspace.activeTrajectory == id { workspace.activeTrajectory = workspace.trajectories.last?.id }
    }

    private func createCylinder(_ volume: DICOMVolume) {
        guard job.canClose, !workspace.loading, workspace.segmentationStatus == nil, modelReady,
              let diameter, let index = workspace.trajectories.firstIndex(where: { $0.id == workspace.activeTrajectory }),
              let alignment = workspace.alignment(for: job, side: modelSide) else { return }
        let points = workspace.trajectories[index].modelEndpoints(in: volume, using: alignment)
        let useSTEP = modelSide == .step || job.dicomFormatsShareCoordinates
            || workspace.alignment(for: job, side: .step) == alignment
        job.addDICOMCylinder(points, diameter: diameter, name: ui("Trajectory Cylinder %ld", index + 1),
                             importSTEP: useSTEP) { success in
            if success { openCAD() }
            else { buildError = cad.status ?? CADIssue.message("invalid") }
        }
    }

    private func windowField(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).font(.callout)
            Spacer()
            TextField(label, value: Binding(get: { value.wrappedValue }, set: {
                if $0.isFinite { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }
            }), format: .number.precision(.fractionLength(0)))
                .labelsHidden().frame(width: 77).multilineTextAlignment(.trailing)
        }
    }

    private func canUse(_ item: DICOMTool) -> Bool {
        guard item.drawsLine else { return true }
        return workspace.volume?.calibrated == true
            && (item != .trajectory || workspace.volume?.patientGeometry == true)
    }

    private func chooseTool(_ item: DICOMTool) {
        guard canUse(item) else { return }
        tool = item
        if item == .cursor { showCursor = true }
    }

    private func resetViews() {
        guard let volume = workspace.volume else { return }
        workspace.position = volume.size / SIMD3(repeating: 2)
        workspace.displayWindow = volume.window
        resetID = UUID()
    }

    private func undoLength() -> Bool {
        if tool == .trajectory, let last = workspace.trajectories.last {
            removeTrajectory(last.id)
            return true
        }
        guard !workspace.lengths.isEmpty else { return false }
        workspace.lengths.removeLast()
        workspace.syncLines(for: job)
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard workspace.volume != nil, !diameterFocused,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 12: chooseTool(.cursor)
        case 37: chooseTool(.length)
        case 17: chooseTool(.trajectory)
        case 115: resetViews()
        case 126, 116: workspace.step(activePlane, by: event.keyCode == 116 ? 10 : 1)
        case 125, 121: workspace.step(activePlane, by: event.keyCode == 121 ? -10 : -1)
        case 53:
            if focusedPlane != nil { focusedPlane = nil }
            else { chooseTool(.browse) }
        case 18, 19, 20: activePlane = [.axial, .coronal, .sagittal][Int(event.keyCode) - 18]; focusedPlane = activePlane
        default: return false
        }
        return true
    }
}

struct SurfaceReportView: View {
    let reports: [String: DICOMSegmentation.SurfaceReport]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ui("Surface report")).font(.headline)
            Text(ui("Original → layout triangles. STEP is fitted to the original surface."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(reports.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { name in
                        if let row = reports[name] {
                            HStack {
                                Text(name).bold()
                                Spacer()
                                if row.mask_errors < row.original_errors {
                                    Text(ui("Detail preserved")).foregroundStyle(.secondary)
                                        .help(ui("Voxel differences from mask · %ld → %ld", row.original_errors, row.mask_errors))
                                }
                                if row.clipped { Text(ui("Touches scan boundary")).foregroundStyle(.orange) }
                                if let n = row.components, n > 1 {
                                    Text(ui("%ld shells", n)).foregroundStyle(.orange)
                                } else if row.review == true {
                                    Text(ui("Check mesh")).foregroundStyle(.orange)
                                }
                                Text(row.seed_faces > 0 ? "\(row.faces) → \(row.seed_faces)" : ui("Original mesh"))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }.frame(height: min(320, CGFloat(reports.count) * 28 + 8))
        }.padding(16).frame(width: 410)
    }
}
