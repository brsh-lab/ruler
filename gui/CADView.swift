import AppKit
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
        case select, split, rotate, patch, arch, extrude, section, spray, sleeve, subtract, fuse
        var followsSurface: Bool { self == .patch || self == .arch || self == .spray }
        var makesSolid: Bool { followsSurface || self == .extrude || self == .section || self == .sleeve }
    }

    private struct TrimPlane: Identifiable {
        let id: UUID
        let name: String
        let plane: CADCutPlane
    }

    private struct ModelParameters: Equatable {
        var thickness = 2.0
        var width = 8.0
        var smooth = true
        var trim: UUID?
        var flip = false
        var keepCommon = false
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
    @CADState private var paintStrokes: [CADPaintStroke] = []
    @CADState private var painting = false
    @CADState private var beforeSketchOrthographic: Bool?
    @CADState private var pick: Pick?
    @CADState private var selection = Set<Int>()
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

    private var camera: PreviewCamera { cad.camera }
    private var visible: [CADBody] { cad.bodies.filter(isVisible) }
    private var selected: [CADBody] { visible.filter { selection.contains($0.id) } }
    private var active: CADBody? { selected.count == 1 ? selected.first : nil }
    private var trajectories: [MeasureConstruction] { job.measurements.constructions.filter { $0.screw != nil } }
    private var sleeveTrajectory: ScrewTrajectory? { trajectories.first { $0.id == sleeve.trajectory }?.screw }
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
                WorkspaceInspectorCard(initialHeight: min(190, CGFloat(cad.bodies.count) * 29 + 42),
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
            .frame(width: 224)
        }
        .background(Palette.chrome)
        .background(BodyShortcuts(undo: undo, isolate: isolate, keyDown: handleKey))
        .onAppear {
            camera.reduceMotion = reduceMotion
            if !cad.initialized { addResults() }
        }
        .task(id: visible) { await updateScene() }
        .task(id: cad.modelPreview) { await loadModelPreview() }
        .onChange(of: parameters) { old, updated in
            if old.smooth != updated.smooth { flatSketch?.smooth = updated.smooth }
            discardModelPreview()
        }
        .onChange(of: sectionID) { _, _ in discardModelPreview() }
        .onChange(of: sleeve) { _, _ in discardModelPreview() }
        .onChange(of: visible) { _, _ in if tool == .sleeve { discardModelPreview() } }
        .onDisappear {
            releaseSketchView()
            camera.orientationLocked = false
            discardModelPreview()
        }
    }

    private var viewport: some View {
        let reference = cad.bodies.isEmpty ? job.sourcePreview?.node : nil
        return ZStack(alignment: .bottom) {
            QuadPreview(model: model ?? reference, showEdges: false, camera: camera, selection: selection,
                        partName: nil, isResult: true, deviation: [:], select: select, rename: { _, _ in },
                        bodyColors: constructionColors, presentation: true, measurePick: pick == nil || locked ? nil : pickOnBody,
                        measureOverlay: splitOverlay,
                        emptyMeasurePick: pick == .position && !locked ? { anchor = world($0); pick = nil } : nil,
                        cadOverlay: overlay, cadPointer: locked ? nil : handlePointer, cadNavigation: true,
                        cadTrace: tool.followsSurface && !locked && cad.modelPreview == nil ? traceSurface : nil,
                        paperFrame: coordinateFrame)
            OrientationCube(camera: camera, usesNumberKeys: false)
                .frame(width: 84, height: 84).padding(7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            if model == nil && reference == nil && !tool.makesSolid && !locked && cad.status == nil {
                Text(ui("Add converted STEP bodies.")).foregroundStyle(Color(nsColor: DraftingPaper.ink))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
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
                dock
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
        if let modelPreview = cad.modelPreview {
            if shapePreview.isEmpty { return ui("Loading CAD preview…") }
            return modelPreview.count == 1 ? ui("Review the solid preview · Return to add · Esc to dismiss")
                : ui("Review the pieces · Return to add · Esc to dismiss")
        }
        if tool == .sleeve {
            return sleeve.attached ? ui("Select the guide body and set the sleeve dimensions.")
                : ui("Choose a screw trajectory and set the sleeve dimensions.")
        }
        if tool == .patch { return ui("Trace a closed outline on one body · Return to preview") }
        if tool == .arch { return ui("Trace the centerline on one body · Return to preview") }
        if tool == .spray { return ui("Paint the area on one body, then click Solid.") }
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

    private var dock: some View {
        WorkspaceDock {
            dockButton("Select", "cursorarrow", tool == .select) { start(.select) }
            dockButton("Split Body", "square.split.diagonal", tool == .split) { start(.split) }
                .disabled(visible.isEmpty)
            dockButton("Rotate Bodies (R)", "rotate.right", tool == .rotate) { start(.rotate) }
                .disabled(visible.isEmpty)
            Menu {
                Button(ui("Surface Patch"), systemImage: "pencil.and.outline") { start(.patch) }.disabled(visible.isEmpty)
                Button(ui("Surface Arch"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") { start(.arch) }.disabled(visible.isEmpty)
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
            dockButton("Fit All", "viewfinder") { fit() }.disabled(model == nil && job.sourcePreview == nil)
            if job.canPrepareCADBodies {
                Button(ui("Prepare STL for CAD"), systemImage: "cube.transparent") {
                    job.prepareCADBodies { inputs in
                        if !inputs.isEmpty { cad.apply(.init(action: .add, inputs: inputs)) }
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(MatteButtonStyle(highlighted: true))
            }
            Menu {
                Button(ui("Add Selected STEP")) { addResults() }.disabled(!job.hasSelectedCADResults)
                Button(ui("Add All STEP")) { addResults(all: true) }
            } label: {
                Label(ui("Add STEP Results"), systemImage: "plus")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(ui("Add STEP Results"))
            .disabled(locked || !job.hasResult)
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
            } else if tool == .sleeve {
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
                Text(ui("Paint on Surface")).font(.headline)
                Picker(ui("Brush"), selection: $erasing) {
                    Text(ui("Paint")).tag(false)
                    Text(ui("Eraser")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                number("Brush Diameter", value: $brushSize, unit: ui("mm"))
                Slider(value: Binding(
                    get: { brushRadius == nil ? 0.1 : min(50, brushSize) },
                    set: { brushSize = $0 }
                ), in: 0.1...50, step: 0.1) {
                    Text(ui("Brush Diameter"))
                }
                .labelsHidden()
                number("Thickness", value: $parameters.thickness, unit: ui("mm"))
                trimControls
                HStack {
                    Button(ui("Solid"), action: createPaintSolid).buttonStyle(.borderedProminent)
                        .disabled(!paintStrokes.contains { !$0.erase })
                    Button(ui("Undo Stroke"), systemImage: "arrow.uturn.backward", action: undoLastStroke)
                        .labelStyle(.iconOnly).help(ui("Undo Stroke")).disabled(paintStrokes.isEmpty)
                    Button(ui("Clear")) { clearDraft() }.disabled(paintStrokes.isEmpty)
                }
            default:
                Text(ui(tool == .patch ? "Surface Patch" : "Surface Arch")).font(.headline)
                if tool == .arch { number("Width", value: $parameters.width, unit: ui("mm")) }
                number("Thickness", value: $parameters.thickness, unit: ui("mm"))
                if tool == .patch { Toggle(ui("Smooth Outline"), isOn: $parameters.smooth) }
                trimControls
                modelPreviewButtons(disabled: (surfaceDraft?.points.count ?? 0) < 3)
                if cad.modelPreview == nil { Button(ui("Clear Outline")) { clearDraft() } }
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

    private var sleeveControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ui("Sleeve Along Trajectory")).font(.headline)
            Picker(ui("Trajectory"), selection: $sleeve.trajectory) {
                Text(ui("Choose…")).tag(UUID?.none)
                ForEach(trajectories) { item in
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
                Button(ui(tool == .sleeve && sleeve.attached ? "Apply Sleeve" : preview.count == 1 ? "Add Solid" : "Add Pieces"),
                       action: confirmModel)
                    .buttonStyle(.borderedProminent).disabled(shapePreview.isEmpty)
                Button(ui("Cancel"), action: discardModelPreview)
            } else {
                Button(ui("Preview"), action: previewModel).buttonStyle(.borderedProminent).disabled(disabled)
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

    private var layers: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(ui("CAD Bodies")).font(.headline)
                Spacer()
                Button(ui("Show All"), systemImage: "eye") {
                    afterRotation { isolation = nil; cad.showAll() }
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).help(ui("Show All"))
            }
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
        if !shapePreview.isEmpty { return CADOverlay(surfaces: shapePreview) }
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
                CADOverlay.Brush(radius: Float($0 / unitsPerScene), erasing: erasing)
            }
            return CADOverlay(paint: strokes, brush: brush)
        }
        if let surfaceDraft {
            let points = surfaceDraft.points.map { scene($0.position) }
            return CADOverlay(paths: [CADOverlay.Path(points: points, closed: tool == .patch && points.count >= 3)])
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
        if tool == .spray {
            if case .begin = event { painting = false }
            if hit == nil { painting = false }
            guard brushRadius != nil else { notice = CADIssue.message("dimensions"); return }
        }
        guard let hit else { return }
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
            lockSketchView(orthographic: false)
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
        draft.points.append(CADSurfacePoint(position: position, normal: normal))
        surfaceDraft = draft
        notice = nil
    }

    private func clearDraft() {
        discardModelPreview()
        surfaceDraft = nil
        paintStrokes = []
        painting = false
        flatSketch?.points.removeAll()
        notice = nil
        if tool == .spray, beforeSketchOrthographic != nil {
            camera.orientationLocked = viewLocked
        } else if tool.followsSurface { releaseSketchView() }
    }

    private func paint(_ point: CADSurfacePoint) {
        guard let radius = brushRadius, let draft = surfaceDraft else { return }
        if painting, let index = paintStrokes.indices.last {
            let stroke = paintStrokes[index]
            if let last = stroke.points.last,
               simd_distance(draft.basis.coordinates(last.position), draft.basis.coordinates(point.position)) < stroke.radius * 0.55 { return }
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

    private func undoLastStroke() {
        guard !paintStrokes.isEmpty else { return }
        paintStrokes.removeLast()
        painting = false
        notice = nil
        if paintStrokes.isEmpty { clearDraft() }
    }

    private func createPaintSolid() {
        guard !locked, let draft = surfaceDraft, cad.bodies.contains(where: { $0.files == draft.source.files }) else { return }
        let lead = paintStrokes.first(where: { !$0.erase })?.points.first?.position ?? draft.basis.origin
        guard let request = draft.paintRequest(strokes: paintStrokes, thickness: parameters.thickness, trim: trim(at: lead)) else {
            notice = CADIssue.message("dimensions")
            return
        }
        let old = Set(cad.bodies.map(\.id))
        notice = nil
        cad.apply(request) { success in
            guard success else { return }
            isolation = nil
            selection = Set(cad.bodies.map(\.id)).subtracting(old)
            reset(.select)
        }
    }

    private func discardModelPreview() {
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

    private func previewModel() {
        guard !locked else { return }
        var request: CADRequest?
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
            request = tool == .patch
                ? draft.patchRequest(thickness: parameters.thickness, smooth: parameters.smooth, trim: reference)
                : draft.archRequest(width: parameters.width, thickness: parameters.thickness, trim: reference)
        }
        guard let request else { notice = ui("Draw a valid outline or centerline and check the dimensions."); return }
        notice = nil
        discardModelPreview()
        cad.apply(request)
    }

    private func loadModelPreview() async {
        guard let preview = cad.modelPreview else { shapePreview = []; return }
        let units = unitsPerScene, center = coordinateFrame?.center ?? .zero
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                try preview.map {
                    let mesh = try PreviewMesh.load($0.files.mesh)
                    return CADOverlay.Surface(points: mesh.points.map { ($0 - center) / Float(units) },
                                              triangles: mesh.triangles)
                }
            }
        }.value
        guard !Task.isCancelled, cad.modelPreview == preview else { return }
        switch result {
        case .success(let surface): shapePreview = surface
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
        flatSketch = nil
        confirmedSketches = []
        editingLastOutline = false
        sketchPlane = nil
        sectionID = next == .section ? cad.cuts.last?.id : nil
        if next == .spray {
            erasing = false
            parameters.thickness = parameters.thickness.isFinite && abs(parameters.thickness) > 1e-6
                ? abs(parameters.thickness) : 2
            parameters.trim = nil
            parameters.flip = false
            lockSketchView(orthographic: true)
            camera.orientationLocked = viewLocked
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
        if next == .sleeve {
            sleeve = SleeveParameters(trajectory: trajectories.last?.id, attached: active != nil)
        }
    }

    private func select(_ ids: Set<Int>, _ extending: Bool, _ toggling: Bool) {
        afterRotation {
            let shown = ids.intersection(visible.map(\.id))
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
            if tool == .spray { createPaintSolid() }
            else if cad.modelPreview != nil { confirmModel() }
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
        if let visibleModel = model ?? (cad.bodies.isEmpty ? job.sourcePreview?.node : nil) {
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
            if event.keyCode == 49 {
                if !event.isARepeat { toggleCameraLock() }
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
        if !cad.initialized { addResults() }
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

    private func updateScene() async {
        let snapshot = visible
        selection.formIntersection(snapshot.map(\.id))
        let live = Set(cad.bodies.map(\.id))
        cached = cached.filter { live.contains($0.key) }
        guard let bounds = CADBody.bounds(of: snapshot) else {
            preparing = false
            model = nil
            return
        }
        let resetView = frame == nil || model == nil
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
        if resetView { fit() }
    }
}
