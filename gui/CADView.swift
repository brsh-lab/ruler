import AppKit
import UniformTypeIdentifiers
import SceneKit
import SwiftUI
import simd

private typealias CADState<Value> = SwiftUI.State<Value>

struct CADView: View {
    @ObservedObject var job: Conversion
    @ObservedObject var cad: CADWorkspace
    @ObservedObject var dicom: DICOMWorkspace
    @AppStorage(InterfaceLanguage.preference) private var language = InterfaceLanguage.english
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Tool {
        case select, split, rotate, patch, emboss, extrude, section, spray, sleeve, guide, subtract, fuse
        var followsSurface: Bool { self == .patch || self == .spray }
        var makesSolid: Bool { followsSurface || self == .extrude || self == .section || self == .sleeve || self == .guide || self == .emboss }
    }

    private struct TrimPlane: Identifiable {
        let id: UUID
        let name: String
        let plane: CADCutPlane
    }

    private struct ModelParameters: Equatable {
        var conform = true
        var thickness = 2.0
        var autoRim = true
        var smooth = true
        var smoothingMM = 2.0
        var roundUpper = true
        var rimLimit = 0.8
        var trim: UUID?
        var flip = false
        var keepCommon = false
    }
    private enum AxisChoice: Hashable {
        case none, body(Int), screw(UUID)
    }
    private struct GuideSettings: Equatable {
        var base: Int?
        var cylinder: Int?
        var screwID: UUID?
        var diameter = 8.0
        var automatic = true
        var bore = 4.0
        var height = 10.0
        var radius = 0.5
        var adaptive = true
        var reverse = false

        var dimensions: [Double] { [diameter, automatic ? 0 : bore, height, radius, reverse ? 1 : 0] }
        var valid: Bool {
            dimensions.allSatisfy(\.isFinite) && diameter > 0 && height > 0 && radius >= 0
                && (automatic || (bore > 0 && bore < diameter))
        }
    }
    @CADState private var labelSource: Int?
    @CADState private var labelTarget: Int?
    @CADState private var customSleeve = false
    @CADState private var quickSettings = GuideSettings()
    private var sleeveSettings: GuideSettings {
        if customSleeve { return quickSettings }
        var settings = GuideSettings()
        settings.diameter = max(settings.diameter, (quickScrew?.diameter ?? 0) + 4)
        settings.height = max(settings.height, parameters.thickness + 5)
        return settings
    }
    private var quickValid: Bool {
        guard let screw = quickScrew else { return false }
        let settings = sleeveSettings
        return settings.valid && (!settings.automatic || settings.diameter > screw.diameter)
    }
    @CADState private var previewIncludesSleeve = false
    @CADState private var guide = GuideSettings()
    private var quickScrew: ScrewTrajectory? { job.activeTrajectory?.screw }
    @CADState private var pickCylinder = false
    @CADState private var previewCamera: PreviewCamera.State?
    @CADState private var traceStarts: [Int] = []
    @CADState private var refreshPreview: Task<Void, Never>?
    private var shownScrews: [MeasureConstruction] { job.visibleTrajectories }
    private var plannedScrew: ScrewTrajectory? {
        shownScrews.first { $0.id == guide.screwID }?.screw
    }
    private var canStartGuide: Bool {
        visible.count >= 2 || (!visible.isEmpty && !shownScrews.isEmpty)
    }
    private var guideBodies: [CADBody] {
        guard let base = visible.first(where: { $0.id == guide.base }) else { return [] }
        if plannedScrew != nil { return [base] }
        guard let screw = visible.first(where: { $0.id == guide.cylinder }), base.id != screw.id else { return [] }
        return [base, screw]
    }

    private struct SleeveParameters: Equatable {
        var trajectory: UUID?
        var bore = 0.0
        var wall = 0.0
        var height = 0.0
        var offset = 0.0
        var overlap = 0.0
        var attached = false
        var relief: Int?
        var reverse = false

        var valid: Bool {
            [bore, wall, height, offset, overlap].allSatisfy(\.isFinite)
                && min(bore, wall, height) > 1e-5 && (!attached || overlap > 1e-5)
        }
    }

    private enum Pick { case position, surface }
    private struct Cached {
        let files: CADBody.Files
        let display: CADDisplay.Body
    }

    @CADState private var tool = Tool.select
    @CADState private var surfaceDraft: CADSurfaceDraft?
    @CADState private var flatSketch: CADSketch?
    @CADState private var confirmedSketches: [CADSketch] = []
    @CADState private var editingLastOutline = false
    @CADState private var sketchPlane: UUID?
    @CADState private var shapePreview: [CADOverlay.Surface] = []
    @CADState private var parameters = ModelParameters()
    @CADState private var sleeve = SleeveParameters()
    @CADState private var cuttingBodyID: Int?
    @CADState private var sectionID: UUID?
    @CADState private var brushSize = 6.0
    @CADState private var erasing = false
    @CADState private var orbitOnly = false
    @CADState private var paintStrokes: [CADPaintStroke] = []
    @CADState private var painting = false
    @CADState private var paintedSurface: CADOverlay.Surface?
    @CADState private var beforeSketchOrthographic: Bool?
    @CADState private var pick: Pick?
    private var selection: Set<Int> {
        get { job.selectedCADBodies }
        nonmutating set { if job.selectedCADBodies != newValue { job.selectedCADBodies = newValue } }
    }
    @CADState private var isolation: Set<Int>?
    @CADState private var selectedPlane: UUID?
    @CADState private var plane = MeasurePlane(name: "", points: [])
    @CADState private var anchor: SIMD3<Double>?
    @CADState private var normal = SIMD3<Double>(0, 0, 1)
    @CADState private var offset = 0.0
    @CADState private var pose = CADPose()
    @CADState private var drag: CADHandleDrag?
    @CADState private var dragOrigin = 0.0
    @CADState private var frame: PreviewMesh.Frame?
    @CADState private var cached: [Int: Cached] = [:]
    @CADState private var model: SCNNode?
    @CADState private var preparing = false
    @CADState private var viewLocked = false
    @CADState private var notice: String?
    @CADState private var aspect: CGFloat = 1
    @CADState private var pendingTransform: CADVisualTransform?
    @CADState private var motionSources: [Int: CADBody.Files] = [:]

    private var camera: PreviewCamera { job.modelingCamera }
    private var visible: [CADBody] { cad.bodies.filter(isVisible) }
    private var selected: [CADBody] { visible.filter { selection.contains($0.id) } }
    private var active: CADBody? { selected.count == 1 ? selected.first : nil }
    private var trajectories: [MeasureConstruction] { job.measurements.constructions.filter { $0.screw != nil } }
    private var sleeveTrajectory: ScrewTrajectory? { shownScrews.first { $0.id == sleeve.trajectory }?.screw }
    private var sleeveBase: CADBody? { sleeve.attached ? active : nil }
    private var sleeveRelief: CADBody? { visible.first { $0.id == sleeve.relief && $0.id != sleeveBase?.id } }
    private var sleeveReady: Bool {
        sleeve.valid && sleeveTrajectory != nil
            && (!sleeve.attached || sleeveBase != nil && (sleeve.relief == nil || sleeveRelief != nil))
    }
    private var sectionCut: CADRecordedCut? { cad.cuts.first { $0.id == sectionID } ?? cad.cuts.last }
    private var cutter: CADBody? { visible.first { $0.id == cuttingBodyID && $0.id != active?.id } }
    private var trimPlanes: [TrimPlane] {
        let recorded = cad.cuts.enumerated().map { index, cut in
            TrimPlane(id: cut.id, name: ui("Saved Cut %ld", index + 1), plane: cut.plane)
        }
        let measured = job.measurements.planes.compactMap { item -> TrimPlane? in
            guard let pose = item.geometry, let plane = CADCutPlane(origin: pose.center, normal: pose.normal) else { return nil }
            return TrimPlane(id: item.id, name: language.generatedName(item.name), plane: plane)
        }
        return recorded + measured
    }

    private var locked: Bool { !job.canEditBodies || cad.busy || preparing }
    private var coordinateFrame: PreviewMesh.Frame? { frame ?? job.measurementFrame }
    private var unitsPerScene: Double { Double(coordinateFrame?.diameter ?? 100) * 0.5 }
    private var brushRadius: Double? { brushSize.isFinite && brushSize >= 0.1 ? brushSize / 2 : nil }
    private var center: SIMD3<Double> {
        guard let bounds = CADBody.bounds(of: selected.isEmpty ? visible : selected) else { return .zero }
        return (bounds.low + bounds.high) * 0.5
    }

    private func isVisible(_ body: CADBody) -> Bool {
        !body.hidden && (isolation?.contains(body.id) ?? true)
    }

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geometry in
                viewport
                    .onChange(of: geometry.size, initial: true) { _, size in
                        aspect = max(1, size.width) / max(1, size.height)
                    }
            }
            WorkspaceInspectorRail {
                WorkspaceInspectorCard(initialHeight: min(190, CGFloat(cad.bodies.count + trajectories.count) * 30 + (trajectories.isEmpty ? 42 : 72)),
                                       resizable: true) {
                    layers
                }
                if tool != .select {
                    WorkspaceInspectorCard(resizable: true) {
                        toolControls
                    }
                    .disabled(locked)
                }
            }
            .frame(width: tool.followsSurface || tool == .guide || tool == .emboss ? 282 : 224)
        }
        .background(Palette.chrome)
        .background(BodyShortcuts(delete: deleteSelection, undo: undo, isolate: isolate, keyDown: handleKey))
        .onAppear {
            camera.reduceMotion = reduceMotion
            if !cad.initialized { addResults(all: true) }
        }
        .task(id: displayedBodies) { await updateScene() }
        .task(id: paintStrokes) { await updatePaintedSurface() }
        .task(id: cad.modelPreview) { await loadModelPreview() }
        .onChange(of: parameters) { old, updated in
            if old.smooth != updated.smooth { flatSketch?.smooth = updated.smooth }
            if tool.followsSurface { refreshAfterEdit() } else { discardModelPreview() }
        }
        .onChange(of: guide) { old, new in
            if old.base != new.base || old.cylinder != new.cylinder { discardModelPreview() }
            else if tool == .guide { refreshAfterEdit() }
        }
        .onChange(of: shownScrews) { _, screws in
            if !screws.contains(where: { $0.id == guide.screwID }) { guide.screwID = nil }
            if tool == .guide || (tool.followsSurface && previewIncludesSleeve) { discardModelPreview() }
        }
        .onChange(of: sectionID) { _, _ in discardModelPreview() }
        .onChange(of: sleeve) { _, _ in discardModelPreview() }
        .onChange(of: visible) { _, _ in if tool == .sleeve || tool == .guide || tool == .emboss { discardModelPreview() } }
        .onDisappear {
            releaseSketchView()
            camera.orientationLocked = false
            discardModelPreview()
        }
    }

    private var viewport: some View {
        return ZStack(alignment: .bottom) {
            QuadPreview(model: model, showEdges: false, camera: camera, selection: selection,
                        partName: nil, isResult: true, deviation: [:], select: select, rename: { _, _ in },
                        bodyColors: constructionColors, presentation: true, measurePick: pick == nil || locked ? nil : pickOnBody,
                        measureOverlay: markupOverlay,
                        emptyMeasurePick: pick == .position && !locked ? { anchor = world($0); pick = nil } : nil,
                        constructionPick: !locked && cad.modelPreview == nil && (tool == .select || tool == .guide) ? pickScrew : nil,
                        cadOverlay: overlay, cadPointer: locked ? nil : handlePointer, cadNavigation: true,
                        cadTrace: tool.followsSurface && !locked && cad.modelPreview == nil ? traceSurface : nil,
                        paperFrame: coordinateFrame)
            OrientationCube(camera: camera, usesNumberKeys: false)
                .frame(width: 84, height: 84).padding(7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            if cad.bodies.isEmpty && !tool.makesSolid && !locked {
                VStack(spacing: 10) {
                    Text(ui("No bodies in CAD")).foregroundStyle(Color(nsColor: DraftingPaper.ink))
                    if job.hasOriginalSTL { Text(ui("In Measurements, choose STL → STEP to convert bodies.")) }
                    if !job.cadResults(preferSelection: false).isEmpty {
                        Button(ui("Restore STEP from measurements")) { addResults(all: true) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button(ui("Add STEP to this scene…"), action: appendSTEP).buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(spacing: 6) {
                if let status {
                    HStack(spacing: 7) {
                        if locked && (preparing || cad.busy) { ProgressView().controlSize(.small) }
                        Text(status).font(.callout).lineLimit(2)
                        if cad.busy {
                            Button(ui("Cancel"), action: cad.cancel).buttonStyle(.plain)
                        } else if job.canCancel {
                            Button(ui("Stop"), action: job.cancel).buttonStyle(.plain)
                        } else if cad.needsRuntime {
                            Button(ui("Choose Python…"), action: chooseRuntime)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
                }
                if tool == .spray { brushDock } else { dock }
            }
            .padding(.horizontal, 10).padding(.bottom, 11)
        }
        .clipped()
    }

    private var status: String? {
        if cad.busy { return cad.status }
        if job.running || (cad.bodies.isEmpty && job.status != nil) { return job.displayStatus }
        if preparing { return ui("Loading CAD preview…") }
        if let notice { return notice }
        if let status = cad.status { return status }
        if let actual = cad.junctionRadius {
            if actual > 0 { return ui("Junction fillet · R %.2f mm", actual) }
            return ui("Preview without junction fillet · check before adding")
        }
        if missingRim { return ui("Part of the rim could not be rounded. Inspect the preview.") }
        if let modelPreview = cad.modelPreview {
            if shapePreview.isEmpty { return ui("Loading CAD preview…") }
            return modelPreview.count == 1 ? ui("Review the solid preview · Return to add · Esc to dismiss")
                : ui("Review the pieces · Return to add · Esc to dismiss")
        }
        if tool == .guide {
            if !guideBodies.isEmpty { return ui("Check the direction and dimensions · Return to preview") }
            return ui(pickCylinder ? "Click the screw cylinder or choose it from the list." : "Click the guide body or choose it from the list.")
        }
        if tool == .sleeve {
            return sleeve.attached ? ui("Select the guide body and set the sleeve dimensions.")
                : ui("Choose a screw trajectory and set the sleeve dimensions.")
        }
        if tool == .emboss { return ui("Click the vertebra, then its guide.") }
        if tool == .patch { return ui("Outline the contact area · Return to preview") }
        if tool == .spray && orbitOnly { return ui("Orbit active · select Brush to continue") }
        if tool == .spray { return ui("Paint the contact area · Option-drag to orbit · Return to preview") }
        if tool == .extrude {
            return flatSketch == nil ? ui("Add another outline or preview the solid.")
                : ui("Draw an outline · Return to close and confirm it")
        }
        if tool == .subtract { return ui("Select the target body, then choose the cutter") }
        if tool == .fuse {
            return selected.count == 2 ? ui("Enter to unite the two selected bodies")
                : ui("Select two bodies using Shift")
        }
        if pick == .surface { return ui("Click the surface to orient the cutting plane. Esc to cancel.") }
        if pick == .position { return ui("Click to position the reference point. Esc to cancel.") }
        if tool == .split && active == nil { return ui("Select one body to split.") }
        if tool == .rotate && selected.isEmpty { return ui("Select bodies. Hold Shift to add to the selection.") }
        if tool == .rotate { return ui("Drag a ring to rotate. Return to apply.") }
        return nil
    }

    private var brushDock: some View {
        WorkspaceDock {
            if cad.modelPreview == nil {
                Button(ui("Brush"), systemImage: "paintbrush.pointed") { orbitOnly = false; erasing = false }
                    .buttonStyle(MatteButtonStyle(highlighted: !orbitOnly && !erasing))
                Button(ui("Eraser"), systemImage: "eraser") { orbitOnly = false; erasing = true }
                    .buttonStyle(MatteButtonStyle(highlighted: !orbitOnly && erasing))
                Button(ui("Orbit"), systemImage: "rotate.3d") { orbitOnly.toggle() }
                    .buttonStyle(MatteButtonStyle(highlighted: orbitOnly)).help(ui("Orbit without painting"))
                Divider().frame(height: 18)
                dockButton("Undo Stroke", "arrow.uturn.backward") { undoLastStroke() }.disabled(paintStrokes.isEmpty)
                Button(ui("Build guide preview")) { previewModel() }
                    .buttonStyle(.borderedProminent).disabled(!paintStrokes.contains { !$0.erase })
                dockButton("Cancel", "xmark") { reset(.select) }
            } else {
                if let area = cad.contactArea {
                    Text(ui("Contact · %.1f mm²", area)).font(.callout).monospacedDigit()
                }
                Button(ui("Edit area")) { discardModelPreview() }.buttonStyle(MatteButtonStyle())
                Button(ui("Create guide"), action: confirmModel).buttonStyle(.borderedProminent).disabled(shapePreview.isEmpty)
            }
        }.disabled(locked)
    }

    private var dock: some View {
        WorkspaceDock {
            dockButton("Select", "cursorarrow", tool == .select) { start(.select) }
            dockButton("Split Body", "square.split.diagonal", tool == .split) { start(.split) }
                .disabled(visible.isEmpty)
            dockButton("Rotate Bodies (R)", "rotate.right", tool == .rotate) { start(.rotate) }
                .disabled(visible.isEmpty)
            dockButton("Guide Surface", "paintbrush.pointed", tool.followsSurface) { start(.spray) }
                .disabled(visible.isEmpty)
            dockButton("Emboss body name", "textformat", tool == .emboss) { start(.emboss) }
                .disabled(visible.count < 2)
            dockButton("Make sleeve", "circle.circle", tool == .guide) { start(.guide) }
                .disabled(!canStartGuide)
            Menu {
                Button(ui("Emboss body name"), systemImage: "textformat") { start(.emboss) }.disabled(visible.count < 2)
                Button(ui("Sleeve from Cylinder"), systemImage: "circle.circle") { start(.guide) }.disabled(!canStartGuide)
                Button(ui("Surface Patch"), systemImage: "pencil.and.outline") { start(.patch) }.disabled(visible.isEmpty)
                Button(ui("Sketch and Extrude"), systemImage: "square.3.layers.3d.top.filled") { start(.extrude) }
                Button(ui("Paint on Surface"), systemImage: "paintbrush.pointed") { start(.spray) }.disabled(visible.isEmpty)
                Button(ui("Solid from Cut"), systemImage: "square.split.diagonal") { start(.section) }.disabled(cad.cuts.isEmpty)
                Button(ui("Sleeve Along Trajectory"), systemImage: "circle.circle") { start(.sleeve) }
                    .disabled(trajectories.isEmpty)
                Button(ui("Unite Bodies"), systemImage: "plus.square.on.square") { start(.fuse) }.disabled(visible.count < 2)
                Button(ui("Subtract"), systemImage: "minus.square.on.square") { start(.subtract) }.disabled(visible.count < 2)
            } label: {
                Label(ui("Modeling"), systemImage: "cube.transparent")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(ui("Modeling"))
            Divider().frame(height: 19)
            dockButton("Lock Camera", viewLocked ? "lock" : "lock.open", viewLocked) { toggleCameraLock() }
                .help(ui("Lock Camera") + " · " + ui("Space"))
                .disabled(beforeSketchOrthographic != nil)
            dockButton("Fit All", "viewfinder") { fit() }.disabled(model == nil)
            dockButton("Save Project", "square.and.arrow.down") { afterRotation { job.saveProject() } }
                .disabled(!job.canSaveProject)
            Menu {
                Button(ui("Export Selected STEP")) { afterRotation { export(selected) } }.disabled(selected.isEmpty)
                Button(ui("Export All STEP")) { afterRotation { export(cad.bodies) } }.disabled(cad.bodies.isEmpty)
                Divider()
                Button(ui("Export Selected STL…")) {
                    afterRotation { job.exportMeshFiles(selected.map(\.files.mesh)) }
                }.disabled(selected.isEmpty)
            } label: {
                Label(ui("Export STEP"), systemImage: "square.and.arrow.up")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(ui("Export STEP"))
        }
        .labelStyle(.iconOnly)
        .disabled(locked)
    }

    private func dockButton(_ title: String, _ icon: String, _ active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(ui(title), systemImage: icon, action: action)
            .buttonStyle(MatteButtonStyle(highlighted: active, compact: true))
            .help(ui(title))
    }

    private var toolControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            if tool == .split {
                Text(ui("Cutting Plane")).font(.headline)
                if job.measurements.planes.contains(where: { $0.geometry != nil }) {
                    Picker(ui("Cutting Plane"), selection: $selectedPlane) {
                        Text(ui("Custom Plane")).tag(UUID?.none)
                        ForEach(job.measurements.planes.filter { $0.geometry != nil }) { item in
                            Text(language.generatedName(item.name)).tag(Optional(item.id))
                        }
                    }
                    .labelsHidden()
                    .onChange(of: selectedPlane) { _, _ in anchor = nil; offset = 0; pose = CADPose() }
                }
                HStack(spacing: 5) {
                    dockButton("Pick Surface", "scope", pick == .surface) { pick = .surface }
                        .disabled(visible.isEmpty)
                    dockButton("Set Position", "location", pick == .position) { pick = .position }
                        .disabled(active == nil)
                }
                .labelStyle(.iconOnly)
                number("Offset", value: $offset, unit: ui("mm"))
                Button(ui("Split Body"), action: submit).buttonStyle(.borderedProminent)
                    .disabled(cuttingPlane == nil)
            } else if tool == .emboss {
                Text(ui("Emboss body name")).font(.headline)
                Text(ui("Click the vertebra, then its guide.")).font(.caption)
                if let source = visible.first(where: { $0.id == labelSource }) {
                    Label(source.name, systemImage: "textformat")
                }
                if let target = visible.first(where: { $0.id == labelTarget }) {
                    Label(target.name, systemImage: "cube")
                    modelPreviewButtons(disabled: false)
                }
                Button(ui("Choose again")) {
                    discardModelPreview()
                    labelSource = nil
                    labelTarget = nil
                    selection = []
                }
            } else if tool == .guide { guideControls } else if tool == .sleeve {
                sleeveControls
            } else if tool.makesSolid {
                modelingControls
            } else if tool == .subtract {
                Text(ui("Subtract")).font(.headline)
                if let active { Text(active.name).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Picker(ui("Cutter"), selection: $cuttingBodyID) {
                    Text(ui("Choose…")).tag(Int?.none)
                    ForEach(visible.filter { $0.id != active?.id }) { body in
                        Text(body.name).tag(Optional(body.id))
                    }
                }
                .disabled(active == nil)
                Button(ui("Subtract"), action: submit).buttonStyle(.borderedProminent)
                    .disabled(active == nil || cutter == nil)
            } else if tool == .fuse {
                Text(ui("Unite Bodies")).font(.headline)
                if selected.count == 2 {
                    ForEach(selected) { body in Text(body.name).font(.callout).lineLimit(1) }
                }
                Button(ui("Unite"), action: submit).buttonStyle(.borderedProminent)
                    .disabled(selected.count != 2)
            } else {
                Text(ui("Rotate")).font(.headline)
                Picker(ui("Axis"), selection: Binding(
                    get: { if case .ring(let axis) = pose.handle { return axis }; return .z },
                    set: { pose.begin(.ring($0)) }
                )) {
                    ForEach(CADAxis.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 90)
                number("Angle", value: Binding(
                    get: { pose.amount },
                    set: { if pose.handle == nil { pose.begin(.ring(.z)) }; pose.amount = $0 }
                ), unit: "°")
                dockButton("Set Pivot", "scope", pick == .position) { pick = .position }.disabled(selected.isEmpty)
                Button(ui("Rotate"), action: submit).buttonStyle(.borderedProminent)
                    .disabled(!pose.hasRotation || selected.isEmpty)
            }
        }
    }

    private var modelingControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            if tool.followsSurface {
                surfaceHeader
                if tool != .spray {
                    DisclosureGroup(ui("Advanced settings")) { rimControls; trimControls }
                    quickSleeveControls
                }
            }
            switch tool {
            case .extrude: sketchControls
            case .section:
                Text(ui("Solid from Cut")).font(.headline)
                Picker(ui("Cut"), selection: $sectionID) {
                    ForEach(Array(cad.cuts.enumerated()), id: \.element.id) { index, cut in
                        Text(ui("Saved Cut %ld", index + 1)).tag(Optional(cut.id))
                    }
                }
                if let cut = sectionCut {
                    Text(cut.source.name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                number("Thickness", value: $parameters.thickness, unit: ui("mm"))
                Toggle(ui("Flip Cut Side"), isOn: $parameters.flip)
                modelPreviewButtons(disabled: sectionCut == nil)
            case .spray:
                number("Brush Diameter", value: $brushSize, unit: ui("mm"))
                Slider(value: Binding(
                    get: { brushRadius == nil ? 0.1 : min(50, brushSize) },
                    set: { brushSize = $0 }
                ), in: 0.1...50, step: 0.1) {
                    Text(ui("Brush Diameter"))
                }
                .labelsHidden()
                if cad.modelPreview == nil {
                    HStack {
                        Text(ui("Strokes: %ld", paintStrokes.count)).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(ui("Undo Stroke"), systemImage: "arrow.uturn.backward", action: undoLastStroke)
                            .labelStyle(.iconOnly).help(ui("Undo Stroke")).disabled(paintStrokes.isEmpty)
                        Button(ui("Clear")) { clearDraft() }.disabled(paintStrokes.isEmpty)
                    }
                }
                Divider()
                number("Thickness", value: $parameters.thickness, unit: ui("mm"))
                DisclosureGroup(ui("Advanced settings")) {
                    Picker(ui("Fit"), selection: $parameters.conform) {
                        Text(ui("On surface")).tag(true)
                        Text(ui("Projection")).tag(false)
                    }.pickerStyle(.segmented).labelsHidden().disabled(!paintStrokes.isEmpty)
                    rimControls
                    if !trimPlanes.isEmpty { trimControls }
                }
                if let area = cad.contactArea {
                    Label(ui("Contact · %.1f mm²", area), systemImage: "square.on.square")
                        .font(.callout).monospacedDigit().foregroundStyle(Palette.accent)
                }
                modelPreviewButtons(disabled: !paintStrokes.contains { !$0.erase })
                if !shownScrews.isEmpty {
                    Divider()
                    quickSleeveControls
                }
            default:
                Text(ui("Points: %ld", surfaceDraft?.points.count ?? 0)).font(.caption).foregroundStyle(.secondary)
                number("Thickness", value: $parameters.thickness, unit: ui("mm"))
                if let area = cad.contactArea { Text(ui("Contact · %.1f mm²", area)).font(.caption) }
                if tool == .patch {
                    Toggle(ui("Smooth Outline"), isOn: $parameters.smooth)
                    if parameters.smooth {
                        Text(ui("Smoothing · %.1f mm", parameters.smoothingMM)).font(.caption).monospacedDigit()
                        Slider(value: $parameters.smoothingMM, in: 0.3...5, step: 0.1)
                            .accessibilityLabel(ui("Smooth Outline"))
                    }
                }
                modelPreviewButtons(disabled: (surfaceDraft?.points.count ?? 0) < 3)
                if cad.modelPreview == nil {
                    HStack {
                        Button(ui("Undo Stroke"), action: undoTrace).disabled(traceStarts.isEmpty)
                        Button(ui("Clear Outline")) { clearDraft() }.disabled(surfaceDraft == nil)
                    }
                }
            }
        }
    }

    private var sketchControls: some View {
        Group {
            Text(ui("Sketch and Extrude")).font(.headline)
            let planes = job.measurements.planes.filter { $0.geometry != nil }
            if !planes.isEmpty {
                Picker(ui("Sketch Plane"), selection: $sketchPlane) {
                    Text(ui("Current View")).tag(UUID?.none)
                    ForEach(planes) { plane in
                        Text(language.generatedName(plane.name)).tag(Optional(plane.id))
                    }
                }
                .disabled(flatSketch?.points.isEmpty == false || cad.modelPreview != nil)
                .onChange(of: sketchPlane) { _, _ in if flatSketch != nil { startSketch() } }
            }
            if !confirmedSketches.isEmpty {
                Text(ui("Confirmed outlines: %ld", confirmedSketches.count))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let flatSketch {
                Toggle(ui("Smooth Outline"), isOn: $parameters.smooth)
                HStack {
                    Button(ui("Confirm Outline"), action: confirmOutline).buttonStyle(.borderedProminent)
                        .disabled(flatSketch.points.count < 3)
                    Button(ui("Clear")) { clearDraft() }.disabled(flatSketch.points.isEmpty)
                }
                if !confirmedSketches.isEmpty {
                    Button(ui("Discard Draft"), action: discardOutline)
                }
            } else {
                if cad.modelPreview == nil {
                    Button(ui("New Outline"), action: startSketch).disabled(confirmedSketches.count >= 8)
                    Button(ui("Edit Last Outline"), action: editLastOutline).disabled(confirmedSketches.isEmpty)
                }
                number("Depth", value: $parameters.thickness, unit: ui("mm"))
                if confirmedSketches.count > 1 {
                    Picker(ui("Result"), selection: $parameters.keepCommon) {
                        Text(ui("Split by Outlines")).tag(false)
                        Text(ui("Keep Intersection")).tag(true)
                    }
                }
                modelPreviewButtons(disabled: confirmedSketches.isEmpty)
            }
        }
    }

    @ViewBuilder private var quickSleeveControls: some View {
        if !shownScrews.isEmpty {
            if shownScrews.count > 1 {
                Picker(ui("Trajectory"), selection: $job.selectedTrajectoryID) {
                    Text(ui("Choose…")).tag(UUID?.none)
                    ForEach(shownScrews) { item in
                        Text(item.screw?.name ?? "").tag(Optional(item.id))
                    }
                }
            }
            if let screw = quickScrew {
                VStack(alignment: .leading, spacing: 6) {
                    Label(ui("%@ · Ø %.2f mm", screw.name, screw.diameter), systemImage: "link")
                        .font(.caption).lineLimit(1)
                    Toggle(ui("Custom sleeve dimensions"), isOn: Binding(
                        get: { customSleeve }, set: { enabled in
                            if enabled {
                                quickSettings = sleeveSettings
                                quickSettings.bore = screw.diameter
                                quickSettings.automatic = false
                            }
                            customSleeve = enabled
                        }))
                    if customSleeve {
                        number("Outer diameter", value: $quickSettings.diameter, unit: ui("mm"))

                        if !quickSettings.automatic { number("Bore Diameter", value: $quickSettings.bore, unit: ui("mm")) }
                        number("Channel height", value: $quickSettings.height, unit: ui("mm"))
                        Toggle(ui("Automatic fillet"), isOn: $quickSettings.adaptive)
                        if !quickSettings.adaptive { number("Junction radius", value: $quickSettings.radius, unit: ui("mm")) }
                    } else {
                        Text(ui("Outer Ø %.2f · height %.2f mm · auto fillet", sleeveSettings.diameter, sleeveSettings.height))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if tool == .spray && brushSize < sleeveSettings.diameter && cad.modelPreview == nil {
                        Text(ui("Cover the full sleeve footprint around the axis.")).font(.caption).foregroundStyle(.secondary)
                    }
                    if !quickValid {
                        Text(ui("Check dimensions. The bore must be smaller than the outer diameter."))
                            .foregroundStyle(.orange).font(.caption)
                    }
                    if previewIncludesSleeve, let d = cad.guideDimensions, d.count == 9 {
                        Text(ui("Guide %.2f · projection %.2f mm", d[0], d[1])).font(.caption)
                    }
                }
                .onChange(of: sleeveSettings) { _, _ in
                    if previewIncludesSleeve { refreshAfterEdit() }
                }
            }
            Button(ui("Make guide with sleeve")) { previewModel(includeSleeve: true) }
                .onChange(of: job.selectedTrajectoryID) { _, _ in
                    if previewIncludesSleeve { discardModelPreview() }
                }
                .disabled(!quickValid || (tool == .spray
                    ? !paintStrokes.contains { !$0.erase } : (surfaceDraft?.points.count ?? 0) < 3))
        }
    }

    private var missingRim: Bool {
        tool.followsSurface && parameters.roundUpper && cad.rimRadii?.contains(0) == true
    }

    private var rimControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(ui("Round upper rim"), isOn: $parameters.roundUpper)
            if parameters.roundUpper {
                Toggle(ui("Soften high edges automatically"), isOn: $parameters.autoRim)
                if !parameters.autoRim {
                    Text(ui("Maximum radius · %.2f mm", parameters.rimLimit)).font(.caption).monospacedDigit()
                    Slider(value: $parameters.rimLimit, in: 0.05...3, step: 0.05)
                        .accessibilityLabel(ui("Maximum radius"))
                }
                if missingRim {
                    Text(ui("Part of the rim could not be rounded. Inspect the preview."))
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if let radii = cad.rimRadii, let radius = radii.min() {
                    Text(ui("Minimum applied radius · %.3f mm", radius)).font(.caption).monospacedDigit()
                }
            }
        }
    }

    private var surfaceHeader: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(ui("Guide Surface")).font(.headline)
            Picker(ui("Method"), selection: Binding(get: { tool }, set: start)) {
                Text(ui("Brush")).tag(Tool.spray)
                Text(ui("Outline")).tag(Tool.patch)
            }.labelsHidden().pickerStyle(.segmented).disabled(surfaceDraft != nil)
            Label(surfaceDraft?.source.name ?? ui("Select the contact area directly on the bone"), systemImage: "scope")
                .lineLimit(1).font(.callout)

        }
    }

    private var guideControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(ui("Make sleeve")).font(.headline)
            if guideBodies.isEmpty || plannedScrew == nil {
                bodyRow(false)
                bodyRow(true)
            } else if let base = guideBodies.first {
                Label(base.name, systemImage: "cube").lineLimit(1)
            }
            if let screw = plannedScrew {
                Label(ui("From markup · Ø %.2f × %.2f mm", screw.diameter, screw.length),
                      systemImage: "link").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if plannedScrew == nil {
                Toggle(ui("Use cylinder diameter for bore"), isOn: $guide.automatic)
            }
            if !guide.automatic { number("Bore Diameter", value: $guide.bore, unit: ui("mm")) }
            number("Outer diameter", value: $guide.diameter, unit: ui("mm"))
            number("Channel height", value: $guide.height, unit: ui("mm"))
            Text(ui("Measured along the axis from the inner face, including the guide."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(ui("Advanced")) {
                if plannedScrew != nil && !guideBodies.isEmpty { bodyRow(false); bodyRow(true) }
                Toggle(ui("Reverse Direction"), isOn: $guide.reverse)
                Toggle(ui("Automatic fillet"), isOn: $guide.adaptive)
                if !guide.adaptive { number("Junction radius", value: $guide.radius, unit: ui("mm")) }
            }
            if !guide.valid {
                Text(ui("Check dimensions. The bore must be smaller than the outer diameter."))
                    .foregroundStyle(.orange).font(.caption)
            }
            if let d = cad.guideDimensions, d.count == 9 {
                VStack(alignment: .leading, spacing: 4) {
                    Label(ui("One solid · through bore"), systemImage: "checkmark.circle")
                    Text(ui("Guide %.2f · projection %.2f mm", d[0], d[1]))
                    Text(ui("Bore Ø %.2f mm", d[2]))
                }.font(.callout).monospacedDigit().padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }
            modelPreviewButtons(disabled: !guide.valid || guideBodies.isEmpty)
        }
    }

    private func bodyRow(_ cylinder: Bool) -> some View {
        let title = ui(cylinder ? "2 · Screw or cylinder" : "1 · Guide body")
        let current: AxisChoice = cylinder
            ? guide.screwID.map(AxisChoice.screw) ?? guide.cylinder.map(AxisChoice.body) ?? .none
            : guide.base.map(AxisChoice.body) ?? .none
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack {
                Picker(title, selection: Binding(get: { current }, set: { choice in
                    switch choice {
                    case .none: assignBody(nil, cylinder)
                    case .body(let id): assignBody(id, cylinder)
                    case .screw(let id): pickScrew(id, false)
                    }
                })) {
                    Text(ui("Choose…")).tag(AxisChoice.none)
                    if cylinder {
                        ForEach(shownScrews) { item in
                            if let screw = item.screw {
                                Text(ui("%@ · Ø %.2f mm", screw.name, screw.diameter)).tag(AxisChoice.screw(item.id))
                            }
                        }
                    }
                    ForEach(visible) { body in
                        Text(body.name + " · #\(body.id)").tag(AxisChoice.body(body.id))
                    }
                }.labelsHidden()
                Button { pickCylinder = cylinder } label: { Image(systemName: "scope") }
                    .buttonStyle(MatteButtonStyle(highlighted: pickCylinder == cylinder, compact: true))
                    .help(title)
            }
        }
    }

    private func assignBody(_ id: Int?, _ cylinder: Bool) {
        if cylinder {
            guide.screwID = nil
            if id == guide.base { guide.base = nil }
            guide.cylinder = id
        } else {
            if id == guide.cylinder { guide.cylinder = nil }
            guide.base = id
        }
        pickCylinder = guide.base != nil && guide.screwID == nil
        selection = Set([guide.base, guide.cylinder].compactMap { $0 })
    }

    private var sleeveControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ui("Sleeve Along Trajectory")).font(.headline)
            Picker(ui("Trajectory"), selection: $sleeve.trajectory) {
                Text(ui("Choose…")).tag(UUID?.none)
                ForEach(shownScrews) { item in
                    if let trajectory = item.screw { Text(trajectory.name).tag(Optional(item.id)) }
                }
            }
            number("Bore Diameter", value: $sleeve.bore, unit: ui("mm"))
            number("Wall Thickness", value: $sleeve.wall, unit: ui("mm"))
            number("Sleeve Height", value: $sleeve.height, unit: ui("mm"))
            number("Offset", value: $sleeve.offset, unit: ui("mm"))
            Toggle(ui("Reverse Direction"), isOn: $sleeve.reverse)
            Toggle(ui("Join to Guide Body"), isOn: $sleeve.attached)
            if sleeve.attached {
                Text(sleeveBase?.name ?? ui("Select one guide body")).font(.caption).foregroundStyle(.secondary)
                number("Overlap", value: $sleeve.overlap, unit: ui("mm"))
                Picker(ui("Relief Body"), selection: $sleeve.relief) {
                    Text(ui("None")).tag(Int?.none)
                    ForEach(visible.filter { $0.id != sleeveBase?.id }) { body in
                        Text(body.name).tag(Optional(body.id))
                    }
                }
            }
            modelPreviewButtons(disabled: !sleeveReady)
        }
    }

    @ViewBuilder private var trimControls: some View {
        if !trimPlanes.isEmpty {
            Picker(ui("Trim to Plane"), selection: $parameters.trim) {
                Text(ui("No Plane Trim")).tag(UUID?.none)
                ForEach(trimPlanes) { plane in Text(plane.name).tag(Optional(plane.id)) }
            }
            if parameters.trim != nil { Toggle(ui("Flip Cut Side"), isOn: $parameters.flip) }
        }
    }

    private func modelPreviewButtons(disabled: Bool) -> some View {
        HStack {
            if let preview = cad.modelPreview {
                Button(ui(tool.followsSurface ? "Create guide" : tool == .emboss ? "Apply label" : tool == .guide || tool == .sleeve && sleeve.attached ? "Apply Sleeve" : preview.count == 1 ? "Add Solid" : "Add Pieces"),
                       action: confirmModel)
                    .buttonStyle(.borderedProminent).disabled(shapePreview.isEmpty)
                Button(ui("Cancel"), action: discardModelPreview)
            } else {
                Button(ui(tool.followsSurface ? "Build guide preview" : "Preview"), action: previewModel).buttonStyle(.borderedProminent).disabled(disabled)
            }
        }
    }

    private var constructionColors: [Int: BodyColor] {
        guard tool == .subtract, let active else { return [:] }
        var colors = [active.id: BodyColor(red: 0.30, green: 0.59, blue: 0.88)]
        if let cutter { colors[cutter.id] = BodyColor(red: 0.87, green: 0.29, blue: 0.25) }
        return colors
    }

    private func number(_ title: String, value: Binding<Double>, unit: String) -> some View {
        HStack(spacing: 4) {
            Text(ui(title)).foregroundStyle(.secondary)
            TextField(ui(title), value: value, format: .number.precision(.fractionLength(0...3))).frame(width: 54)
            Text(unit).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private func deleteSelection() -> Bool {
        guard tool == .select else { return false }
        return removeBodies(Set(selected.map(\.id)))
    }

    @discardableResult
    private func removeBodies(_ ids: Set<Int>) -> Bool {
        guard !locked, cad.bodies.contains(where: { ids.contains($0.id) }) else { return false }
        reset(.select)
        guard cad.remove(ids) else { return false }
        selection.subtract(ids)
        if let isolated = isolation {
            let remaining = isolated.subtracting(ids)
            isolation = remaining.isEmpty ? nil : remaining
        }
        if cad.bodies.isEmpty { frame = nil }
        return true
    }

    private func appendSTEP() {
        guard !locked else { return }
        let panel = NSOpenPanel()
        panel.title = ui("Add STEP to this scene…")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let additions = ModelFileFilter(["step", "stp"]).choose(in: panel)
            .map { CADRequest.Input($0.deletingPathExtension().lastPathComponent, $0) }
        guard !additions.isEmpty else { return }
        let previous = Set(cad.bodies.map(\.id))
        reset(.select)
        isolation = nil
        cad.apply(.init(action: .add, inputs: additions)) { success in
            if success { selection = Set(cad.bodies.map(\.id)).subtracting(previous) }
        }
    }

    private func pickScrew(_ id: UUID, _ extending: Bool) {
        guard !locked, shownScrews.contains(where: { $0.id == id }) else { return }
        if tool != .guide { reset(.guide) }
        if tool == .guide { discardModelPreview() }
        job.selectedTrajectoryID = id
        guide.screwID = id
        if let screw = plannedScrew {
            guide.bore = screw.diameter
            guide.diameter = max(guide.diameter, screw.diameter + 2)
            guide.automatic = false
        }
        guide.cylinder = nil
        selection = Set([guide.base].compactMap { $0 })
        pickCylinder = guide.base != nil && guide.screwID == nil
        notice = nil
    }

    private var markupLayers: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(ui("Markup screws"), systemImage: "link").font(.caption).foregroundStyle(.secondary)
            ForEach(trajectories) { item in
                if let screw = item.screw {
                    HStack {
                        Button { pickScrew(item.id, false) } label: {
                            Text(ui("%@ · Ø %.2f mm", screw.name, screw.diameter))
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }.disabled(item.hidden).help(ui("Sleeve from Cylinder"))
                        Button {
                            if let i = job.measurements.constructions.firstIndex(where: { $0.id == item.id }) {
                                job.measurements.constructions[i].hidden.toggle()
                                if job.selectedTrajectoryID == item.id { job.selectedTrajectoryID = nil }
                            }
                        } label: {
                            Image(systemName: item.hidden ? "eye.slash" : "eye")
                        }.accessibilityLabel(ui(item.hidden ? "Show" : "Hide"))
                    }.buttonStyle(.plain).font(.callout).padding(5)
                        .background(tool == .guide && guide.screwID == item.id ? Palette.accent.opacity(0.19) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
    }

    private var layers: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(ui("CAD Bodies")).font(.headline)
                Spacer()
                Button(ui("Add STEP to this scene…"), systemImage: "plus", action: appendSTEP)
                    .labelStyle(.iconOnly).buttonStyle(.plain).help(ui("Add STEP to this scene…"))
                Button(ui("Undo"), systemImage: "arrow.uturn.backward") { _ = undo() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).help(ui("Undo") + " (⌘Z)")
                    .disabled(!cad.canUndo && tool == .select)
                Button(ui("Show All"), systemImage: "eye") {
                    afterRotation {
                        isolation = nil
                        for i in job.measurements.constructions.indices where job.measurements.constructions[i].screw != nil && job.measurements.constructions[i].hidden {
                            job.measurements.constructions[i].hidden = false
                        }
                        cad.showAll()
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).help(ui("Show All"))
            }
            if !trajectories.isEmpty { markupLayers }
            VStack(spacing: 3) {
                ForEach(cad.bodies) { body in
                    HStack(spacing: 5) {
                        Button {
                            let shift = NSEvent.modifierFlags.contains(.shift)
                            select([body.id], shift, shift)
                        } label: {
                            Label(body.name, systemImage: "cube").lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain).disabled(!isVisible(body)).help(body.name)
                        Button {
                            afterRotation { cad.toggleVisibility(body.id) }
                        } label: {
                            Image(systemName: isVisible(body) ? "eye" : "eye.slash")
                        }
                        .buttonStyle(.plain).disabled(isolation != nil)
                        .accessibilityLabel(ui(body.hidden ? "Show" : "Hide"))
                        Button {
                            removeBodies([body.id])
                        } label: {
                            Image(systemName: "trash").frame(width: 18, height: 16).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(ui("Delete %@", body.name))
                        .help(ui("Delete %@", body.name))
                    }
                    .contextMenu {
                        Button(ui("Delete %@", body.name), role: .destructive) { removeBodies([body.id]) }
                        if selection.contains(body.id), selected.count > 1 {
                            Button(ui("Delete %ld", selected.count), role: .destructive) { removeBodies(Set(selected.map(\.id))) }
                        }
                    }
                    .font(.callout).padding(6)
                    .background(selection.contains(body.id) ? Palette.accent.opacity(0.19) : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
        .disabled(locked)
    }

    private var cuttingPlane: (point: SIMD3<Double>, normal: SIMD3<Double>)? {
        guard tool == .split, active != nil, offset.isFinite else { return nil }
        let saved = job.measurements.planes.first { $0.id == selectedPlane }?.geometry
        let direction = pose.rotation.act(saved?.normal ?? normal)
        return ((anchor ?? saved?.center ?? center) + direction * offset, direction)
    }

    private var markupOverlay: MeasureOverlay? {
        guard let frame = coordinateFrame else { return splitOverlay }
        let screws = shownScrews.filter { tool != .guide || shapePreview.isEmpty || $0.id != guide.screwID }
        guard !screws.isEmpty else { return splitOverlay }
        var state = splitOverlay ?? MeasureOverlay(measurements: Measurements(), draft: [], frame: frame,
                                                  selected: [], gizmo: nil, language: language)
        state.measurements.constructions = screws.map { item in
            var shown = item
            shown.hidden = false
            return shown
        }
        state.pickScrewCylinder = true
        if tool == .guide, let id = guide.screwID { state.selectedConstructions = [id] }
        return state
    }

    private var splitOverlay: MeasureOverlay? {
        guard let frame, let cuttingPlane, let active, let bounds = CADBody.bounds(of: [active]),
              let surface = MeasureSurface(anchor: MeasurePoint(body: active.id, position: cuttingPlane.point),
                    normal: cuttingPlane.normal, preferredAxis: CADAxis.x.vector,
                    size: simd_length(bounds.high - bounds.low)) else { return nil }
        var drawn = plane
        drawn.surface = surface
        return MeasureOverlay(measurements: Measurements(planes: [drawn]), draft: [], frame: frame,
                              selected: [drawn.id], gizmo: nil, language: language)
    }

    private func scene(_ point: SIMD3<Double>) -> SIMD3<Float> {
        SIMD3<Float>((point - SIMD3<Double>(coordinateFrame?.center ?? .zero)) / unitsPerScene)
    }

    private func world(_ point: SIMD3<Float>) -> SIMD3<Double> {
        SIMD3<Double>(coordinateFrame?.center ?? .zero) + SIMD3<Double>(point) * unitsPerScene
    }

    private var overlay: CADOverlay? {
        guard let frame = coordinateFrame, job.ctPlan != nil,
              let ct = dicom.ctOverlay(for: job, side: .step, in: frame) else { return editingOverlay }
        var result = editingOverlay ?? CADOverlay()
        result.paths += ct.paths
        return result
    }

    private var editingOverlay: CADOverlay? {
        if let pendingTransform { return CADOverlay(transform: pendingTransform) }
        if tool.makesSolid { return modelingOverlay }
        let rings = CADAxis.allCases.map(CADHandle.ring)
        let showGizmo = pick == nil && !locked
        if let cuttingPlane, showGizmo {
            return CADOverlay(gizmo: CADGizmo(center: scene(cuttingPlane.point), handles: rings + [.normal],
                                              normal: SIMD3<Float>(cuttingPlane.normal), active: drag?.press.handle))
        }
        if tool == .rotate && !selected.isEmpty {
            let pivot = scene(anchor ?? center)
            let transform = CADVisualTransform(ids: Set(selected.map(\.id)), pivot: pivot, translation: .zero,
                                               rotation: simd_quatf(vector: SIMD4<Float>(pose.rotation.vector)))
            return CADOverlay(gizmo: showGizmo ? CADGizmo(center: pivot, handles: rings, active: pose.handle) : nil,
                              transform: transform)
        }
        return nil
    }

    private var modelingOverlay: CADOverlay {
        if !shapePreview.isEmpty {
            var result = CADOverlay(surfaces: shapePreview)
            if tool == .guide, let d = cad.guideDimensions, d.count == 9 {
                result.paths = [.init(points: [scene(SIMD3(d[3], d[4], d[5])), scene(SIMD3(d[6], d[7], d[8]))], reference: true)]
            }
            return result
        }
        if tool == .sleeve, let trajectory = sleeveTrajectory {
            let direction = (sleeve.reverse ? -1.0 : 1.0) * trajectory.direction
            let outer = trajectory.entry.position - direction * max(trajectory.length / 2, 1)
            let tip = trajectory.entry.position + direction * trajectory.length
            let points = [outer, trajectory.entry.position, tip].map(scene)
            return CADOverlay(paths: [.init(points: points, reference: true)],
                              marks: [scene(trajectory.entry.position), scene(tip)])
        }
        let paths = confirmedSketches.dropLast(editingLastOutline ? 1 : 0).map { sketch in
            CADOverlay.Path(points: sketch.samples(closed: true, subdivisions: 5).map { scene(sketch.world($0)) },
                            closed: true, reference: true)
        }
        if let sketch = flatSketch {
            let path = sketch.samples(closed: false, subdivisions: 5)
                .map { scene(sketch.world($0)) }
            return CADOverlay(paths: paths + [CADOverlay.Path(points: path)],
                              marks: sketch.points.map { scene(sketch.world($0)) },
                              sketchPlaneCenter: scene(sketch.center))
        }
        if tool == .spray {
            let strokes: [CADOverlay.Paint] = surfaceDraft.map { draft in
                paintStrokes.map { stroke in
                    let radius = SIMD3<Float>(draft.basis.right * (stroke.radius / unitsPerScene))
                    return CADOverlay.Paint(points: stroke.points.map { scene($0.position) }, radius: radius, erase: stroke.erase)
                }
            } ?? []
            let brush = locked ? nil : brushRadius.map {
                CADOverlay.Brush(radius: Float($0 / unitsPerScene), erasing: erasing, orbitOnly: orbitOnly)
            }
            if parameters.conform {
                return CADOverlay(surfaces: paintedSurface.map { [$0] } ?? [], brush: brush)
            }
            return CADOverlay(paint: strokes, brush: brush)
        }
        if let surfaceDraft {
            let raw = surfaceDraft.points.map { scene($0.position) }
            if tool == .patch, raw.count >= 3 {
                let outline = surfaceDraft.patchOutline(smooth: parameters.smooth, spacing: parameters.smoothingMM)
                let path = outline.samples(closed: true, subdivisions: 6).map { scene(outline.world($0)) }
                var paths: [CADOverlay.Path] = []
                if parameters.smooth { paths.append(.init(points: raw, closed: true, muted: true)) }
                paths.append(.init(points: path, closed: true, fill: true))
                return CADOverlay(paths: paths, marks: parameters.smooth ? [] : Array(raw.prefix(60)))
            }
            return CADOverlay(paths: [.init(points: raw)], marks: raw.count <= 60 ? raw : Array(raw.prefix(1)))
        }
        return CADOverlay(paths: paths)
    }

    private func lockSketchView(orthographic: Bool) {
        if beforeSketchOrthographic == nil { beforeSketchOrthographic = camera.orthographic }
        if orthographic && !camera.orthographic { camera.toggleProjection() }
        camera.orientationLocked = true
    }

    private func releaseSketchView() {
        guard let previous = beforeSketchOrthographic else { return }
        if previous != camera.orthographic { camera.toggleProjection() }
        camera.orientationLocked = viewLocked
        beforeSketchOrthographic = nil
    }

    private func startSketch() {
        guard confirmedSketches.count < 8 else { return }
        discardModelPreview()
        camera.orientationLocked = false
        let plane = job.measurements.planes.first { $0.id == sketchPlane }?.geometry
        let front = plane?.normal ?? SIMD3<Double>(camera.towardViewer)
        let basis = CADWorkPlane.surface(at: plane?.center ?? world(camera.state.target),
                                        normal: front, horizontal: plane?.tangent ?? SIMD3<Double>(camera.right))
        if plane != nil { camera.orient(SIMD3<Float>(front)) }
        flatSketch = basis?.sketch()
        flatSketch?.smooth = parameters.smooth
        notice = nil
        lockSketchView(orthographic: true)
    }

    private func confirmOutline() {
        guard var sketch = flatSketch else { return }
        sketch.smooth = parameters.smooth
        if sketch.points.count > 3, let first = sketch.points.first, let last = sketch.points.last,
           simd_distance(first, last) < 1e-5 {
            sketch.points.removeLast()
        }
        guard sketch.isSimple() else { notice = CADIssue.message("profile"); return }
        if editingLastOutline, let last = confirmedSketches.indices.last {
            confirmedSketches[last] = sketch
        } else {
            confirmedSketches.append(sketch)
        }
        discardOutline()
    }

    private func discardOutline() {
        flatSketch = nil
        editingLastOutline = false
        notice = nil
        releaseSketchView()
    }

    private func editLastOutline() {
        guard let sketch = confirmedSketches.last else { return }
        editingLastOutline = true
        camera.orientationLocked = false
        camera.orient(SIMD3<Float>(sketch.normal))
        parameters.smooth = sketch.smooth
        flatSketch = sketch
        notice = nil
        lockSketchView(orthographic: true)
    }

    private func appendSketch(_ pointer: MeasurePointer, stroke: Bool) {
        guard var sketch = flatSketch, let point = sketchPoint(pointer, in: sketch) else { return }
        let spacing = max(1e-5, pointer.unitsPerPoint * unitsPerScene * (stroke ? 8 : 2))
        guard sketch.points.last.map({ simd_distance($0, point) >= spacing }) != false else { return }
        if sketch.points.count >= 3, let first = sketch.points.first, simd_distance(first, point) < spacing { return }
        if sketch.points.count == 128 {
            guard stroke else { return }
            let end = sketch.points[127]
            sketch.points = stride(from: 0, to: 127, by: 2).map { sketch.points[$0] } + [end]
        }
        sketch.points.append(point)
        flatSketch = sketch
        notice = nil
    }

    private func sketchPoint(_ pointer: MeasurePointer, in sketch: CADSketch) -> SIMD2<Double>? {
        guard cad.modelPreview == nil,
              let local = pointer.onPlane(center: SIMD3<Double>(scene(sketch.center)), normal: sketch.normal) else { return nil }
        return sketch.position(world(SIMD3<Float>(local)))
    }

    private func traceSurface(_ event: CADTraceEvent) {
        let hit: CADTraceHit?
        switch event {
        case .begin(let first): hit = first
        case .sample(let sample): hit = sample
        }
        if refreshPreview != nil { discardModelPreview() }
        if hit != nil { cad.clearOperationStatus() }
        if tool == .spray {
            if case .begin = event { painting = false }
            if hit == nil { painting = false }
            guard brushRadius != nil else { notice = CADIssue.message("dimensions"); return }
        }
        guard let hit else { return }
        if let source = surfaceDraft?.source, hit.body != source.id {
            painting = false
            notice = ui("Continue on %@", source.name)
            return
        }
        let position = world(hit.position)
        let front = SIMD3<Double>(camera.towardViewer)
        var normal = SIMD3<Double>(hit.normal)
        let length = simd_length(normal)
        guard length.isFinite, length > 1e-6 else { return }
        normal /= length
        if simd_dot(front, normal) < 0 { normal = -normal }
        if surfaceDraft == nil {
            guard tool != .spray || !erasing else { return }
            guard let source = visible.first(where: { $0.id == hit.body }),
                  let basis = CADWorkPlane.surface(at: position, normal: front,
                                                  horizontal: SIMD3<Double>(camera.right)) else { return }
            selection = [source.id]
            surfaceDraft = CADSurfaceDraft(source: source, basis: basis)
            camera.orientationLocked = viewLocked
        }
        if tool == .spray {
            if surfaceDraft?.source.id == hit.body {
                paint(CADSurfacePoint(position: position, normal: normal))
            } else { painting = false }
            return
        }
        guard var draft = surfaceDraft, draft.source.id == hit.body, draft.points.count < 2048 else { return }
        let spacing = max(1e-5, hit.unitsPerPoint * unitsPerScene * 2)
        guard draft.points.last.map({ simd_distance($0.position, position) >= spacing }) != false else { return }
        if tool == .patch, draft.points.count >= 3, let first = draft.points.first,
           simd_distance(first.position, position) < spacing { return }
        if case .begin = event { traceStarts.append(draft.points.count) }
        else if traceStarts.isEmpty { traceStarts.append(0) }
        draft.points.append(CADSurfacePoint(position: position, normal: normal))
        surfaceDraft = draft
        notice = nil
    }

    private func clearDraft() {
        discardModelPreview()
        surfaceDraft = nil
        traceStarts = []
        paintStrokes = []
        paintedSurface = nil
        painting = false
        flatSketch?.points.removeAll()
        notice = nil
        if tool == .spray, beforeSketchOrthographic != nil {
            camera.orientationLocked = viewLocked
        } else if tool.followsSurface { releaseSketchView() }
    }

    private func paint(_ point: CADSurfacePoint) {
        guard let radius = brushRadius, surfaceDraft != nil else { return }
        if painting, let stroke = paintStrokes.last, let last = stroke.points.last {
            let distance = simd_distance(last.position, point.position)
            if distance > stroke.radius * 1.5 || simd_dot(last.normal, point.normal) < 0.15 {
                painting = false
            } else if distance < stroke.radius * 0.45 { return }
        }
        guard paintStrokes.reduce(0, { $0 + $1.points.count }) < 1024 else {
            notice = ui("Brush sample limit reached. Undo a stroke or use a wider brush.")
            return
        }
        if painting, let index = paintStrokes.indices.last {
            paintStrokes[index].points.append(point)
        } else {
            paintStrokes.append(CADPaintStroke(radius: radius, erase: erasing, points: [point]))
            painting = true
        }
        notice = nil
    }

    private func undoTrace() {
        guard let start = traceStarts.popLast() else { return }
        discardModelPreview()
        if start == 0 { clearDraft() } else { surfaceDraft?.points.removeSubrange(start...) }
    }

    private func undoLastStroke() {
        discardModelPreview()
        guard !paintStrokes.isEmpty else { return }
        paintStrokes.removeLast()
        painting = false
        notice = nil
        if paintStrokes.isEmpty { clearDraft() }
    }

    private func updatePaintedSurface() async {
        guard parameters.conform, !paintStrokes.isEmpty, let id = surfaceDraft?.source.id,
              let mesh = cached[id]?.display.mesh, let frame = coordinateFrame else {
            paintedSurface = nil
            return
        }
        let strokes = paintStrokes
        let work = Task.detached(priority: .userInitiated) {
            CADPaintMask.make(mesh: mesh, frame: frame, strokes: strokes)
        }
        let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
        guard !Task.isCancelled, strokes == paintStrokes else { return }
        paintedSurface = result
    }

    private func createPaintSolid(includeSleeve: Bool) {
        guard !locked, let draft = surfaceDraft, cad.bodies.contains(where: { $0.files == draft.source.files }) else { return }
        let lead = paintStrokes.first(where: { !$0.erase })?.points.first?.position ?? draft.basis.origin
        guard var request = draft.paintRequest(strokes: paintStrokes, thickness: parameters.thickness, trim: trim(at: lead), conform: parameters.conform) else {
            notice = CADIssue.message("dimensions")
            return
        }
        notice = nil
        request.previewOnly = true
        request.roundUpper = parameters.roundUpper
        request.rimLimit = parameters.rimLimit
        applySurfacePreview(request, includeSleeve: includeSleeve)
    }

    private func refreshAfterEdit() {
        let shouldRefresh = cad.modelPreview != nil || refreshPreview != nil
        let includeSleeve = previewIncludesSleeve
        discardModelPreview()
        guard shouldRefresh else { return }
        refreshPreview = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            refreshPreview = nil
            previewModel(includeSleeve: includeSleeve)
        }
    }

    private func discardModelPreview() {
        refreshPreview?.cancel()
        refreshPreview = nil
        if let saved = previewCamera {
            previewCamera = nil
            if beforeSketchOrthographic != nil {
                camera.restore(saved)
                camera.orientationLocked = true
            }
        }
        cad.discardModelPreview()
        shapePreview = []
    }

    private func trim(at center: SIMD3<Double>) -> CADCutPlane? {
        guard let plane = trimPlanes.first(where: { $0.id == parameters.trim })?.plane else { return nil }
        let signed = simd_dot(center - plane.origin, plane.normal)
        let reverse = (signed < 0) != parameters.flip
        return CADCutPlane(origin: plane.origin, normal: reverse ? -plane.normal : plane.normal)
    }

    private func sketchRequest() -> CADRequest? {
        guard let first = confirmedSketches.first, parameters.thickness.isFinite, abs(parameters.thickness) > 1e-6 else { return nil }
        let outlines = confirmedSketches.map { sketch in
            sketch.segments(closed: true).map { segment in segment.map { values(sketch.world($0)) } }
        }
        if outlines.count == 1 {
            return CADRequest(action: .extrude, values: values(first.normal) + [parameters.thickness, 0],
                              name: ui("Extruded Solid"), segments: outlines[0], previewOnly: true)
        }
        let directions = confirmedSketches.flatMap { values($0.normal) }
        return CADRequest(action: .combineSketches, values: [parameters.thickness, parameters.keepCommon ? 1 : 0] + directions,
                          name: ui("Extruded Solid"), outlines: outlines, previewOnly: true)
    }

    private func previewModel() { previewModel(includeSleeve: false) }

    private func applySurfacePreview(_ source: CADRequest, includeSleeve: Bool) {
        var request = source
        request.previewOnly = true
        request.autoRim = parameters.autoRim
        if parameters.autoRim { request.rimLimit = parameters.thickness * 0.76 }
        if includeSleeve {
            request.autoJunction = sleeveSettings.adaptive
            guard quickValid, let screw = quickScrew else { return }
            request.plannedSleeve = sleeveSettings.dimensions
                + values(screw.entry.position) + values(screw.tip.position) + [screw.diameter]
        }
        notice = nil
        discardModelPreview()
        previewIncludesSleeve = includeSleeve
        cad.apply(request)
    }

    private func previewModel(includeSleeve: Bool) {
        guard !locked else { return }
        var request: CADRequest?
        if tool == .emboss {
            guard let source = visible.first(where: { $0.id == labelSource }),
                  let target = visible.first(where: { $0.id == labelTarget }), target.id != source.id else { return }
            discardModelPreview()
            cad.apply(CADRequest(action: .emboss, inputs: inputs([source,target]), name: target.name,
                                 previewOnly: true), replacing: [target.id])
            return
        }
        if tool == .spray { createPaintSolid(includeSleeve: includeSleeve); return }
        if tool == .guide {
            guard guide.valid, let base = guideBodies.first else { return }
            notice = nil
            discardModelPreview()
            var dims = guide.dimensions
            if let screw = plannedScrew {
                dims += values(screw.entry.position) + values(screw.tip.position) + [screw.diameter]
            }
            cad.apply(CADRequest(action: .guideSleeve, inputs: inputs(guideBodies), values: dims,
                                 name: base.name, previewOnly: true, autoJunction: guide.adaptive,
                                 anatomyPath: cad.bodies.first { $0.id == base.record.anatomyID }?.files.step.path),
                      replacing: [base.id])
            return
        }
        if tool == .sleeve {
            guard sleeveReady, let trajectory = sleeveTrajectory else { return }
            let entry = trajectory.entry.position
            let tip = sleeve.reverse ? entry - (trajectory.tip.position - entry) : trajectory.tip.position
            let bodies = [sleeveBase, sleeve.attached ? sleeveRelief : nil].compactMap { $0 }
            let dimensions = [sleeve.bore, sleeve.wall, sleeve.height, sleeve.offset, sleeve.overlap]
            let name = ui("Sleeve · %@", trajectory.name)
            notice = nil
            discardModelPreview()
            cad.apply(CADRequest(action: .sleeve, inputs: inputs(bodies), values: values(entry) + values(tip) + dimensions,
                                 name: name, previewOnly: true), replacing: Set(sleeveBase.map { [$0.id] } ?? []))
            return
        } else if tool == .extrude {
            request = sketchRequest()
        } else if tool == .section {
            if let cut = sectionCut, parameters.thickness.isFinite, abs(parameters.thickness) > 1e-6 {
                let depth = parameters.flip ? -parameters.thickness : parameters.thickness
                request = CADRequest(action: .sectionSolid, inputs: inputs([cut.source]),
                                     values: cut.plane.modelValues + [depth],
                                     name: ui("Solid from Cut"), previewOnly: true)
            }
        } else if let draft = surfaceDraft, cad.bodies.contains(where: { $0.files == draft.source.files }) {
            let reference = trim(at: draft.center)
            request = draft.patchRequest(thickness: parameters.thickness, smooth: parameters.smooth, spacing: parameters.smoothingMM, trim: reference)
            request?.roundUpper = parameters.roundUpper
            request?.rimLimit = parameters.rimLimit
        }
        guard let request else { notice = ui("Draw a closed outline and check the dimensions."); return }
        if tool.followsSurface {
            applySurfacePreview(request, includeSleeve: includeSleeve)
            return
        }
        notice = nil
        discardModelPreview()
        cad.apply(request)
    }

    private func loadModelPreview() async {
        guard let preview = cad.modelPreview else { shapePreview = []; return }
        let units = unitsPerScene, center = coordinateFrame?.center ?? .zero
        let shaded = tool == .guide || tool == .emboss || tool.followsSurface
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                try preview.map {
                    let mesh = try PreviewMesh.load($0.files.mesh)
                    return CADOverlay.Surface(points: mesh.points.map { ($0 - center) / Float(units) },
                                              triangles: mesh.triangles, shaded: shaded)
                }
            }
        }.value
        guard !Task.isCancelled, cad.modelPreview == preview else { return }
        switch result {
        case .success(let surface):
            shapePreview = surface
            if tool.followsSurface {
                previewCamera = camera.state
                camera.orientationLocked = viewLocked
            }
        case .failure:
            discardModelPreview()
            notice = CADIssue.message("mesh")
        }
    }

    private func confirmModel() {
        guard !shapePreview.isEmpty, let ids = cad.confirmModelPreview() else { return }
        isolation = nil
        selection = Set(ids)
        reset(.select)
    }

    private func handlePointer(_ event: CADPointerEvent) {
        switch event {
        case .sketchClick(let pointer, _):
            if tool == .extrude { appendSketch(pointer, stroke: false) }
        case .sketchStroke(let pointer, let finishing):
            if tool == .extrude, !finishing { appendSketch(pointer, stroke: true) }
        case .sketchPoint(let index, let pointer):
            if tool == .extrude, var sketch = flatSketch, sketch.points.indices.contains(index),
               let point = sketchPoint(pointer, in: sketch) {
                sketch.points[index] = point
                flatSketch = sketch
            }
        case .begin(let press):
            notice = nil
            drag = CADHandleDrag(press)
            if press.handle.rotates { pose.begin(press.handle, direction: press.axis) }
            else { dragOrigin = offset }
        case .change(let pointer), .end(let pointer):
            guard var next = drag else { return }
            next.update(pointer)
            if next.press.handle.rotates { pose.amount = next.amount * 180 / .pi }
            else { offset = dragOrigin + next.amount * unitsPerScene }
            if case .end = event { drag = nil } else { drag = next }
        default: break
        }
    }

    private func pickOnBody(_ hit: MeasureHit) {
        guard !locked, let pick else { return }
        anchor = world(hit.point)
        if pick == .surface {
            selection = [hit.body]
            selectedPlane = nil
            normal = simd_normalize(SIMD3<Double>(hit.normal))
            offset = 0
            pose = CADPose()
        }
        self.pick = nil
    }

    private func start(_ next: Tool) {
        guard next != tool else { return }
        afterRotation { reset(next) }
    }

    private func reset(_ next: Tool) {
        releaseSketchView()
        clearDraft()
        cad.clearOperationStatus()
        flatSketch = nil
        confirmedSketches = []
        editingLastOutline = false
        sketchPlane = nil
        sectionID = next == .section ? cad.cuts.last?.id : nil
        if next == .spray {
            parameters.conform = true
            orbitOnly = false
            erasing = false
            parameters.thickness = parameters.thickness.isFinite && abs(parameters.thickness) > 1e-6
                ? abs(parameters.thickness) : 2
            parameters.trim = nil
            parameters.flip = false
            viewLocked = false
            camera.orientationLocked = false
        }
        cuttingBodyID = nil
        tool = next
        pick = nil
        selectedPlane = nil
        anchor = nil
        normal = SIMD3<Double>(camera.towardViewer)
        offset = 0
        pose = CADPose()
        drag = nil
        notice = nil
        if next == .extrude { startSketch() }
        if next == .emboss {
            labelSource = nil
            labelTarget = nil
            selection = []
        }
        if next == .guide {
            let pads = visible.filter { $0.record.anatomyID != nil }
            let chosen = active.flatMap { body in
                pads.contains(where: { $0.record.anatomyID == body.id }) ? nil : body.id
            }
            guide = GuideSettings()
            guide.base = chosen ?? (pads.count == 1 ? pads[0].id : nil)
            guide.screwID = job.activeTrajectory?.id
            if let screw = plannedScrew {
                guide.bore = screw.diameter
                guide.diameter = max(guide.diameter, screw.diameter + 2)
                guide.automatic = false
            }
            guide.cylinder = nil
            pickCylinder = guide.base != nil && guide.screwID == nil
        }
        if next == .sleeve {
            sleeve = SleeveParameters(trajectory: job.activeTrajectory?.id, attached: active != nil)
        }
    }

    private func select(_ ids: Set<Int>, _ extending: Bool, _ toggling: Bool) {
        afterRotation {
            let shown = ids.intersection(visible.map(\.id))
            if tool == .emboss {
                guard cad.modelPreview == nil, shown.count == 1, let id = shown.first else { return }
                if labelSource == nil {
                    labelSource = id
                    selection = [id]
                } else if id != labelSource {
                    if let origin = visible.first(where: { $0.id == id })?.record.anatomyID, origin != labelSource {
                        notice = ui("Choose the guide made from this body.")
                        return
                    }
                    labelTarget = id
                    selection = [id]
                    notice = nil
                    previewModel()
                }
                return
            }
            if tool == .guide {
                if let id = shown.first, cad.modelPreview == nil { assignBody(id, pickCylinder) }
                return
            }
            let updated = toggling ? selection.symmetricDifference(shown)
                : extending ? selection.union(shown) : shown
            if updated != selection {
                selection = updated
                if tool == .sleeve {
                    discardModelPreview()
                    if updated.contains(sleeve.relief ?? -1) { sleeve.relief = nil }
                }
                if updated.contains(cuttingBodyID ?? -1) { cuttingBodyID = nil }
                anchor = nil
                offset = 0
                pose = CADPose()
            }
            notice = nil
        }
    }

    private func afterRotation(_ action: @escaping () -> Void) {
        guard !locked else { return }
        guard tool == .rotate, pose.hasRotation, !selected.isEmpty else { action(); return }
        let bodies = selected
        let ids = Set(bodies.map(\.id)), pivot = anchor ?? center
        let rotation = pose.rotation
        let degrees = 2 * atan2(simd_length(rotation.imag), rotation.real) * 180 / .pi
        pendingTransform = overlay?.transform
        motionSources = Dictionary(uniqueKeysWithValues: bodies.map { ($0.id, $0.files) })
        let features = bodies.map {
            $0.record.feature?.resolving(in: cad.construction).moved(rotation: rotation, pivot: pivot, translation: .zero)
        }
        var construction = cad.construction
        construction.surfaceCurves = construction.surfaceCurves?.map { curve in
            guard ids.contains(curve.body) else { return curve }
            var moved = curve
            moved.points = curve.points.map {
                CADSurfacePoint(position: pivot + rotation.act($0.position - pivot),
                                normal: rotation.act($0.normal), snapped: $0.snapped)
            }
            return moved
        }
        cad.apply(.init(action: .rotate, inputs: inputs(bodies),
                        values: values(pivot) + values(simd_normalize(rotation.imag)) + [degrees]),
                  replacing: ids, features: features, construction: construction) { success in
            if success {
                pose = CADPose()
                action()
            } else {
                pendingTransform = nil
                motionSources = [:]
                notice = cad.status
            }
        }
    }

    private func submit() {
        guard !locked else { return }
        if tool.makesSolid {
            if cad.modelPreview != nil { confirmModel() }
            else if tool == .extrude && flatSketch != nil { confirmOutline() }
            else { previewModel() }
        } else if tool == .subtract, let active, let cutter {
            notice = nil
            cad.apply(.init(action: .subtract, inputs: inputs([active, cutter])),
                      replacing: [active.id]) { success in
                if success { reset(.select) }
            }
        } else if tool == .fuse {
            guard selected.count == 2 else { return }
            let ids = Set(selected.map(\.id))
            let old = Set(cad.bodies.map(\.id))
            notice = nil
            cad.apply(.init(action: .fuse, inputs: inputs(selected), name: ui("United Solid")),
                      replacing: ids) { success in
                guard success else { return }
                let result = Set(cad.bodies.map(\.id)).subtracting(old)
                if let current = isolation { isolation = current.subtracting(ids).union(result) }
                selection = result
                reset(.select)
            }
        } else if tool == .rotate {
            afterRotation { reset(.select) }
        } else if let active, let cuttingPlane {
            notice = nil
            cad.apply(.init(action: .split, inputs: inputs([active]),
                            values: values(cuttingPlane.point) + values(cuttingPlane.normal)),
                      replacing: [active.id]) { success in
                if success { isolation = nil; selection = []; reset(.select) }
                else { notice = cad.status }
            }
        }
    }

    private func toggleCameraLock() {
        guard beforeSketchOrthographic == nil else { return }
        viewLocked.toggle()
        camera.orientationLocked = viewLocked
    }

    private func fit() {
        if let visibleModel = model {
            camera.fit(visibleModel, aspect: aspect)
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if AppShortcut.matches("s", event: event, modifiers: .command) {
            afterRotation { job.saveProject() }
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty || modifiers == .control else { return false }
        if modifiers.isEmpty, event.keyCode == 53 {
            if cad.busy { cad.cancel(); return true }
            if cad.modelPreview != nil { discardModelPreview(); return true }
            if pick != nil { pick = nil; return true }
            if tool == .extrude, flatSketch != nil, !confirmedSketches.isEmpty { discardOutline(); return true }
            if tool != .select { reset(.select); return true }
        }
        guard !locked else { return false }
        if modifiers.isEmpty {
            if tool == .spray && cad.modelPreview == nil {
                if AppShortcut.matches("e", event: event) { orbitOnly = false; erasing.toggle(); return true }
                if [30, 33].contains(event.keyCode) {
                    brushSize = min(50, max(0.1, brushSize + (event.keyCode == 30 ? 0.5 : -0.5)))
                    return true
                }
            }
            if event.keyCode == 49 {
                if !event.isARepeat {
                    if tool == .spray { orbitOnly.toggle() } else { toggleCameraLock() }
                }
                return true
            }
            if [36, 76].contains(event.keyCode), tool != .select {
                if !event.isARepeat { submit() }
                return true
            }
            if AppShortcut.matches("r", event: event) {
                if !event.isARepeat { start(.rotate) }
                return true
            }
            if AppShortcut.matches("f", event: event) {
                if !event.isARepeat { fit() }
                return true
            }
            if event.keyCode == 87, !viewLocked, beforeSketchOrthographic == nil { camera.toggleProjection(); return true }
        }
        let directions: [UInt16: SIMD3<Float>] = [83: SIMD3(0, -1, 0), 85: SIMD3(1, 0, 0), 89: SIMD3(0, 0, 1)]
        if !viewLocked, let direction = directions[event.keyCode] {
            camera.orient(modifiers == .control ? -direction : direction, fromViewCube: true)
            return true
        }
        return false
    }

    private func undo() -> Bool {
        guard !locked else { return false }
        if tool.followsSurface && !traceStarts.isEmpty { undoTrace(); return true }
        if tool == .spray, !paintStrokes.isEmpty { undoLastStroke(); return true }
        if tool == .extrude {
            if flatSketch?.points.popLast() != nil { notice = nil; return true }
            if flatSketch == nil, confirmedSketches.popLast() != nil {
                discardModelPreview()
                notice = nil
                return true
            }
        }
        if tool != .select { reset(.select); return true }
        guard cad.undo() else { return false }
        isolation = nil
        return true
    }

    private func isolate() -> Bool {
        guard !locked, isolation != nil || !selected.isEmpty else { return false }
        afterRotation {
            if isolation != nil { isolation = nil; cad.showAll() }
            else { isolation = Set(selected.map(\.id)) }
        }
        return true
    }

    private func addResults(all: Bool = false) {
        let results = job.cadResults(preferSelection: !all)
        guard !results.isEmpty else { return }
        afterRotation {
            reset(.select)
            isolation = nil
            cad.apply(.init(action: .add, inputs: results))
        }
    }

    private func chooseRuntime() {
        let panel = NSOpenPanel()
        panel.title = ui("Choose Python…")
        panel.message = ui("Select a Python executable with cadquery-ocp installed.")
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url, FileManager.default.isExecutableFile(atPath: url.path) else { return }
        UserDefaults.standard.set(url.path, forKey: CADWorker.runtimePreference)
        if !cad.initialized { addResults(all: true) }
    }

    private func inputs(_ bodies: [CADBody]) -> [CADRequest.Input] {
        bodies.map { .init($0.name, $0.files.step) }
    }

    private func values(_ point: SIMD3<Double>) -> [Double] { [point.x, point.y, point.z] }

    private func export(_ bodies: [CADBody]) {
        guard !locked, !bodies.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = ui("Export STEP")
        panel.nameFieldStringValue = (bodies.count == 1 ? bodies[0].name : ui("CAD Assembly")) + ".step"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let destination = ["step", "stp"].contains(url.pathExtension.lowercased()) ? url : url.appendingPathExtension("step")
        cad.apply(.init(action: .export, inputs: inputs(bodies)), export: destination)
    }

    private var displayedBodies: [CADBody] {
        if tool == .emboss && !shapePreview.isEmpty { return visible.filter { $0.id != labelTarget } }
        guard tool == .guide, !shapePreview.isEmpty else { return visible }
        return visible.filter { $0.id != guide.base && $0.id != guide.cylinder }
    }

    private func updateScene() async {
        let snapshot = displayedBodies
        selection.formIntersection(visible.map(\.id))
        let live = Set(cad.bodies.map(\.id))
        cached = cached.filter { live.contains($0.key) }
        guard let bounds = CADBody.bounds(of: snapshot) else {
            preparing = false
            model = nil
            return
        }
        let resetView = frame == nil || snapshot.contains { cached[$0.id] == nil }
        let size = bounds.high - bounds.low
        let reference = coordinateFrame ?? PreviewMesh.Frame(center: SIMD3<Float>(bounds.low + size * 0.5),
                                                  diameter: Float(max(size.x, size.y, size.z)))
        let updated = snapshot.filter { cached[$0.id]?.files != $0.files }
        preparing = !updated.isEmpty
        let loaded = await Task.detached(priority: .userInitiated) {
            updated.map { body in (body, Result { try CADDisplay.make(body.files, id: body.id, frame: reference) }) }
        }.value
        guard !Task.isCancelled else { return }
        preparing = false
        for (body, result) in loaded {
            switch result {
            case .success(let display): cached[body.id] = Cached(files: body.files, display: display)
            case .failure: cached[body.id] = nil; notice = CADIssue.message("mesh")
            }
        }
        let root = SCNNode()
        for body in snapshot {
            if let display = cached[body.id]?.display { root.addChildNode(display.node) }
        }
        if !motionSources.isEmpty, motionSources.allSatisfy({ cached[$0.key]?.files != $0.value }) {
            pendingTransform = nil
            motionSources = [:]
        }
        frame = reference
        model = root
        if resetView && job.measurementFrame == nil { fit() }
    }
}
