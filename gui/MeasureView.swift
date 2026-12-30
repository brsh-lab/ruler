import AppKit
import SceneKit
import SwiftUI
import simd

private typealias MeasureState<Value> = SwiftUI.State<Value>

struct MeasureView: View {
    @ObservedObject var job: Conversion
    @ObservedObject var dicom: DICOMWorkspace
    @AppStorage(InterfaceLanguage.preference) private var interfaceLanguage = InterfaceLanguage.english
    private var camera: PreviewCamera { job.modelingCamera }
    @MeasureState private var tool = Tool.select
    @MeasureState private var points: [MeasurePoint] = []
    @MeasureState private var planeSelection: [UUID] = []
    @MeasureState private var cobbDraftA: MeasurePlane?
    @MeasureState private var samples: [PlaneFitSample] = []
    @MeasureState private var sampleNormal = SIMD3<Double>.zero
    @MeasureState private var sampledFaces: Set<Int> = []
    @MeasureState private var paintedTriangles: [[SIMD3<Float>]] = []
    @MeasureState private var sectionPolyline: SectionPolylineDraft?
    @MeasureState private var confirmSTLUnits = false
    @MeasureState private var confirmedSTLRevision: UUID?
    @MeasureState private var pendingSTLRevision: UUID?
    @MeasureState private var contourStart: SectionProfileMeasurements.Location?
    @MeasureState private var tiltRequest: TiltRequest?
    @MeasureState private var tiltAxis = PlaneLocalAxis.u
    @MeasureState private var tiltText = "0"
    @MeasureState private var gizmoDrag: PlaneGizmoDrag?
    @MeasureState private var gizmoDraft: MeasurePlane?
    @MeasureState private var firstPlane: UUID?
    @MeasureState private var secondPlane: UUID?
    @MeasureState private var projection = MeasureProjection.view
    @MeasureState private var showOtherAngles = false
    @MeasureState private var renameTarget: Adjustment?
    @MeasureState private var editedName = ""
    @MeasureState private var editing: UUID?
    @MeasureState private var issue: String?
    @MeasureState private var deletingPlane: MeasurePlane?
    @MeasureState private var adjustment: Adjustment?
    @MeasureState private var axis = MeasureAxis.z
    @MeasureState private var rotation: Rotation?
    @MeasureState private var planeMotion: PlaneCursorMotion?
    @MeasureState private var motionDraft: MeasurePlane?
    @MeasureState private var history: [Edit] = []
    @MeasureState private var sectionTarget: SectionTarget?
    @MeasureState private var sectionFlipped = false
    @MeasureState private var sectionAdjustment = SectionAdjustment()
    @MeasureState private var showSectionControls = true
    @MeasureState private var showSectionTilt = false
    @MeasureState private var showCommands = false
    @MeasureState private var commandQuery = ""
    @MeasureState private var commandSelection = 0
    @MeasureState private var constructionSelection: [UUID] = []
    @MeasureState private var constructionPlane: UUID?
    @MeasureState private var sectionReference: SectionCut?
    @MeasureState private var sectionSamples: [SIMD2<Double>] = []
    @MeasureState private var circleForSphere: SectionCircle?
    @MeasureState private var sphereRadius = ""
    @MeasureState private var screwDraft: ScrewDraft?

    private struct SectionPolylineDraft {
        let path: Int
        let generation: UUID
        let section: MeasuredSection
    }

    private struct ScrewDraft: Identifiable {
        var id = UUID()
        var existingID: UUID?
        var trajectory: ScrewTrajectory
    }


    private enum SectionTarget: Equatable {
        case plane(UUID)
        case body(SectionCut)
    }

    private struct TiltRequest: Identifiable {
        let reference: UUID
        let plane: UUID?
        var id: UUID { plane ?? reference }
    }

    private enum Tool {
        case select, plane, freePlane, points, cobb, fitPoints, fitFaces, distance, polyline
        case axis, screw, pointPlane, circle, sphere, sphereFit, sphereCenters, profile
        case fitBrush, lineAngle, sectionLine, sectionPolyline
    }

    private enum Adjustment: Equatable {
        case plane(UUID), angle(UUID), cobb(UUID)
    }

    private struct Rotation {
        let original: MeasurePlane
        let viewAxis: SIMD3<Double>
        var axis: MeasureAxis?
        var degrees = 0.0
        var dragDegrees = 0.0

        var plane: MeasurePlane {
            var plane = original
            let amount = degrees + dragDegrees
            if amount != 0 { plane.rotate(around: axis?.vector ?? viewAxis, degrees: amount) }
            return plane
        }
    }

    private enum Edit {
        case deletedBodies
        case geometry(Measurements, first: UUID?, second: UUID?, selection: Adjustment?, planes: [UUID], constructions: [UUID])
    }

    private var selectedAngle: MeasureAngle? {
        guard case .angle(let id) = adjustment else { return nil }
        return job.measurements.angles.first { $0.id == id }
    }

    private var selectedCobbID: UUID? {
        if case .cobb(let id) = adjustment { return id }
        return nil
    }

    private var rotationTarget: MeasurePlane? {
        let id: UUID?
        if case .plane(let selected) = adjustment { id = selected }
        else if case .cobb(let selected) = adjustment {
            id = job.measurements.cobbAngles.first { $0.id == selected }?.planeB
        } else { id = selectedAngle?.planes.last }
        return job.measurements.planes.first { $0.id == id && !$0.hidden }
    }

    private var planeToMove: MeasurePlane? {
        guard case .plane(let id) = adjustment else { return nil }
        return job.measurements.planes.first { $0.id == id && !$0.hidden && $0.geometry != nil }
    }

    private var planeMoveSceneCenter: SIMD3<Float>? {
        guard let frame = job.measurementFrame, let pose = planeMotion?.original.geometry else { return nil }
        return SIMD3<Float>((pose.center - SIMD3<Double>(frame.center)) * (2 / Double(frame.diameter)))
    }

    private var displayedMeasurements: Measurements {
        var measurements = job.measurements
        if let draft = motionDraft ?? gizmoDraft ?? rotation?.plane,
           let previous = measurements.planes.first(where: { $0.id == draft.id }) {
            measurements.setEditedPlane(draft, previous: previous)
            measurements.resolveAttachments()
        }
        if let cobbDraftA { measurements.planes.append(cobbDraftA) }
        return measurements
    }

    private var model: SCNNode? {
        job.measurePreview?.node
    }

    private func signedLengthText(_ value: Double, in language: InterfaceLanguage) -> String {
        (value > 0 ? "+" : "") + lengthText(value, in: language)
    }

    var body: some View {
        GeometryReader { geometry in
            let inspectorWidth = min(270, max(224, geometry.size.width * 0.27))
            let aspect = max(geometry.size.width - inspectorWidth, 1) / max(geometry.size.height, 1)
            HStack(spacing: 0) {
                measureViewport(aspect: aspect)
                    .overlay {
                        if !job.hasOriginalSTL {
                            Text(ui(job.hasResult ? "No STL here. Open CAD to view STEP." : "No STL bodies"))
                                .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                                .allowsHitTesting(false)
                        }
                    }
                sidebar.frame(width: inspectorWidth)
            }
            .background(BodyShortcuts(delete: {
                guard tool == .select, constructionSelection.isEmpty, planeSelection.isEmpty,
                      adjustment == nil, !showCommands else { return false }
                return removeBodies(job.visibleSelection)
            }, undo: undo, isolate: job.toggleIsolation,
                                      randomizeColor: job.randomizeBodyColors, keyDown: { event in
                handleKey(event, aspect: aspect)
            }, keyDownWhileEditing: { event in
                paletteKey(event, aspect: aspect)
            }))
        }
        .onAppear {
            if let id = job.selectedTrajectoryID, job.visibleTrajectories.contains(where: { $0.id == id }) {
                constructionSelection = [id]
            }
            if job.measurements.planes.count == 2 {
                firstPlane = job.measurements.planes[0].id
                secondPlane = job.measurements.planes[1].id
            }
        }
        .onChange(of: constructionSelection) { _, ids in
            job.selectedTrajectoryID = ids.count == 1
                ? job.visibleTrajectories.first(where: { $0.id == ids.first })?.id : nil
        }
        .alert(ui("Delete plane and linked measurements?"), isPresented: Binding(
            get: { deletingPlane != nil }, set: { if !$0 { deletingPlane = nil } }
        ), presenting: deletingPlane) { plane in
            Button(ui("Delete"), role: .destructive) { remove(plane) }
            Button(ui("Cancel"), role: .cancel) {}
        } message: { plane in
            Text(ui("Measurements that reference %@ will also be removed.", interfaceLanguage.generatedName(plane.name)))
        }
        .alert(ui("Sphere from Circle"), isPresented: Binding(
            get: { circleForSphere != nil }, set: { if !$0 { circleForSphere = nil } }
        ), presenting: circleForSphere) { circle in
            TextField(ui("Sphere Radius (mm)"), text: $sphereRadius)
            Button(ui("Add")) {
                if let radius = enteredRadius { addConstruction(.sphere(SphereGeometry(center: circle.center, radius: radius))) }
                circleForSphere = nil
            }
            .disabled(enteredRadius == nil)
            Button(ui("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(ui("Use the circle center and set the radius."))
        }
        .sheet(item: $tiltRequest) { request in tiltSheet(request) }
        .sheet(item: $screwDraft) { draft in
            ScrewTrajectoryEditor(trajectory: draft.trajectory) { trajectory in
                screwDraft = nil
                if let id = draft.existingID {
                    changeGeometry { state in
                        guard let index = state.constructions.firstIndex(where: { $0.id == id }) else { return }
                        state.constructions[index].geometry = .screw(trajectory)
                    }
                } else {
                    addConstruction(.screw(trajectory))
                }
            } cancel: {
                screwDraft = nil
                start(.select)
            }
        }
    }

    private func measureViewport(aspect: CGFloat) -> some View {
        QuadPreview(model: model, showEdges: false, camera: camera,
                    selection: job.visibleSelection, partName: nil, isResult: false,
                    deviation: [:], select: { ids, extending, toggling in
                        if !extending { planeSelection = []; adjustment = nil; constructionSelection = [] }
                        job.selectMeasure(ids, extending: extending, toggling: toggling)
                    },
                    rename: job.rename, bodyColors: job.bodyColors, presentation: true,
                    measurePick: tool == .select || tool == .fitBrush ? nil : pick,
                    measureBrush: tool == .fitBrush ? paintFit : nil,
                    measureOverlay: job.measurementFrame.map {
                        MeasureOverlay(measurements: displayedMeasurements, draft: points, frame: $0,
                                       selected: Set(planeSelection),
                                       gizmo: tool == .select && planeMotion == nil ? rotationTarget?.id : nil,
                                       activeGroup: selectedCobbID, language: interfaceLanguage,
                                       selectedConstructions: Set(constructionSelection), paintedTriangles: paintedTriangles)
                    },
                    measureRotation: rotation == nil ? nil : dragRotation,
                    selectMeasurePlane: selectPlane, measureGizmo: tool == .select ? dragGizmo : nil,
                    emptyMeasurePick: tool == .freePlane ? placeFreePlaneOnView : nil, section: currentSection,
                    sectionPick: tool == .circle || tool == .profile || tool == .sectionLine || tool == .sectionPolyline
                        || tool == .screw && currentSection != nil ? pickSection : nil,
                    constructionPick: tool == .select || tool == .sphereCenters ? pickConstruction : nil,
                    planeMove: planeMotion == nil ? nil : movePlane, planeMoveCenter: planeMoveSceneCenter,
                    cadOverlay: currentSection == nil ? job.measurementFrame.flatMap {
                        dicom.ctOverlay(for: job, side: job.hasOriginalSTL ? .stl : .step, in: $0)
                    } : nil,
                    paperFrame: job.measurementFrame)
        .alert(ui("Confirm STL Units"), isPresented: $confirmSTLUnits) {
            Button(ui("Use Millimetres")) { confirmedSTLRevision = pendingSTLRevision }
            Button(ui("Cancel"), role: .cancel) { confirmedSTLRevision = nil }
        } message: {
            Text(ui("Confirm that one STL unit equals one millimetre, then pick the point again."))
        }
        .onChange(of: currentSection) { _, _ in invalidateSectionPolyline() }
        .onChange(of: model.map(ObjectIdentifier.init)) { _, _ in invalidateSectionPolyline() }
        .overlay(alignment: .topTrailing) {
            OrientationCube(camera: camera)
                .frame(width: 84, height: 84)
                .padding(7)
                .allowsHitTesting(planeMotion == nil)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 6) {
                if showCommands {
                    MeasureCommandPalette(query: $commandQuery, matches: commandMatches, selected: commandSelection,
                                          availability: commandAvailable) { runCommand($0, aspect: aspect) }
                        .onChange(of: commandQuery) { commandSelection = 0 }
                } else {
                    Text(prompt)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 6))
                        .allowsHitTesting(false)
                }
                measureDock(aspect: aspect)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 11)
        }
    }

    private var referenceSection: SectionCut? {
        switch sectionTarget {
        case .plane(let id):
            guard let frame = job.measurementFrame,
                  let plane = displayedMeasurements.planes.first(where: { $0.id == id }), !plane.hidden,
                  let pose = plane.geometry else { return nil }
            let center = SIMD3<Float>((pose.center - SIMD3<Double>(frame.center)) * (2 / Double(frame.diameter)))
            guard simd_length_squared(center).isFinite else { return nil }
            return SectionCut(center: center, normal: SIMD3<Float>(pose.normal), tangent: SIMD3<Float>(pose.tangent))
        case .body(let cut):
            return cut
        case nil:
            return nil
        }
    }

    private var currentSection: SectionCut? {
        guard let referenceSection, let frame = job.measurementFrame else { return nil }
        return sectionAdjustment.cut(from: referenceSection, millimetresPerSceneUnit: Double(frame.diameter) / 2,
                                     flipped: sectionFlipped)
    }

    private func activateSection(_ target: SectionTarget) {
        sectionTarget = target
        sectionFlipped = false
        sectionAdjustment = SectionAdjustment()
        showSectionControls = true
        showSectionTilt = false
    }

    private func sectionOnPlane(_ id: UUID) {
        selectPlane(id, extending: false)
        activateSection(.plane(id))
    }

    private func sectionOnBody(_ id: Int) {
        guard let body = model?.childNode(withName: String(id), recursively: false) else { return }
        let (lo, hi) = body.boundingBox
        let center = SIMD3(Float(lo.x + hi.x), Float(lo.y + hi.y), Float(lo.z + hi.z)) * 0.5
        start(.select)
        planeSelection = []
        adjustment = nil
        job.selectMeasure([id], extending: false, toggling: false)
        activateSection(.body(SectionCut(center: center, normal: camera.towardViewer, tangent: camera.right, body: id)))
    }

    private var sectionMenu: some View {
        Menu {
            if planeSelection.count == 1, let id = planeSelection.first,
               job.measurements.planes.contains(where: { $0.id == id && !$0.hidden && $0.geometry != nil }) {
                Button(ui("Section Through Plane")) { sectionOnPlane(id) }
            }
            if job.visibleSelection.count == 1, let id = job.visibleSelection.first,
               model?.childNode(withName: String(id), recursively: false) != nil {
                Button(ui("Section Through Body")) { sectionOnBody(id) }
            }
            if sectionTarget != nil {
                if currentSection != nil {
                    Button(ui(showSectionControls && tool == .select ? "Hide Section Controls" : "Adjust Section")) {
                        if showSectionControls && tool == .select { showSectionControls = false }
                        else {
                            start(.select)
                            showSectionControls = true
                        }
                    }
                    Button(ui("Flip Cut Side")) { sectionFlipped.toggle() }
                    Button(ui("Look Along Section")) {
                        if let currentSection { camera.orient(currentSection.normal) }
                    }
                }
                Button(ui("Show Full Model")) { sectionTarget = nil }
            }
        } label: {
            Label(ui("Section View"), systemImage: "square.split.diagonal")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .buttonStyle(MatteButtonStyle(highlighted: currentSection != nil, compact: true))
        .disabled(sectionTarget == nil && planeSelection.count != 1 && job.visibleSelection.count != 1)
        .help(ui("Select a plane or body to create a section"))
    }

    private var exportMenu: some View {
        Menu {
            Button(ui("STEP Assembly…")) { job.exportSTEP() }.disabled(!job.canExportSTEP)
            Button(ui("Selected STEP Body…")) { job.exportSTEP(selectedOnly: true) }
                .disabled(!job.canExportSelectedSTEP)
            Divider()
            Button(ui("Measurements CSV…")) { job.exportMeasurements() }.disabled(job.measurements.isEmpty)
        } label: {
            Label(ui("Export"), systemImage: "square.and.arrow.up")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(ui("Export"))
    }

    private var prompt: String {
        if let planeMotion {
            return ui("Move %@ · Click to place · Esc to cancel", interfaceLanguage.generatedName(planeMotion.original.name))
        }
        if let rotation {
            let value = (rotation.degrees + rotation.dragDegrees)
                .formatted(.number.precision(.fractionLength(1)).locale(interfaceLanguage.locale))
            return ui("Rotate %@ · %@ %@° · Drag or use ← → · X/Y/Z · Return to apply · Esc to cancel",
                      interfaceLanguage.generatedName(rotation.original.name), rotation.axis?.rawValue ?? ui("View"), value)
        }
        if gizmoDrag != nil { return ui("Adjust plane · Release to finish · Esc to cancel") }
        let step: String
        switch tool {
        case .select:
            if job.preparingMeasurePreview { step = ui("Preparing the lightest preview for each body…") }
            else if let plane = rotationTarget {
                step = ui("G to move %@ · Arrow to slide · Rings to tilt",
                          interfaceLanguage.generatedName(plane.name))
            } else if job.isIsolated || !job.measureHiddenBodies.isEmpty { step = ui("Press / to show all bodies") }
            else { step = ui("F · Measure commands    / · Isolate selected bodies") }
        case .plane: step = ui("Plane · Click a surface to place a square · Esc to cancel")
        case .freePlane: step = ui("Free Plane · Click the model or empty space · Esc to cancel")
        case .points:
            let mark = [ui("Point A"), ui("Point B (vertex)"), ui("Point C")][points.count]
            step = ui("Angle · Pick %@ · Esc to cancel", mark)
        case .distance:
            step = ui("Distance · Pick point %ld/2 · Esc to cancel", points.count + 1)
        case .polyline:
            step = ui("Polyline Length · Pick points (%ld) · Return to finish · Esc to cancel", points.count)
        case .axis: step = ui("Axis · Pick point %ld/2", points.count + 1)
        case .screw: step = ui(points.isEmpty ? "Screw · Pick the entry point" : "Screw · Pick the tip")
        case .pointPlane: step = ui("Pick a point to measure against the selected plane")
        case .circle: step = ui("Section circle · Pick point %ld/3 on the contour", points.count + 1)
        case .sphere: step = ui("Sphere · Pick point %ld/4 on the model", points.count + 1)
        case .sphereFit: step = ui("Fit sphere · Pick points (%ld) · Enter to finish", points.count)
        case .sphereCenters: step = ui("Pick sphere %ld/2 by its center or in the list", constructionSelection.count + 1)
        case .profile: step = points.isEmpty ? ui("Click the top end of the reference line") : ui("Click the bottom end of the reference line")
        case .cobb:
            let plate = ui(cobbDraftA == nil ? "Plane A · first surface" : "Plane B · second surface")
            step = ui("%@ · Pick point %ld/3 · Esc to cancel", plate, points.count + 1)
        case .fitPoints:
            step = ui("Fit to Surface · Pick points on one body (%ld) · Return to fit · Esc to cancel", points.count)
        case .fitFaces:
            step = ui("Fit to Surface · Pick triangles on one body (%ld) · Return to fit · Esc to cancel", points.count)
        case .fitBrush:
            step = ui("Paint Surface · Drag on one body (%ld triangles) · Return to fit · Esc to cancel", sampledFaces.count)
        case .lineAngle:
            step = ui("Line Angle · Pick endpoints (%ld/4) · Shift-click a mesh edge · Esc to cancel", points.count)
        case .sectionPolyline:
            step = ui("Section Polyline · Pick points on one contour (%ld) · Return to finish · Esc to cancel", points.count)
        case .sectionLine:
            step = ui("Section Line · Pick two ends of a contour span (%ld/2) · Esc to cancel", points.count)
        }
        return [issue, step].compactMap { $0 }.joined(separator: " · ")
    }

    private var sidebar: some View {
        WorkspaceInspectorRail {
            WorkspaceInspectorCard(initialHeight: min(140, CGFloat(job.measureRows.count) * 29 + 42),
                                   resizable: true) {
                HStack {
                    Text("STL · " + ui("Bodies")).font(.headline)
                    Button(ui("Ungroup")) {
                        if let id = job.visibleSelection.first { job.ungroup(id) }
                    }.font(.caption).buttonStyle(.borderless)
                        .disabled(!job.canClose || job.visibleSelection.count != 1)
                    Spacer()
                    Button(ui("Undo"), systemImage: "arrow.uturn.backward") { _ = undo() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).disabled(history.isEmpty)
                }
                ForEach(job.measureRows) { row in
                    HStack {
                        Button(interfaceLanguage.generatedName(row.name)) {
                            start(.select)
                            planeSelection = []
                            adjustment = nil
                            constructionSelection = []
                            let extend = NSEvent.modifierFlags.contains(.shift)
                            job.selectMeasure([row.id], extending: extend, toggling: extend)
                        }
                            .buttonStyle(.plain)
                            .foregroundStyle(job.visibleSelection.contains(row.id) ? Color.accentColor : .primary)
                        Spacer()
                        Text(job.inCAD(row.id) ? "✓ CAD" : job.stepReady(row.id) ? "✓ STEP" : "STL")
                            .font(.caption2).foregroundStyle(job.stepReady(row.id) ? Color.green : .secondary)
                        BodyColorControl(name: row.name, color: row.color) { job.setBodyColor($0, for: row.id) }
                            .disabled(!job.canEditBodies)
                        Button(ui("Delete %@", row.name), systemImage: "trash") { removeBodies([row.id]) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).disabled(!job.canClose)
                            .help(ui("Delete %@", row.name))
                    }
                    .contextMenu {
                        Button(ui("Ungroup")) { job.ungroup(row.id) }.disabled(!job.canClose)
                        Button(ui("Section Through Body")) { sectionOnBody(row.id) }
                            .disabled(row.hidden || model?.childNode(withName: String(row.id), recursively: false) == nil)
                    }
                }
            }
            WorkspaceInspectorCard(initialHeight: min(165, CGFloat(job.measurements.planes.count) * 31 + 42),
                                   resizable: true) {
                Text(ui("Planes")).font(.headline)
                ForEach(job.measurements.planes) { plane in
                    planeRow(plane)
                }
            }
            WorkspaceInspectorCard(initialHeight: job.measurements.cobbAngles.count > 2 ? 270 : nil,
                                   resizable: true) {
                cobbInspector
            }
            WorkspaceInspectorCard(resizable: true) {
                Text(ui("Measurement Tools")).font(.headline)
                if !job.measurements.angles.isEmpty || job.measurements.planes.count >= 2 {
                    otherAngles
                }
                if !job.measurements.lengths.isEmpty {
                    lengthInspector
                }
                if !job.measurements.constructions.isEmpty {
                    constructionInspector
                }
                if let status = job.status {
                    Text(ui(status)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .alert(ui("Rename"), isPresented: Binding(
            get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } }
        ), presenting: renameTarget) { target in
            TextField(ui("Name"), text: $editedName)
            Button(ui("Save")) { applyName(to: target) }
                .disabled(editedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(ui("Cancel"), role: .cancel) {}
        } message: { _ in
            EmptyView()
        }
    }

    private var enteredTilt: Double? {
        let value = Double(tiltText.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: ",", with: "."))
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    private func tiltSheet(_ request: TiltRequest) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(ui(request.plane == nil ? "New Tilted Plane…" : "Edit Tilt…")).font(.headline)
            if let reference = job.measurements.planes.first(where: { $0.id == request.reference }) {
                Text(interfaceLanguage.generatedName(reference.name)).foregroundStyle(.secondary)
            }
            Picker(ui("Axis in Parent Plane"), selection: $tiltAxis) {
                Text(ui("U · Along Plane")).tag(PlaneLocalAxis.u)
                Text(ui("V · Across Plane")).tag(PlaneLocalAxis.v)
            }
            HStack {
                Text(ui("Angle"))
                TextField(ui("Angle"), text: $tiltText).labelsHidden().frame(width: 110)
                Text("°").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(ui("Cancel")) { tiltRequest = nil }.keyboardShortcut(.cancelAction)
                Button(ui(request.plane == nil ? "Add" : "Apply")) { commitTilt(request) }
                    .disabled(enteredTilt == nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 344)
    }

    private func beginTilt(from reference: UUID, editing plane: UUID? = nil) {
        guard job.measurements.planes.contains(where: { $0.id == reference && $0.geometry != nil }) else { return }
        let tilt = job.measurements.planes.first(where: { $0.id == plane })?.attachment?.tilt
        tiltAxis = tilt?.axis ?? .u
        tiltText = (tilt?.degrees ?? 0).formatted(.number.grouping(.never)
            .precision(.fractionLength(0...8)).locale(interfaceLanguage.locale))
        tiltRequest = TiltRequest(reference: reference, plane: plane)
    }

    private func commitTilt(_ request: TiltRequest) {
        guard let value = enteredTilt,
              let reference = job.measurements.planes.first(where: { $0.id == request.reference }),
              let pose = reference.geometry else { return }
        let tilt = PlaneTilt(axis: tiltAxis, degrees: value)
        if let id = request.plane {
            changePlane(id) {
                $0.attachment?.setTilt(tilt)
                $0.fitStatistics = nil
            }
            selectPlane(id, extending: false)
        } else {
            guard let surface = MeasureSurface(anchor: MeasurePoint(body: -1, position: pose.center),
                                               normal: pose.normal, preferredAxis: pose.tangent, size: pose.size) else { return }
            var plane = MeasurePlane(name: "Plane \(job.measurements.planes.count + 1)", points: [], surface: surface)
            plane.attachment = PlaneAttachment(plane: plane, parent: reference, tilt: tilt)
            changeGeometry { $0.planes.append(plane) }
            selectPlane(plane.id, extending: false)
        }
        tiltRequest = nil
    }

    private func attach(_ child: UUID, to parent: UUID) {
        guard job.measurements.canAttach(child, to: parent),
              let reference = job.measurements.planes.first(where: { $0.id == parent }) else { return }
        changePlane(child) { $0.attachment = PlaneAttachment(plane: $0, parent: reference) }
    }

    @ViewBuilder
    private func lineAngleOptions(_ angle: MeasureAngle) -> some View {
        Menu(ui("Angle Projection Plane")) {
            Button(ui("3D")) { changeAngle(angle.id) { $0.signedPlane = nil } }
            ForEach(job.measurements.planes.filter { $0.geometry != nil }) { plane in
                Button {
                    changeAngle(angle.id) { $0.signedPlane = plane.id }
                } label: {
                    Label(interfaceLanguage.generatedName(plane.name),
                          systemImage: angle.signedPlane == plane.id ? "checkmark" : "rectangle")
                }
            }
        }
        if angle.signedPlane != nil {
            Button(ui("Reverse Positive Direction")) { changeAngle(angle.id) { $0.reverseSign = $0.reverseSign != true } }
        }
    }

    private var lengthInspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ui("Lengths")).font(.headline)
            ForEach(Array(job.measurements.lengths.enumerated()), id: \.element.id) { index, item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(ui("%@ %ld", ui(item.titleKey), index + 1))
                        Spacer()
                        visibility(item.hidden) {
                            changeGeometry { measurements in
                                if let index = measurements.lengths.firstIndex(where: { $0.id == item.id }) {
                                    measurements.lengths[index].hidden.toggle()
                                }
                            }
                        }
                        Button(ui("Delete"), systemImage: "trash", role: .destructive) {
                            changeGeometry { $0.lengths.removeAll { $0.id == item.id } }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                    if let length = item.millimetres {
                        Text((item.section == nil ? "" : "L ") + lengthText(length, in: interfaceLanguage))
                            .font(.callout.monospacedDigit())
                    }
                    if let section = item.section, let chord = item.chord {
                        let sagitta = item.sagitta.map { signedLengthText($0.signedMM, in: interfaceLanguage) }
                            ?? ui("Undefined")
                        Text("C " + lengthText(chord, in: interfaceLanguage) + " · h " + sagitta)
                            .font(.caption.monospacedDigit())
                        if !job.hasSectionSource(section) {
                            Text(ui("Source geometry changed · verify this measurement"))
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button(ui("Show Saved Section")) { showSavedSection(section) }
                                .buttonStyle(.borderless)
                                .disabled(job.sectionSource(for: section.body)?.revision != section.revision)
                        }
                    }
                    if let values = item.components {
                        let numbers = [values.x, values.y, values.z].map {
                            $0.formatted(.number.precision(.fractionLength(0...2)).locale(interfaceLanguage.locale))
                        }
                        Text(ui("ΔX %@ · ΔY %@ · ΔZ %@ mm", numbers[0], numbers[1], numbers[2]))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }

    private func planeRow(_ plane: MeasurePlane) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            planeRowControls(plane)
            if let fit = plane.fitStatistics {
                let area = fit.area.map {
                    ui("%@ mm²", $0.formatted(.number.precision(.fractionLength(0...2)).locale(interfaceLanguage.locale)))
                }
                Text([area, "RMS " + lengthText(fit.rms, in: interfaceLanguage)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let link = plane.attachment,
               let parent = job.measurements.planes.first(where: { $0.id == link.parent }) {
                let reference = ui("Linked to %@", interfaceLanguage.generatedName(parent.name))
                let tilt = link.tilt.map { $0.axis.rawValue + " " + lineAngleText($0.degrees, signed: true, in: interfaceLanguage) }
                Text([reference, tilt].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func planeRowControls(_ plane: MeasurePlane) -> some View {
        HStack(spacing: 6) {
            let selected = planeSelection.contains(plane.id)
            inspectorTitle(interfaceLanguage.generatedName(plane.name), selected: selected) {
                selectPlane(plane.id, extending: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            }
            .help(ui("Click to select · Shift-click for a pair"))
            visibility(plane.hidden) { changePlane(plane.id) { $0.hidden.toggle() } }
            Menu {
                Button(ui("Section Through Plane")) { sectionOnPlane(plane.id) }
                    .disabled(plane.hidden || plane.geometry == nil)
                Divider()
                Button(ui("Rename…")) { beginRename(.plane(plane.id), name: plane.name) }
                Button(ui("Pick Surface Again")) { start(.plane, updating: plane.id) }
                Menu(ui("Fit to Surface")) {
                    Button(ui("From Points…")) { start(.fitPoints, updating: plane.id) }
                    Button(ui("From Triangles…")) { start(.fitFaces, updating: plane.id) }
                    Button(ui("Paint Surface")) { start(.fitBrush, updating: plane.id) }
                }
                Button(ui("New Tilted Plane…")) { beginTilt(from: plane.id) }
                    .disabled(plane.geometry == nil)
                if let link = plane.attachment {
                    Button(ui("Edit Tilt…")) { beginTilt(from: link.parent, editing: plane.id) }
                    Button(ui("Detach Plane")) { changePlane(plane.id) { $0.attachment = nil } }
                }
                Menu(ui("Attach to Plane")) {
                    ForEach(job.measurements.planes.filter { job.measurements.canAttach(plane.id, to: $0.id) }) { parent in
                        Button(interfaceLanguage.generatedName(parent.name)) { attach(plane.id, to: parent.id) }
                    }
                }
                .disabled(plane.geometry == nil || !job.measurements.planes.contains {
                    job.measurements.canAttach(plane.id, to: $0.id)
                })
                Divider()
                Button(ui("Delete"), role: .destructive) {
                    if job.measurements.angles.contains(where: { $0.planes.contains(plane.id) })
                        || job.measurements.cobbAngles.contains(where: { $0.references(plane.id) })
                        || job.measurements.constructions.contains(where: { $0.referencesPlane(plane.id) }) {
                        deletingPlane = plane
                    } else { remove(plane) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .accessibilityLabel(ui("Plane Actions"))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private func inspectorTitle(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(name).lineLimit(1)
                if selected { Image(systemName: "checkmark").font(.caption) }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.accentColor : .primary)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func beginRename(_ target: Adjustment, name: String) {
        editedName = name
        renameTarget = target
    }

    private func applyName(to target: Adjustment) {
        let name = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch target {
        case .plane(let id): changePlane(id) { $0.name = name }
        case .angle(let id): changeAngle(id) { $0.name = name }
        case .cobb(let id): changeCobb(id) { $0.name = name }
        }
    }

    private var otherAngles: some View {
        DisclosureGroup(ui("Other Angles"), isExpanded: $showOtherAngles) {
            VStack(alignment: .leading, spacing: 8) {
                if job.measurements.planes.count >= 2 {
                    planePicker(ui("First plane"), selection: $firstPlane)
                    planePicker(ui("Second plane"), selection: $secondPlane)
                    Picker(ui("Projection"), selection: $projection) {
                        ForEach(MeasureProjection.allCases) { Text(ui($0.rawValue)).tag($0) }
                    }
                    Button(ui("Angle in Custom Projection"), action: addPlaneAngle)
                        .disabled(firstPlane == nil || secondPlane == nil || firstPlane == secondPlane)
                }
                ForEach(job.measurements.angles) { angle in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField(ui("Angle name"), text: Binding(get: { angle.name }, set: { name in
                                changeAngle(angle.id) { $0.name = name }
                            }))
                            visibility(angle.hidden) { changeAngle(angle.id) { $0.hidden.toggle() } }
                            Button(ui("Select Angle"), systemImage: "cursorarrow", action: { select(.angle(angle.id)) })
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(adjustment == .angle(angle.id) ? Color.accentColor : .primary)
                            .help(ui(angle.planes.isEmpty ? "Select Angle" : "Select this angle. R rotates its second plane."))
                            Menu {
                                if angle.placement != nil {
                                    Button(ui("Reset Annotation Position")) { changeAngle(angle.id) { $0.placement = nil } }
                                }
                                if angle.lineAxes != nil {
                                    lineAngleOptions(angle)
                                } else if angle.planes.isEmpty {
                                    Button(ui("Pick Points Again")) { start(.points, updating: angle.id) }
                                } else {
                                    Button(ui("Capture Current View")) {
                                        setProjection(.view, for: angle.id)
                                    }
                                }
                                Button(ui("Delete"), role: .destructive) {
                                    changeGeometry { $0.angles.removeAll { $0.id == angle.id } }
                                }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                        }
                        HStack {
                            Text(angleValue(angle)).monospacedDigit()
                            if let id = angle.signedPlane,
                               let plane = job.measurements.planes.first(where: { $0.id == id }) {
                                Text(interfaceLanguage.generatedName(plane.name)).font(.caption).foregroundStyle(.secondary)
                                Button(ui("View Section"), systemImage: "viewfinder") {
                                    if let normal = plane.geometry?.normal {
                                        camera.orient(SIMD3<Float>(normal * (angle.reverseSign == true ? -1 : 1)))
                                    }
                                }
                                .labelStyle(.iconOnly)
                            }
                            if let section = displayedMeasurements.geometry(for: angle)?.construction?.sectionNormal {
                                Button(ui("View Section"), systemImage: "viewfinder") {
                                    camera.orient(SIMD3<Float>(section))
                                }
                                .labelStyle(.iconOnly)
                                .help(ui("Look straight at the measurement section"))
                            }
                            if !angle.planes.isEmpty {
                                Picker(ui("Projection"), selection: Binding(get: { angle.projection }, set: { mode in
                                    setProjection(mode, for: angle.id)
                                })) {
                                    ForEach(MeasureProjection.allCases) { Text(ui($0.rawValue)).tag($0) }
                                }
                                .labelsHidden()
                            }
                        }
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    private var cobbInspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(ui("Plane Angles")).font(.headline)
                Spacer()
                Menu {
                    Button(ui("Set Front from Current View")) {
                        guard let frame = AnatomicalFrame(front: SIMD3<Double>(camera.towardViewer),
                                                          up: SIMD3<Double>(camera.up)) else { return }
                        changeGeometry { $0.anatomicalFrame = frame }
                    }
                    Button(ui("Reset to Model Axes")) { changeGeometry { $0.anatomicalFrame = nil } }
                        .disabled(job.measurements.anatomicalFrame == nil)
                } label: {
                    Image(systemName: "scope")
                        .accessibilityLabel(ui("Projection Axes"))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(ui(job.measurements.anatomicalFrame == nil
                      ? "Projection axes · Front XZ · Side YZ · Top XY"
                      : "Projection axes · Custom front view"))
            }
            ForEach(Array(job.measurements.cobbAngles.enumerated()), id: \.element.id) { index, angle in
                cobbCard(angle, index: index)
            }
        }
    }

    private func cobbCard(_ angle: PlaneAngleMeasurement, index: Int) -> some View {
        let displayed = displayedMeasurements
        let section = displayed.cobbGeometry(for: angle)?.section
        let references = [angle.planeA, angle.planeB].map { id in
            displayed.planes.first(where: { $0.id == id }).map { interfaceLanguage.generatedName($0.name) } ?? "—"
        }.joined(separator: " ↔ ")

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                let title = interfaceLanguage.generatedName(angle.name)
                let numbered = "\(ui("Angle")) \(index + 1)"
                let groupTitle = job.measurements.cobbAngles.count > 1 && title != numbered
                    ? "\(index + 1) · \(title)" : title
                inspectorTitle(groupTitle, selected: adjustment == .cobb(angle.id)) {
                    select(.cobb(angle.id))
                }
                .help(ui("Select the second plane for tilt or R"))
                visibility(angle.hidden) { changeCobb(angle.id) { $0.hidden.toggle() } }
                Menu {
                    Button(ui("Copy Report"), systemImage: "doc.on.doc") {
                        let clipboard = NSPasteboard.general
                        clipboard.clearContents()
                        clipboard.setString(displayed.cobbReport(angle, in: interfaceLanguage), forType: .string)
                    }
                    Button(ui("View Section"), systemImage: "viewfinder") {
                        if let section { camera.orient(SIMD3<Float>(section)) }
                    }
                    .disabled(section == nil)
                    Divider()
                    Menu(ui("New Tilted Plane…")) {
                        Button(ui("Plane A")) { beginTilt(from: angle.planeA) }
                        Button(ui("Plane B")) { beginTilt(from: angle.planeB) }
                    }
                    Menu(ui("Reference Planes")) {
                        cobbPlanePicker(ui("Plane A"), angle: angle, keyPath: \.planeA, excluding: angle.planeB)
                        cobbPlanePicker(ui("Plane B"), angle: angle, keyPath: \.planeB, excluding: angle.planeA)
                    }
                    Button(ui(angle.mode == .acute ? "Show Supplementary Angle" : "Show Acute Angle")) {
                        changeCobb(angle.id) { $0.mode = angle.mode == .acute ? .supplementary : .acute }
                    }
                    Button(ui("Rename…")) { beginRename(.cobb(angle.id), name: angle.name) }
                    Divider()
                    Button(ui("Delete"), role: .destructive) {
                        changeGeometry { $0.cobbAngles.removeAll { $0.id == angle.id } }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .accessibilityLabel(ui("Plane Angle Actions"))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }

            HStack {
                Text(references).lineLimit(1).help(references)
                if angle.mode == .supplementary {
                    Spacer(minLength: 0)
                    Text(angle.mode.rawValue).fixedSize()
                }
            }
            .font(.caption).foregroundStyle(.secondary)

            HStack(spacing: 3) {
                ForEach(CobbProjection.allCases) { projection in
                    projectionButton(projection, value: displayed.degrees(for: angle, in: projection), angle: angle)
                }
            }
        }
        .padding(8)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
        .overlay(alignment: .leading) {
            Capsule()
                .fill(Color(nsColor: MeasureGroupStyle.at(index).angle))
                .frame(width: 2)
                .padding(.vertical, 7)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func projectionButton(_ projection: CobbProjection, value: Double?, angle: PlaneAngleMeasurement) -> some View {
        let active = angle.projection == projection
        return Button {
            changeCobb(angle.id) { $0.projection = projection }
        } label: {
            VStack(spacing: 3) {
                Text(projection.title(in: interfaceLanguage))
                    .font(.caption2)
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                Text(cobbDegrees(value, in: interfaceLanguage))
                    .font(.callout.weight(.semibold)).monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.vertical, 5)
            .frame(minWidth: 0, maxWidth: .infinity)
            .background(active ? Color.accentColor.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(value == nil ? ui("Angle undefined in this projection") : ui("Show angle in viewport · %@", projection.title(in: interfaceLanguage)))
    }

    private func cobbPlanePicker(_ label: String, angle: PlaneAngleMeasurement,
                                 keyPath: WritableKeyPath<PlaneAngleMeasurement, UUID>, excluding: UUID) -> some View {
        Picker(label, selection: Binding(get: { angle[keyPath: keyPath] }, set: { id in
            guard id != excluding else { return }
            changeCobb(angle.id) { $0[keyPath: keyPath] = id }
        })) {
            ForEach(job.measurements.planes) { plane in
                Text(interfaceLanguage.generatedName(plane.name)).tag(plane.id).disabled(plane.id == excluding)
            }
        }
    }

    private func planePicker(_ label: String, selection: Binding<UUID?>) -> some View {
        Picker(label, selection: selection) {
            Text(ui("Choose…")).tag(nil as UUID?)
            ForEach(job.measurements.planes) { Text(interfaceLanguage.generatedName($0.name)).tag(Optional($0.id)) }
        }
    }

    private func visibility(_ hidden: Bool, action: @escaping () -> Void) -> some View {
        Button(ui(hidden ? "Show" : "Hide"), systemImage: hidden ? "eye.slash" : "eye", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
    }

    private func start(_ next: Tool, updating: UUID? = nil) {
        planeMotion = nil
        motionDraft = nil
        rotation = nil
        gizmoDrag = nil
        gizmoDraft = nil
        tool = next
        editing = updating
        points = []
        cobbDraftA = nil
        constructionPlane = nil
        sectionSamples = []
        sectionReference = nil
        sectionPolyline = nil
        contourStart = nil
        resetFitSamples()
        issue = nil
    }

    private func measureDock(aspect: CGFloat) -> some View {
        VStack(spacing: 5) {
            if showSectionControls, !showCommands, tool == .select, currentSection != nil, rotation == nil, planeMotion == nil {
                sectionControls
            } else if let angle = selectedAngle, !angle.planes.isEmpty, rotation == nil {
                HStack(spacing: 5) {
                    Text(interfaceLanguage.generatedName(angle.name)).font(.caption).lineLimit(1).frame(maxWidth: 100)
                    Picker(ui("Axis"), selection: $axis) {
                        ForEach(MeasureAxis.allCases) { Text(ui($0.rawValue)).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 88)
                    Button(ui("−1 mm")) { shiftAnnotation(angle, by: -1) }
                        .help(ui("Move the angle marker by −1 mm along the chosen axis in the section"))
                    Button(ui("+1 mm")) { shiftAnnotation(angle, by: 1) }
                        .help(ui("Move the angle marker by +1 mm along the chosen axis in the section"))
                    Button(ui("Close Adjustment"), systemImage: "xmark") { adjustment = nil }
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(MatteButtonStyle())
                .padding(6)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 10))
            }

            WorkspaceDock {
                Button(ui("Select"), systemImage: "cursorarrow") { start(.select) }
                    .buttonStyle(MatteButtonStyle(highlighted: tool == .select, compact: true))
                    .help(ui("Select bodies"))
                Menu {
                    Button(ui("Paint Surface"), systemImage: "paintbrush") { start(.fitBrush) }
                    Button(ui("Free Plane"), systemImage: "rectangle.dashed") { start(.freePlane) }
                    Button(ui("Plane on Surface"), systemImage: "rectangle") { start(.plane) }
                } label: {
                    Label(ui("Plane"), systemImage: "rectangle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .buttonStyle(MatteButtonStyle(highlighted: tool == .plane || tool == .freePlane, compact: true))
                .help(ui("Plane"))
                .disabled(job.measurementFrame == nil)
                Button(ui("Plane Angle"), systemImage: "angle", action: beginCobb)
                    .buttonStyle(MatteButtonStyle(highlighted: tool == .cobb, compact: true))
                    .help(AppShortcut.planeAngle.hint)
                sectionMenu
                Button(ui("Plan Screw"), systemImage: "arrow.up.right.circle") { start(.screw) }
                    .buttonStyle(MatteButtonStyle(highlighted: tool == .screw, compact: true))
                    .help(ui("Plan Screw")).disabled(model == nil)
                Button(ui("Measure Commands"), systemImage: "magnifyingglass") { toggleCommands() }
                    .buttonStyle(MatteButtonStyle(highlighted: showCommands, compact: true))
                    .help(ui("Measure Commands") + " (F)")
                Button(ui("Fit All"), systemImage: "viewfinder") {
                    if let model { camera.fit(model, aspect: aspect) }
                }
                .buttonStyle(MatteButtonStyle(compact: true))
                .help(ui("%@ (%@)", ui("Fit visible bodies"), "⇧" + AppShortcut.fit.key.uppercased()))
                .disabled(model == nil)
            }
            .labelStyle(.iconOnly)
        }
    }

    private var sectionDepthRange: ClosedRange<Double> {
        var lower = min(-1, sectionAdjustment.depthMM)
        var upper = max(1, sectionAdjustment.depthMM)
        guard let referenceSection, let frame = job.measurementFrame, let model else { return lower...upper }
        let cut = sectionAdjustment.tilted(referenceSection)
        let scale = Double(frame.diameter) / 2
        for body in model.childNodes {
            guard let id = body.name.flatMap(Int.init), cut.applies(to: id) else { continue }
            let (low, high) = body.boundingBox
            guard let range = cut.depthRange(min: SIMD3(Float(low.x), Float(low.y), Float(low.z)),
                                             max: SIMD3(Float(high.x), Float(high.y), Float(high.z))) else { continue }
            lower = min(lower, floor(Double(range.lowerBound) * scale))
            upper = max(upper, ceil(Double(range.upperBound) * scale))
        }
        return lower...upper
    }

    private var sectionControls: some View {
        let depthRange = sectionDepthRange
        return VStack(spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "square.split.diagonal")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Button(ui("−1 mm")) { nudgeSection(by: -1, in: depthRange) }
                    .disabled(sectionAdjustment.depthMM <= depthRange.lowerBound)
                    .help(ui("Move section back by 1 mm"))
                Slider(value: $sectionAdjustment.depthMM, in: depthRange) {
                    Text(ui("Section Depth"))
                }
                .labelsHidden()
                .accessibilityLabel(ui("Section Depth"))
                .accessibilityValue(lengthText(sectionAdjustment.depthMM, in: interfaceLanguage))
                .frame(width: 112)
                Button(ui("+1 mm")) { nudgeSection(by: 1, in: depthRange) }
                    .disabled(sectionAdjustment.depthMM >= depthRange.upperBound)
                    .help(ui("Move section forward by 1 mm"))
                Text(lengthText(sectionAdjustment.depthMM, in: interfaceLanguage))
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 47, alignment: .trailing)
                Divider().frame(height: 15)
                Button(ui("Section Polyline"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    beginSectionPolyline()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(MatteButtonStyle(compact: true))
                .help(ui("Section Polyline"))
                Button(ui("Section Tilt"), systemImage: "angle") { showSectionTilt.toggle() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(MatteButtonStyle(highlighted: showSectionTilt, compact: true))
                    .help(ui("Section Tilt"))
                Button(ui("Reset Section Adjustment"), systemImage: "arrow.counterclockwise") {
                    sectionAdjustment = SectionAdjustment()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(MatteButtonStyle(compact: true))
                .disabled(sectionAdjustment == SectionAdjustment())
                .help(ui("Reset Section Adjustment"))
            }
            if showSectionTilt {
                sectionTiltSlider(ui("Tilt About Horizontal Axis"), value: $sectionAdjustment.tiltU)
                sectionTiltSlider(ui("Tilt About Vertical Axis"), value: $sectionAdjustment.tiltV)
            }
        }
        .controlSize(.small)
        .padding(7)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.border))
    }

    private func sectionTiltSlider(_ title: String, value: Binding<Double>) -> some View {
        HStack(spacing: 7) {
            Text(title).font(.caption)
            Slider(value: value, in: -90...90, step: 1) { Text(title) }
                .labelsHidden()
                .accessibilityLabel(title)
                .frame(width: 112)
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(0)).locale(interfaceLanguage.locale)) + "°")
                .monospacedDigit().font(.caption)
                .frame(minWidth: 32, alignment: .trailing)
        }
    }

    private func nudgeSection(by amount: Double, in range: ClosedRange<Double>) {
        sectionAdjustment.depthMM = min(range.upperBound, max(range.lowerBound, sectionAdjustment.depthMM + amount))
    }

    private var commandMatches: [MeasureCommand] { MeasureCommand.search(commandQuery) }

    private var selectedCircle: SectionCircle? {
        guard constructionSelection.count == 1,
              let item = job.measurements.constructions.first(where: { $0.id == constructionSelection.first }),
              !item.hidden, case .circle(let circle) = item.geometry else { return nil }
        return circle
    }

    private var selectedPlane: UUID? {
        guard planeSelection.count == 1, let id = planeSelection.first,
              job.measurements.planes.contains(where: { $0.id == id && !$0.hidden && $0.geometry != nil }) else { return nil }
        return id
    }

    private var selectedBody: Int? {
        guard job.visibleSelection.count == 1, let id = job.visibleSelection.first,
              model?.childNode(withName: String(id), recursively: false) != nil else { return nil }
        return id
    }

    private var selectedAxes: [UUID] {
        constructionSelection.filter { job.measurements.axis($0) != nil }
    }

    private func beginLineAngle() {
        if selectedAxes.count == 2 { addLineAngle(axes: selectedAxes) }
        else { start(.lineAngle) }
    }

    private func addLineAngle(axes: [UUID], newAxes: [MeasureConstruction] = []) {
        let angle = MeasureAngle(name: "Angle \(job.measurements.angles.count + 1)", lineAxes: axes)
        changeGeometry {
            $0.constructions.append(contentsOf: newAxes)
            $0.angles.append(angle)
        }
        start(.select)
        showOtherAngles = true
        adjustment = .angle(angle.id)
        constructionSelection = axes
    }

    private func pickLineAnglePoint(_ point: MeasurePoint) {
        if points.count.isMultiple(of: 2) == false, let last = points.last,
           simd_distance(last.position, point.position) <= 1e-6 {
            issue = ui("Pick a different point.")
            return
        }
        points.append(point)
        guard points.count == 4 else { return }
        let left = MeasureConstruction(geometry: .axis(points[0], points[1]))
        let right = MeasureConstruction(geometry: .axis(points[2], points[3]))
        addLineAngle(axes: [left.id, right.id], newAxes: [left, right])
    }

    private var selectedSpheres: [UUID] {
        constructionSelection.filter { id in
            job.measurements.constructions.contains { $0.id == id && $0.isSphere && !$0.hidden }
        }
    }

    private func commandAvailable(_ command: MeasureCommand) -> Bool {
        switch command {
        case .pointPlane: selectedPlane != nil && model != nil
        case .sectionPlane: selectedPlane != nil
        case .sectionBody: selectedBody != nil
        case .adjustCut, .flipCut, .lookAlongCut, .circle, .profile, .sectionLine, .sectionPolyline: currentSection != nil
        case .paintPlane: model != nil
        case .lineAngle: selectedAxes.count == 2 || model != nil
        case .tiltedPlane: selectedPlane != nil || rotationTarget != nil
        case .fullModel: sectionTarget != nil
        case .sphereFromCircle: selectedCircle != nil
        case .sphereCenters: job.measurements.constructions.filter { $0.isSphere && !$0.hidden }.count >= 2
        case .axis, .screw, .distance, .polyline, .threePointAngle, .surfacePlane, .sphere, .sphereFit, .fit: model != nil
        case .freePlane: job.measurementFrame != nil
        case .rotate: rotationTarget != nil
        case .move: planeToMove != nil
        case .randomizeColor: job.canRandomizeBodyColors
        default: true
        }
    }

    private func toggleCommands() {
        showCommands.toggle()
        if showCommands {
            commandQuery = ""
            commandSelection = 0
        } else { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    private func paletteKey(_ event: NSEvent, aspect: CGFloat) -> Bool {
        guard showCommands, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        let matches = commandMatches
        switch event.keyCode {
        case 53: toggleCommands()
        case 125: commandSelection = min(commandSelection + 1, max(matches.count - 1, 0))
        case 126: commandSelection = max(commandSelection - 1, 0)
        case 36, 76:
            if matches.indices.contains(commandSelection) { runCommand(matches[commandSelection], aspect: aspect) }
        default: return false
        }
        return true
    }

    private func runCommand(_ command: MeasureCommand, aspect: CGFloat) {
        if showCommands { toggleCommands() }
        guard commandAvailable(command) else {
            switch command {
            case .pointPlane, .sectionPlane: issue = ui("Select one plane first")
            case .circle, .profile, .sectionPolyline: issue = ui("Turn on a section and look along it first")
            case .sphereFromCircle: issue = ui("Select a section circle first")
            case .sphereCenters: issue = ui("Create two visible spheres first")
            default: issue = ui("Select the required geometry first")
            }
            return
        }
        issue = nil
        switch command {
        case .select: start(.select)
        case .surfacePlane: start(.plane)
        case .freePlane: start(.freePlane)
        case .paintPlane: start(.fitBrush)
        case .sectionLine:
            start(.sectionLine)
            if let cut = currentSection { camera.orient(cut.normal) }
        case .lineAngle: beginLineAngle()
        case .tiltedPlane:
            if let reference = selectedPlane ?? rotationTarget?.id { beginTilt(from: reference) }
        case .planeAngle: beginCobb()
        case .threePointAngle: start(.points)
        case .distance: start(.distance)
        case .polyline: start(.polyline)
        case .sectionPolyline: beginSectionPolyline()
        case .axis: start(.axis)
        case .screw: start(.screw)
        case .pointPlane:
            start(.pointPlane)
            constructionPlane = selectedPlane
        case .circle, .profile:
            start(command == .circle ? .circle : .profile)
            if let currentSection { camera.orient(currentSection.normal) }
        case .sphere: start(.sphere)
        case .sphereFit: start(.sphereFit)
        case .sphereFromCircle:
            if let selectedCircle { newSphere(from: selectedCircle) }
        case .sphereCenters:
            let ids = selectedSpheres
            if ids.count == 2 { addConstruction(.sphereCenters(ids[0], ids[1])) }
            else {
                start(.sphereCenters)
                constructionSelection = Array(ids.prefix(1))
            }
        case .sectionPlane: if let selectedPlane { sectionOnPlane(selectedPlane) }
        case .sectionBody: if let selectedBody { sectionOnBody(selectedBody) }
        case .adjustCut:
            start(.select)
            showSectionControls = true
        case .flipCut: sectionFlipped.toggle()
        case .lookAlongCut: if let currentSection { camera.orient(currentSection.normal) }
        case .fullModel: sectionTarget = nil
        case .isolate: _ = job.toggleIsolation()
        case .randomizeColor: job.randomizeBodyColors()
        case .fit: if let model { camera.fit(model, aspect: aspect) }
        case .move: startPlaneMove()
        case .rotate:
            if let target = rotationTarget {
                start(.select)
                rotation = Rotation(original: target, viewAxis: SIMD3<Double>(camera.towardViewer))
            }
        }
    }

    private var enteredRadius: Double? {
        let input = sphereRadius.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(input), value.isFinite, value > 1e-6 else { return nil }
        return value
    }

    private func newSphere(from circle: SectionCircle) {
        start(.select)
        sphereRadius = circle.radius.formatted(.number.grouping(.never).precision(.fractionLength(0...6))
            .locale(interfaceLanguage.locale))
        circleForSphere = circle
    }

    private func addConstruction(_ geometry: MeasureConstruction.Geometry) {
        let item = MeasureConstruction(geometry: geometry)
        changeGeometry { $0.constructions.append(item) }
        start(.select)
        planeSelection = []
        adjustment = nil
        constructionSelection = [item.id]
    }

    private func pickConstruction(_ id: UUID, _ extending: Bool) {
        guard let item = job.measurements.constructions.first(where: { $0.id == id && !$0.hidden }) else { return }
        if tool == .sphereCenters {
            guard item.isSphere else { issue = ui("Choose the center of a sphere"); return }
            guard !constructionSelection.contains(id) else { issue = ui("Choose a different sphere"); return }
            constructionSelection.append(id)
            issue = nil
            if constructionSelection.count == 2 {
                addConstruction(.sphereCenters(constructionSelection[0], constructionSelection[1]))
            }
            return
        }
        start(.select)
        planeSelection = []
        adjustment = nil
        if extending {
            if let index = constructionSelection.firstIndex(of: id) { constructionSelection.remove(at: index) }
            else { constructionSelection.append(id) }
        } else { constructionSelection = [id] }
    }

    private func pickConstructionPoint(_ point: MeasurePoint) {
        if tool == .pointPlane {
            guard let constructionPlane, job.measurements.perpendicular(from: point.position, to: constructionPlane) != nil else {
                issue = ui("Select one plane first")
                return
            }
            addConstruction(.pointToPlane(point, constructionPlane))
            return
        }
        guard !points.contains(where: { simd_distance($0.position, point.position) < 1e-6 }) else {
            issue = ui("Pick a different point.")
            return
        }
        points.append(point)
        if tool == .axis, points.count == 2 { addConstruction(.axis(points[0], points[1])) }
        if tool == .screw, points.count == 2 {
            let count = job.measurements.constructions.filter { $0.screw != nil }.count
            let draft = ScrewTrajectory(name: ui("Screw %ld", count + 1),
                                        entry: points[0], tip: points[1], diameter: 5)
            screwDraft = ScrewDraft(trajectory: draft)
        }
        if tool == .sphere, points.count == 4 { finishSphere() }
    }

    private func finishSphere() {
        guard let geometry = SphereGeometry.fit(points.map(\.position)) else {
            if tool == .sphere, points.count == 4 { points.removeLast() }
            issue = ui("Pick at least four points that do not lie in one plane")
            return
        }
        addConstruction(.sphere(geometry))
    }

    private func beginSectionPolyline() {
        guard let cut = currentSection else { return }
        start(.sectionPolyline)
        camera.orient(cut.normal)
    }

    private func invalidateSectionPolyline() {
        guard tool == .sectionPolyline, sectionPolyline != nil else { return }
        start(.sectionPolyline)
        issue = ui("Section changed · pick the contour again")
    }

    private func showSavedSection(_ section: MeasuredSection) {
        guard let frame = job.measurementFrame,
              job.sectionSource(for: section.body)?.revision == section.revision else { return }
        let center = SIMD3<Float>((section.center - SIMD3<Double>(frame.center)) * (2 / Double(frame.diameter)))
        guard simd_length_squared(center).isFinite else { return }
        let cut = SectionCut(center: center, normal: SIMD3<Float>(section.normal),
                             tangent: SIMD3<Float>(section.tangent), body: section.cutBody)
        start(.select)
        activateSection(.body(cut))
        camera.orient(cut.normal)
    }

    private func pickSectionPolyline(_ pick: SectionPick, paths: [[SIMD2<Float>]],
                                     world: (SIMD2<Double>) -> SIMD3<Double>) {
        if let draft = sectionPolyline, draft.generation != pick.generation {
            invalidateSectionPolyline()
            return
        }
        guard let location = SectionProfileMeasurements.location(near: pick.position, in: paths),
              simd_distance(location.point, pick.position) <= pick.snapRadius,
              pick.pathBodies.indices.contains(location.path) else {
            issue = ui("Click closer to the section contour")
            return
        }
        if let draft = sectionPolyline, draft.path != location.path {
            issue = ui("Pick a point on the same contour")
            return
        }
        let body = pick.pathBodies[location.path]
        guard let source = job.sectionSource(for: body) else { return }
        if source.needsSTLUnits, confirmedSTLRevision != source.revision {
            pendingSTLRevision = source.revision
            confirmSTLUnits = true
            return
        }
        let point = MeasurePoint(body: body, position: world(location.point))
        if let last = points.last, simd_distance(last.position, point.position) <= 1e-6 {
            issue = ui("Pick a different point.")
            return
        }
        if sectionPolyline == nil {
            let planeID: UUID?
            if case .plane(let id) = sectionTarget { planeID = id } else { planeID = nil }
            let section = MeasuredSection(center: world(.zero), normal: SIMD3<Double>(pick.cut.normal),
                                          tangent: SIMD3<Double>(pick.cut.tangent), cutBody: pick.cut.body,
                                          planeID: planeID, body: body, revision: source.revision)
            sectionPolyline = SectionPolylineDraft(path: location.path, generation: pick.generation, section: section)
        }
        issue = nil
        points.append(point)
    }

    private func pickSection(_ pick: SectionPick) {
        guard let frame = job.measurementFrame else { return }
        if tool == .screw {
            let scale = Double(frame.diameter) / 2
            let p = SIMD3<Double>(pick.cut.center) + SIMD3<Double>(pick.cut.tangent) * pick.position.x
                + SIMD3<Double>(pick.cut.bitangent) * pick.position.y
            pickConstructionPoint(MeasurePoint(body: pick.cut.body ?? -1,
                                               position: SIMD3<Double>(frame.center) + p * scale))
            return
        }
        guard let paths = pick.paths else {
            issue = ui("Section contour is still being prepared")
            return
        }
        guard !paths.isEmpty else { issue = ui("The section does not intersect a visible body"); return }
        if sectionReference != pick.cut {
            points = []
            sectionSamples = []
            contourStart = nil
            sectionReference = pick.cut
        }
        let scale = Double(frame.diameter) / 2
        let tangent = SIMD3<Double>(pick.cut.tangent), bitangent = SIMD3<Double>(pick.cut.bitangent)
        func world(_ point: SIMD2<Double>) -> SIMD3<Double> {
            SIMD3<Double>(frame.center) + (SIMD3<Double>(pick.cut.center) + tangent * point.x + bitangent * point.y) * scale
        }
        if tool == .sectionPolyline {
            pickSectionPolyline(pick, paths: paths, world: world)
            return
        }
        if tool == .sectionLine {
            guard let end = SectionProfileMeasurements.location(near: pick.position, in: paths),
                  simd_distance(end.point, pick.position) <= pick.snapRadius else {
                issue = ui("Click closer to the section contour")
                return
            }
            if let start = contourStart {
                guard let line = SectionProfileMeasurements.fitLine(from: start, to: end, in: paths) else {
                    issue = ui("Pick a distinct point on the same contour")
                    return
                }
                addConstruction(.axis(MeasurePoint(body: -1, position: world(line.0)),
                                      MeasurePoint(body: -1, position: world(line.1))))
            } else {
                contourStart = end
                points = [MeasurePoint(body: -1, position: world(end.point))]
                issue = nil
            }
            return
        }
        var local = pick.position
        if tool == .circle {
            guard let contour = SectionProfileMeasurements.nearest(to: local, in: paths),
                  simd_distance(contour, local) <= pick.snapRadius else {
                issue = ui("Click closer to the section contour")
                return
            }
            local = contour
        }
        guard !sectionSamples.contains(where: { simd_distance($0, local) < 1e-6 }) else {
            issue = ui("Pick a different point.")
            return
        }
        issue = nil
        sectionSamples.append(local)
        points.append(MeasurePoint(body: -1, position: world(local)))

        if tool == .circle, sectionSamples.count == 3 {
            guard let circle = SectionCircle.through(sectionSamples[0], sectionSamples[1], local) else {
                sectionSamples.removeLast()
                points.removeLast()
                issue = ui("Choose three points that are spread out and not in a line")
                return
            }
            addConstruction(.circle(SectionCircle(center: world(circle.center), normal: SIMD3<Double>(pick.cut.normal),
                                                  tangent: tangent, radius: circle.radius * scale)))
        } else if tool == .profile, sectionSamples.count == 2 {
            let offsets = SectionProfileMeasurements.extremes(from: sectionSamples[0], to: local, in: paths)
            guard !offsets.isEmpty else {
                sectionSamples.removeLast()
                points.removeLast()
                issue = ui("No section offset between these endpoints")
                return
            }
            let geometry = SectionDeviation(top: points[0].position, bottom: points[1].position, offsets: offsets.map {
                ProfileOffset(point: world($0.point), foot: world($0.foot), signedMM: $0.signedDistance * scale)
            })
            addConstruction(.profile(geometry))
        }
    }

    private var constructionInspector: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(ui("Constructions")).font(.headline)
            ForEach(Array(job.measurements.constructions.enumerated()), id: \.element.id) { index, item in
                constructionRow(item, title: item.screw?.name ?? ui("%@ %ld", ui(item.titleKey), index + 1))
            }
        }
    }

    private func constructionRow(_ item: MeasureConstruction, title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: item.icon).foregroundStyle(.secondary).frame(width: 16)
                inspectorTitle(title, selected: constructionSelection.contains(item.id)) {
                    pickConstruction(item.id, NSEvent.modifierFlags.contains(.shift))
                }
                .disabled(item.hidden)
                visibility(item.hidden) {
                    changeGeometry { state in
                        if let i = state.constructions.firstIndex(where: { $0.id == item.id }) {
                            state.constructions[i].hidden.toggle()
                        }
                    }
                    constructionSelection.removeAll { $0 == item.id }
                }
                Menu {
                    if let trajectory = item.screw {
                        Button(ui("Edit Trajectory…")) {
                            screwDraft = ScrewDraft(existingID: item.id, trajectory: trajectory)
                        }
                    }
                    if case .circle(let circle) = item.geometry {
                        Button(ui("Sphere from Circle")) { newSphere(from: circle) }
                    }
                    Button(ui("Delete"), role: .destructive) { removeConstruction(item.id) }
                } label: {
                    Image(systemName: "ellipsis").accessibilityLabel(title)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            let details = constructionDetails(item)
            if !details.isEmpty {
                Text(details).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.leading, 22)
            }
        }
    }

    private func constructionDetails(_ item: MeasureConstruction) -> String {
        let values = displayedMeasurements.displayValues(for: item).map { lengthText($0, in: interfaceLanguage) }
        guard let value = values.first else { return "" }
        switch item.geometry {
        case .sphere:
            return "R " + value + (values.count > 1 ? " · RMS " + values[1] : "")
        case .circle: return "R " + value
        case .screw: return "Ø " + values.joined(separator: " × ")
        default: return values.joined(separator: " · ")
        }
    }

    private func removeConstruction(_ id: UUID) {
        changeGeometry {
            $0.angles.removeAll { $0.lineAxes?.contains(id) == true }
            $0.constructions.removeAll { item in
                if item.id == id { return true }
                if case .sphereCenters(let a, let b) = item.geometry { return a == id || b == id }
                return false
            }
        }
        constructionSelection.removeAll { $0 == id }
    }

    private func shiftAnnotation(_ angle: MeasureAngle, by millimetres: Double) {
        guard let section = job.measurements.geometry(for: angle)?.construction?.sectionNormal else { return }
        let direction = axis.vector - section * simd_dot(axis.vector, section)
        guard simd_length(direction) > 1e-6 else { return }
        changeAngle(angle.id) { angle in
            var placement = angle.placement ?? MeasureAnglePlacement()
            placement.offset += simd_normalize(direction) * millimetres
            angle.placement = placement
        }
    }

    private func select(_ target: Adjustment) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        start(.select)
        adjustment = target
        planeSelection = []
    }

    private func handleKey(_ event: NSEvent, aspect: CGFloat) -> Bool {
        if showCommands, paletteKey(event, aspect: aspect) { return true }
        if let planeMotion {
            if event.keyCode == 53 { _ = cancelTool() }
            if event.keyCode == 36 || event.keyCode == 76 { commitPlaneMove(motionDraft ?? planeMotion.original) }
            return true
        }
        if AppShortcut.movePlane.matches(event), tool == .select, rotation == nil, gizmoDrag == nil {
            if !event.isARepeat { startPlaneMove() }
            return true
        }
        if AppShortcut.matches("f", event: event), gizmoDrag == nil {
            if !event.isARepeat { toggleCommands() }
            return true
        }
        if AppShortcut.fit.matches(event, modifiers: .shift), let model, rotation == nil {
            if !event.isARepeat { camera.fit(model, aspect: aspect) }
            return true
        }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53, cancelTool() { return true }
        if tool == .fitPoints || tool == .fitFaces || tool == .fitBrush, event.keyCode == 36 || event.keyCode == 76 {
            commitFit()
            return true
        }
        if (tool == .polyline || tool == .sectionPolyline), event.keyCode == 36 || event.keyCode == 76 {
            commitLength(.polyline, section: sectionPolyline?.section)
            return true
        }
        if AppShortcut.planeAngle.matches(event), rotation == nil, gizmoDrag == nil {
            if !event.isARepeat { beginCobb() }
            return true
        }
        if tool == .sphereFit, event.keyCode == 36 || event.keyCode == 76 {
            finishSphere()
            return true
        }
        if var rotation {
            let shortcutAxes: [UInt16: MeasureAxis] = [7: .x, 16: .y, 6: .z]
            if let axis = key.flatMap({ MeasureAxis(rawValue: $0.uppercased()) }) ?? shortcutAxes[event.keyCode] {
                rotation.axis = axis
                self.rotation = rotation
                return true
            }
            switch event.keyCode {
            case 123, 124:
                rotation.degrees += event.keyCode == 123 ? -1 : 1
                self.rotation = rotation
                return true
            case 36, 76:
                commitRotation(rotation)
                return true
            case 53:
                self.rotation = nil
                return true
            default:
                return AppShortcut.rotatePlane.matches(event)
            }
        }
        guard AppShortcut.rotatePlane.matches(event) else { return false }
        guard tool == .select, gizmoDrag == nil else { return false }
        guard let plane = rotationTarget else {
            issue = ui("Select a visible plane or a plane angle to rotate with %@", AppShortcut.rotatePlane.key.uppercased())
            return true
        }
        issue = nil
        rotation = Rotation(original: plane, viewAxis: simd_normalize(SIMD3<Double>(camera.towardViewer)))
        return true
    }

    private func startPlaneMove() {
        guard let plane = planeToMove, let frame = job.measurementFrame else {
            issue = ui("Select one plane first")
            return
        }
        start(.select)
        planeMotion = PlaneCursorMotion(original: plane, right: SIMD3<Double>(camera.right),
                                        up: SIMD3<Double>(camera.up), millimetresPerSceneUnit: Double(frame.diameter) / 2)
    }

    private func movePlane(_ offset: SIMD2<Double>, finished: Bool) {
        guard let plane = planeMotion?.plane(offset: offset) else { return }
        if finished { commitPlaneMove(plane) }
        else { motionDraft = plane }
    }

    private func commitPlaneMove(_ plane: MeasurePlane) {
        changePlane(plane.id) { $0 = plane }
        planeMotion = nil
        motionDraft = nil
    }

    private func dragRotation(_ distance: CGFloat, finished: Bool) {
        guard var rotation else { return }
        rotation.dragDegrees = Double(distance) * 0.5
        if finished { commitRotation(rotation) }
        else { self.rotation = rotation }
    }

    private func commitRotation(_ rotation: Rotation) {
        let plane = rotation.plane
        changePlane(plane.id) { $0 = plane }
        self.rotation = nil
    }

    private func remember(_ edit: Edit) {
        if history.count == 50 { history.removeFirst() }
        history.append(edit)
    }

    private func changeGeometry(_ change: (inout Measurements) -> Void) {
        let original = job.measurements
        var updated = original
        change(&updated)
        guard updated != original else { return }
        updated.resolveAttachments()
        guard updated != original else { return }
        remember(.geometry(original, first: firstPlane, second: secondPlane, selection: adjustment,
                           planes: planeSelection, constructions: constructionSelection))
        job.measurements = updated
    }

    private func changePlane(_ id: UUID, _ change: (inout MeasurePlane) -> Void) {
        changeGeometry {
            guard let previous = $0.planes.first(where: { $0.id == id }) else { return }
            var next = previous
            change(&next)
            $0.setEditedPlane(next, previous: previous)
        }
    }

    private func changeAngle(_ id: UUID, _ change: (inout MeasureAngle) -> Void) {
        changeGeometry {
            guard let index = $0.angles.firstIndex(where: { $0.id == id }) else { return }
            change(&$0.angles[index])
        }
    }

    private func setProjection(_ mode: MeasureProjection, for id: UUID) {
        changeAngle(id) {
            $0.viewNormal = mode == .view ? SIMD3<Double>(camera.towardViewer) : nil
            $0.projection = mode
        }
        issue = nil
    }

    @discardableResult
    private func removeBodies(_ ids: Set<Int>) -> Bool {
        guard job.deleteMeasureBodies(ids) else { return false }
        start(.select)
        remember(.deletedBodies)
        return true
    }

    private func undo() -> Bool {
        if cancelTool() { return true }
        guard let edit = history.popLast() else { return true }
        start(.select)
        switch edit {
        case .deletedBodies: return job.undoDeletion()
        case .geometry(let measurements, let first, let second, let selection, let planes, let previousConstructions):
            job.measurements = measurements
            firstPlane = first
            secondPlane = second
            adjustment = selection
            planeSelection = planes
            constructionSelection = previousConstructions
        }
        return true
    }

    private func selectPlane(_ id: UUID, extending: Bool) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        start(.select)
        if extending {
            if let index = planeSelection.firstIndex(of: id) { planeSelection.remove(at: index) }
            else { planeSelection.append(id) }
        } else {
            planeSelection = [id]
        }
        adjustment = planeSelection.last.map { .plane($0) }
        constructionSelection = []
    }

    private func beginCobb() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        if planeSelection.count == 2,
           planeSelection.allSatisfy({ id in job.measurements.planes.contains { $0.id == id && $0.geometry != nil } }) {
            addCobb(a: planeSelection[0], b: planeSelection[1])
        } else if tool != .cobb {
            start(.cobb)
        }
    }

    private func addCobb(a: UUID, b: UUID, newPlanes: [MeasurePlane] = []) {
        let name = "Cobb Angle \(job.measurements.cobbAngles.count + 1)"
        let angle = PlaneAngleMeasurement(name: name, planeA: a, planeB: b)
        changeGeometry {
            $0.planes.append(contentsOf: newPlanes)
            $0.cobbAngles.append(angle)
        }
        start(.select)
        planeSelection = [a, b]
        adjustment = .cobb(angle.id)
    }

    private func changeCobb(_ id: UUID, _ change: (inout PlaneAngleMeasurement) -> Void) {
        changeGeometry {
            guard let index = $0.cobbAngles.firstIndex(where: { $0.id == id }) else { return }
            change(&$0.cobbAngles[index])
        }
    }

    private func cancelTool() -> Bool {
        guard tool != .select || planeMotion != nil || rotation != nil || gizmoDrag != nil else { return false }
        start(.select)
        return true
    }

    private func pickCobb(_ point: MeasurePoint, normal: SIMD3<Double>) {
        guard canSample(point) else { return }
        recordSample(point, normal: normal)
        guard points.count == 3 else { return }
        guard let surface = PlaneFit.surface(points.map { PlaneFitSample(point: $0) }, normalHint: sampleNormal,
                                             preferredAxis: SIMD3<Double>(camera.right)) else {
            points = []
            resetFitSamples()
            issue = ui("Choose three points that are spread out and not in a line")
            return
        }
        if let a = cobbDraftA {
            let b = MeasurePlane(name: nextCobbPlaneName("B"), points: points, surface: surface)
            addCobb(a: a.id, b: b.id, newPlanes: [a, b])
        } else {
            cobbDraftA = MeasurePlane(name: nextCobbPlaneName("A"), points: points, surface: surface)
            points = []
            resetFitSamples()
        }
    }

    private func nextCobbPlaneName(_ letter: String) -> String {
        let count = job.measurements.cobbAngles.count
        return count == 0 ? "Plane \(letter)" : "Plane \(letter) · \(count + 1)"
    }

    private func canSample(_ point: MeasurePoint) -> Bool {
        if let first = points.first, first.body != point.body {
            issue = ui("Pick the remaining samples on the same body")
            return false
        }
        if points.contains(where: { simd_distance($0.position, point.position) < 1e-6 }) {
            issue = ui("Choose a different point")
            return false
        }
        return true
    }

    private func recordSample(_ point: MeasurePoint, normal: SIMD3<Double>) {
        points.append(point)
        sampleNormal += simd_dot(sampleNormal, normal) < 0 ? -normal : normal
    }

    private func resetFitSamples() {
        samples = []
        sampleNormal = .zero
        sampledFaces = []
        paintedTriangles = []
    }

    private func pickFit(_ point: MeasurePoint, hit: MeasureHit, frame: PreviewMesh.Frame) {
        guard canSample(point) else { return }
        if tool == .fitFaces || tool == .fitBrush {
            guard hit.triangle.count == 3 else { issue = ui("No triangle under the cursor"); return }
            guard !sampledFaces.contains(hit.faceIndex) else { issue = ui("This triangle is already selected"); return }
            let vertices = hit.triangle.map { vertex in
                MeasurePoint(body: hit.body,
                             position: SIMD3<Double>(vertex) * (Double(frame.diameter) / 2) + SIMD3<Double>(frame.center))
            }
            let integration = PlaneFit.triangle(vertices[0], vertices[1], vertices[2])
            guard !integration.isEmpty else { issue = ui("Pick a nondegenerate triangle"); return }
            sampledFaces.insert(hit.faceIndex)
            samples.append(contentsOf: integration)
            if tool == .fitBrush {
                let bias: Float = simd_dot(hit.normal, camera.towardViewer) < 0 ? -0.0002 : 0.0002
                paintedTriangles.append(hit.triangle.map { $0 + hit.normal * bias })
            }
        } else {
            samples.append(PlaneFitSample(point: point))
        }
        recordSample(point, normal: SIMD3<Double>(hit.normal))
    }

    private func paintFit(_ hits: [MeasureHit]) {
        guard let frame = job.measurementFrame else { return }
        let body = points.first?.body ?? hits.first?.body
        let halfDiameter = Double(frame.diameter) / 2
        for hit in hits where hit.body == body && !sampledFaces.contains(hit.faceIndex) {
            let world = SIMD3<Double>(frame.center) + SIMD3<Double>(hit.point) * halfDiameter
            pickFit(MeasurePoint(body: hit.body, position: world), hit: hit, frame: frame)
        }
    }

    private func commitFit() {
        let edited = job.measurements.planes.first { $0.id == editing }
        let preferred = edited?.geometry?.tangent ?? SIMD3<Double>(camera.right)
        guard let surface = PlaneFit.surface(samples, normalHint: sampleNormal, preferredAxis: preferred) else {
            issue = ui("Pick at least three noncollinear points or one nondegenerate triangle")
            return
        }
        let statistics = PlaneFit.statistics(samples, for: surface, areaWeighted: tool != .fitPoints)
        let anchors = tool == .fitBrush ? [] : points
        if let edited {
            changePlane(edited.id) {
                $0.points = anchors
                $0.surface = surface
                $0.fitStatistics = statistics
            }
            selectPlane(edited.id, extending: false)
        } else {
            let plane = MeasurePlane(name: "Plane \(job.measurements.planes.count + 1)", points: anchors,
                                     surface: surface, fitStatistics: statistics)
            changeGeometry { $0.planes.append(plane) }
            selectPlane(plane.id, extending: false)
        }
    }

    private func dragGizmo(_ event: MeasureGizmoEvent) {
        guard let frame = job.measurementFrame else { return }
        switch event {
        case .begin(let handle, let pointer, let fine):
            guard let plane = rotationTarget, plane.geometry != nil else { return }
            gizmoDrag = PlaneGizmoDrag(original: plane, handle: handle, start: pointer, fine: fine,
                                       viewNormal: SIMD3<Double>(camera.towardViewer))
            issue = nil
        case .change(let pointer):
            gizmoDraft = gizmoDrag?.plane(at: pointer, in: frame)
        case .end(let pointer):
            guard let plane = gizmoDrag?.plane(at: pointer, in: frame) else { return }
            changePlane(plane.id) { $0 = plane }
            gizmoDraft = nil
            gizmoDrag = nil
        }
    }

    private func pick(_ hit: MeasureHit) {
        guard let frame = job.measurementFrame else { return }
        let position = SIMD3<Double>(hit.point) * (Double(frame.diameter) / 2) + SIMD3<Double>(frame.center)
        let point = MeasurePoint(body: hit.body, position: position)
        issue = nil
        switch tool {
        case .freePlane:
            placeFreePlane(point, size: Double(hit.bodySpan) * Double(frame.diameter) * 0.25)
            return
        case .axis, .screw, .pointPlane, .sphere, .sphereFit:
            pickConstructionPoint(point)
            return
        case .circle, .profile, .sphereCenters, .sectionLine, .sectionPolyline, .fitBrush:
            return
        case .distance, .polyline:
            if let last = points.last, simd_distance(last.position, point.position) <= 1e-6 {
                issue = ui("Pick a different point.")
                return
            }
            points.append(point)
            if tool == .distance && points.count == 2 { commitLength(.distance) }
            return
        case .lineAngle:
            if hit.edgeRequested {
                guard points.count.isMultiple(of: 2), let edge = hit.pickedEdge, edge.count == 2 else {
                    issue = ui("Pick near a mesh edge or finish the current line first")
                    return
                }
                let endpoints = edge.map { vertex in
                    MeasurePoint(body: hit.body, position: SIMD3<Double>(frame.center)
                        + SIMD3<Double>(vertex) * (Double(frame.diameter) / 2))
                }
                for endpoint in endpoints { pickLineAnglePoint(endpoint) }
            } else {
                pickLineAnglePoint(point)
            }
            return
        case .cobb:
            pickCobb(point, normal: SIMD3<Double>(hit.normal))
            return
        case .fitPoints, .fitFaces:
            pickFit(point, hit: hit, frame: frame)
            return
        default:
            break
        }
        if tool == .plane {
            let bodySize = Double(hit.bodySpan) * Double(frame.diameter) / 2
            guard let surface = MeasureSurface(anchor: point, normal: SIMD3<Double>(hit.normal),
                                               preferredAxis: SIMD3<Double>(camera.right),
                                               size: max(bodySize * 0.35, Double(frame.diameter) * 0.01)) else {
                issue = ui("Could not determine the surface direction. Pick another point.")
                return
            }
            if let editing, job.measurements.planes.contains(where: { $0.id == editing }) {
                changePlane(editing) {
                    $0.surface = surface
                    $0.points = []
                }
                adjustment = .plane(editing)
                planeSelection = [editing]
            } else {
                let plane = MeasurePlane(name: "Plane \(job.measurements.planes.count + 1)", points: [], surface: surface)
                changeGeometry { $0.planes.append(plane) }
                if firstPlane == nil { firstPlane = plane.id }
                else if secondPlane == nil { secondPlane = plane.id }
                adjustment = .plane(plane.id)
                planeSelection = [plane.id]
            }
        } else {
            points.append(point)
            guard points.count == 3 else { return }
            let angle = MeasureAngle(name: "Angle \(job.measurements.angles.count + 1)", points: points)
            guard job.measurements.geometry(for: angle) != nil else {
                points = []
                issue = ui("The angle needs two nonzero rays. Pick points A, B and C again.")
                return
            }
            if let editing, job.measurements.angles.contains(where: { $0.id == editing }) {
                changeAngle(editing) { $0.points = points }
                adjustment = .angle(editing)
            } else {
                changeGeometry { $0.angles.append(angle) }
                adjustment = .angle(angle.id)
            }
            showOtherAngles = true
        }
        start(.select)
    }

    private func placeFreePlaneOnView(_ scenePoint: SIMD3<Float>) {
        guard let frame = job.measurementFrame else { return }
        let world = SIMD3<Double>(frame.center) + SIMD3<Double>(scenePoint) * (Double(frame.diameter) * 0.5)
        placeFreePlane(MeasurePoint(body: -1, position: world), size: Double(frame.diameter) * 0.12)
    }

    private func placeFreePlane(_ anchor: MeasurePoint, size: Double) {
        guard let frame = job.measurementFrame,
              let surface = MeasureSurface(anchor: anchor, normal: SIMD3<Double>(camera.towardViewer),
                                           preferredAxis: SIMD3<Double>(camera.right),
                                           size: max(size, Double(frame.diameter) * 0.02)) else { return }
        let count = job.measurements.planes.count + 1
        let plane = MeasurePlane(name: "Free Plane \(count)", points: [], surface: surface)
        changeGeometry { $0.planes.append(plane) }
        selectPlane(plane.id, extending: false)
    }

    private func commitLength(_ kind: MeasureLength.Kind, section: MeasuredSection? = nil) {
        if let section, job.sectionSource(for: section.body)?.revision != section.revision {
            invalidateSectionPolyline()
            return
        }
        let result = MeasureLength(kind: kind, points: points, section: section)
        guard result.millimetres != nil else {
            issue = ui("Pick at least two different points.")
            return
        }
        changeGeometry { $0.lengths.append(result) }
        start(.select)
    }

    private func addPlaneAngle() {
        guard let firstPlane, let secondPlane, firstPlane != secondPlane else { return }
        let angle = MeasureAngle(name: "Angle \(job.measurements.angles.count + 1)",
                                 planes: [firstPlane, secondPlane], projection: projection,
                                 viewNormal: projection == .view ? SIMD3<Double>(camera.towardViewer) : nil)
        guard job.measurements.geometry(for: angle) != nil else {
            issue = projection == .view
                ? ui("A plane faces the camera directly. Rotate the model or choose 3D.")
                : ui("A plane has no unique trace in this projection. Choose another projection.")
            return
        }
        changeGeometry { $0.angles.append(angle) }
        adjustment = .angle(angle.id)
        issue = nil
    }

    private func remove(_ plane: MeasurePlane) {
        rotation = nil
        changeGeometry {
            $0.angles.removeAll { $0.planes.contains(plane.id) }
            for index in $0.angles.indices where $0.angles[index].signedPlane == plane.id {
                $0.angles[index].signedPlane = nil
            }
            for index in $0.planes.indices where $0.planes[index].attachment?.parent == plane.id {
                $0.planes[index].attachment = nil
            }
            $0.cobbAngles.removeAll { $0.references(plane.id) }
            $0.planes.removeAll { $0.id == plane.id }
            $0.constructions.removeAll { $0.referencesPlane(plane.id) }
        }
        planeSelection.removeAll { $0 == plane.id }
        if firstPlane == plane.id { firstPlane = nil }
        if secondPlane == plane.id { secondPlane = nil }
        if editing == plane.id { start(.select) }
    }

    private func angleValue(_ angle: MeasureAngle) -> String {
        guard let value = displayedMeasurements.geometry(for: angle)?.degrees else {
            return ui(angle.signedPlane == nil ? "Undefined projection" : "Unstable projection")
        }
        return lineAngleText(value, signed: angle.signedPlane != nil, in: interfaceLanguage)
    }
}

private struct PlaneGizmoDrag {
    let original: MeasurePlane
    let handle: MeasureHandle
    let start: MeasurePointer
    let fine: Bool
    let viewNormal: SIMD3<Double>

    func plane(at pointer: MeasurePointer, in frame: PreviewMesh.Frame) -> MeasurePlane {
        guard let pose = original.geometry else { return original }
        let gain = fine ? 0.2 : 1
        let mmPerSceneUnit = Double(frame.diameter) / 2
        let center = (pose.center - SIMD3<Double>(frame.center)) / mmPerSceneUnit
        let delta = pointer.position - start.position
        let axis: SIMD3<Double>
        switch handle {
        case .move, .view: axis = viewNormal
        case .slide, .spin: axis = pose.normal
        case .tiltU: axis = pose.tangent
        case .tiltV: axis = simd_cross(pose.normal, pose.tangent)
        }

        var transformed = original
        if handle == .move {
            func position(_ pointer: MeasurePointer) -> SIMD3<Double>? {
                let slope = simd_dot(axis, pointer.rayDirection)
                guard abs(slope) > 1e-6 else { return nil }
                let distance = simd_dot(axis, center - pointer.rayOrigin) / slope
                return pointer.rayOrigin + pointer.rayDirection * distance
            }
            if let a = position(start), let b = position(pointer) {
                transformed.translate(by: (b - a) * mmPerSceneUnit * gain)
            }
        } else if handle == .slide {
            func alongAxis(_ pointer: MeasurePointer) -> Double? {
                let b = simd_dot(axis, pointer.rayDirection)
                let denominator = 1 - b * b
                guard denominator > 0.035 else { return nil }
                let w = pointer.rayOrigin - center
                return (simd_dot(axis, w) - b * simd_dot(pointer.rayDirection, w)) / denominator
            }
            let distance: Double
            if let a = alongAxis(start), let b = alongAxis(pointer) { distance = b - a }
            else { distance = delta.y * start.unitsPerPoint }
            transformed.translate(alongNormal: min(4, max(-4, distance)) * mmPerSceneUnit * gain)
        } else {
            func radial(_ pointer: MeasurePointer) -> SIMD3<Double>? {
                let slope = simd_dot(axis, pointer.rayDirection)
                guard abs(slope) > 0.12 else { return nil }
                let distance = simd_dot(axis, center - pointer.rayOrigin) / slope
                let offset = pointer.rayOrigin + pointer.rayDirection * distance - center
                let length = simd_length(offset)
                return length > 1e-8 ? offset / length : nil
            }
            let degrees: Double
            if let a = radial(start), let b = radial(pointer) {
                degrees = atan2(simd_dot(axis, simd_cross(a, b)), simd_dot(a, b)) * 180 / .pi
            } else {
                degrees = (delta.x - delta.y) * 0.5
            }
            if degrees.isFinite, abs(degrees) > 1e-10 { transformed.rotate(around: axis, degrees: degrees * gain) }
        }
        return transformed
    }
}

struct MeasureOverlay: Equatable {
    var pickScrewCylinder = false
    var measurements: Measurements
    let draft: [MeasurePoint]
    let frame: PreviewMesh.Frame
    let selected: Set<UUID>
    let gizmo: UUID?
    var activeGroup: UUID? = nil
    var language: InterfaceLanguage = .english
    var selectedConstructions: Set<UUID> = []
    var paintedTriangles: [[SIMD3<Float>]] = []
}

private struct MeasureGroupStyle {
    let first: NSColor
    let second: NSColor
    let angle: NSColor

    static func at(_ index: Int) -> Self {
        let palette: [Self] = [
            .init(first: .systemRed, second: .systemCyan, angle: NSColor(srgbRed: 0.78, green: 0.58, blue: 1, alpha: 1)),
            .init(first: .systemOrange, second: .systemMint, angle: NSColor(srgbRed: 1, green: 0.79, blue: 0.4, alpha: 1)),
            .init(first: .systemPink, second: .systemGreen, angle: NSColor(srgbRed: 1, green: 0.62, blue: 0.75, alpha: 1)),
            .init(first: .systemYellow, second: .systemIndigo, angle: NSColor(srgbRed: 0.55, green: 0.85, blue: 1, alpha: 1))
        ]
        return palette[index % palette.count]
    }
}

private func lineAngleText(_ value: Double, signed: Bool, in language: InterfaceLanguage) -> String {
    let number = value.formatted(.number.precision(.fractionLength(2)).locale(language.locale))
    return (signed && value > 0 ? "+" : "") + number + "°"
}

private func lengthText(_ value: Double, in language: InterfaceLanguage) -> String {
    language.text("%@ mm", arguments: [
        value.formatted(.number.precision(.fractionLength(0...2)).locale(language.locale))
    ])
}

enum MeasureDrawing {
    static let constructionCategory = 1 << 10
    static let gizmoName = "measureGizmo"
    static let viewRingName = "measureViewRing"

    static func draw(_ overlay: MeasureOverlay) -> SCNNode {
        let measurements = overlay.measurements
        let draft = overlay.draft
        let frame = overlay.frame
        let root = SCNNode()
        let scale = 2 / Double(frame.diameter)
        func scenePoint(_ point: SIMD3<Double>) -> SIMD3<Float> {
            SIMD3<Float>((point - SIMD3<Double>(frame.center)) * scale)
        }

        func planeColor(_ index: Int) -> NSColor {
            paperInk(index.isMultiple(of: 2) ? .systemCyan : .systemOrange)
        }

        let painted = overlay.paintedTriangles.flatMap { $0 }
        if !painted.isEmpty {
            let vertices = painted.map { SCNVector3($0.x, $0.y, $0.z) }
            let patch = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                elements: [SCNGeometryElement(indices: vertices.indices.map(UInt32.init), primitiveType: .triangles)])
            node(patch, color: NSColor.systemTeal.withAlphaComponent(0.45), in: root, occluded: true)
        }
        let visibleGroups = measurements.cobbAngles.enumerated().filter { !$0.element.hidden }
        for (index, plane) in measurements.planes.enumerated() where !plane.hidden {
            guard let shape = plane.geometry else { continue }
            let center = scenePoint(shape.center)
            let u = SIMD3<Float>(shape.tangent), v = SIMD3<Float>(simd_cross(shape.normal, shape.tangent))
            let extent = max(Float(shape.size * scale * 0.58), 0.015)
            let a = (u + v) * extent, b = (u - v) * extent
            let corners = [center + a, center + b, center - a, center - b]
            let group = visibleGroups.first { $0.element.id == overlay.activeGroup && $0.element.references(plane.id) }
                ?? visibleGroups.first { $0.element.references(plane.id) }
            let color = group.map {
                let style = MeasureGroupStyle.at($0.offset)
                return paperInk($0.element.planeA == plane.id ? style.first : style.second)
            } ?? planeColor(index)
            let source = SCNGeometrySource(vertices: corners.map { SCNVector3($0.x, $0.y, $0.z) })
            let fill = SCNGeometry(sources: [source],
                                   elements: [SCNGeometryElement(indices: [UInt16(0), 1, 2, 0, 2, 3],
                                                                 primitiveType: .triangles)])
            let picked = overlay.selected.contains(plane.id) || overlay.gizmo == plane.id
            let surface = node(fill, color: color.withAlphaComponent(picked ? 0.28 : 0.16), in: root, occluded: true)
            surface.name = plane.id.uuidString
            surface.categoryBitMask = MeasureHandle.planeCategory
            surface.renderingOrder = 10
            stroke(corners + [corners[0]], color.withAlphaComponent(picked ? 0.95 : 0.7), in: root, occluded: true)
            var grid: [SIMD3<Float>] = []
            for cell in -2...2 {
                let step = Float(cell) * extent / 3
                grid += [center + step * u - extent * v, center + step * u + extent * v,
                         center + step * v - extent * u, center + step * v + extent * u]
            }
            let indices = grid.indices.map(UInt32.init)
            lines(grid, indices: indices, color.withAlphaComponent(picked ? 0.47 : 0.28), in: root, occluded: true)
            if let group, visibleGroups.count > 1 {
                let role = overlay.language.planeRole(first: group.element.planeA == plane.id)
                drawLabel("\(group.offset + 1)\(role)", at: corners[0], size: min(max(extent * 0.13, 0.012), 0.034),
                          color: color, in: root, occluded: true)
            }
            if overlay.gizmo == plane.id {
                handles(at: center, normal: SIMD3<Float>(shape.normal), tangent: u, bitangent: v, in: root)
            }
        }
        for angle in measurements.angles where !angle.hidden {
            guard let shape = measurements.geometry(for: angle) else { continue }
            let drawing = SCNNode()
            root.addChildNode(drawing)
            let center = scenePoint(shape.center)
            let first = SIMD3<Float>(shape.first), second = SIMD3<Float>(shape.second)
            let radius = max(Float(shape.extent * scale * 0.32), 0.018)
            let color = paperInk(.systemYellow)
            if let construction = shape.construction {
                let traces = [
                    (construction.firstAnchor, construction.firstFoot, construction.firstTrace),
                    (construction.secondAnchor, construction.secondFoot, construction.secondTrace)
                ]
                for (index, trace) in traces.enumerated() {
                    let id = angle.planes[index]
                    let traceColor = measurements.planes.firstIndex(where: { $0.id == id })
                        .map(planeColor) ?? DraftingPaper.ink
                    let anchor = scenePoint(trace.0), foot = scenePoint(trace.1)
                    let axis = SIMD3<Float>(trace.2)
                    let guide = min(max(radius * 1.7, 0.025), 0.45)
                    let footOffset = simd_dot(foot - anchor, axis)
                    let intersectionOffset = construction.traceIntersection.map {
                        simd_dot(scenePoint($0) - anchor, axis)
                    }
                    let start = min(0, footOffset) - guide
                    let end = max(0, footOffset) + guide
                    line(anchor + axis * min(start, intersectionOffset ?? start),
                         anchor + axis * max(end, intersectionOffset ?? end), traceColor, in: drawing)
                    let ray = index == 0 ? first : second
                    let distance = simd_dot(foot - center, ray)
                    let extensionEnd = center + ray * radius
                    if distance < 0 {
                        stroke([foot, extensionEnd], DraftingPaper.ink, in: drawing)
                    } else {
                        stroke([center, distance < radius ? extensionEnd : foot], DraftingPaper.ink, in: drawing)
                    }
                }
            } else if angle.lineAxes != nil {
                stroke([center + first * radius * 1.3, center, center + second * radius * 1.3], color, in: drawing)
            } else if angle.points.count == 3 {
                line(center, scenePoint(angle.points[0].position), color, in: drawing)
                line(center, scenePoint(angle.points[2].position), color, in: drawing)
            }
            if shape.construction == nil { dot(center, color, in: drawing) }
            arc(shape, center: center, radius: radius, section: shape.construction?.sectionNormal,
                value: lineAngleText(shape.degrees, signed: angle.signedPlane != nil, in: overlay.language),
                color: shape.construction == nil ? color : DraftingPaper.ink, in: drawing)
        }

        for (index, angle) in visibleGroups {
            guard let shape = measurements.cobbGeometry(for: angle) else { continue }
            let drawing = SCNNode()
            root.addChildNode(drawing)
            let style = MeasureGroupStyle.at(index)
            let angleInk = paperInk(style.angle)
            for (path, trace, color) in [(shape.firstPath, shape.firstTrace, paperInk(style.first)),
                                         (shape.secondPath, shape.secondTrace, paperInk(style.second))] {
                let positions = path.map(scenePoint)
                let trace = trace.map(scenePoint)
                line(trace[0], trace[1], color, radius: 0.0014, in: drawing)
                stroke(Array(positions.prefix(2)), color.withAlphaComponent(0.7), in: drawing)
                stroke(Array(positions.suffix(2)), angleInk, in: drawing)
                dot(positions[2], color, radius: 0.003, in: drawing)
            }
            let radius = max(Float(shape.arc.extent * scale * 0.38), 0.013)
            let center = scenePoint(shape.arc.center)
            for ray in [shape.arc.first, shape.arc.second] {
                stroke([center, center + SIMD3<Float>(ray) * radius * 1.12], angleInk, in: drawing)
            }
            let prefix = visibleGroups.count > 1 ? "\(index + 1) · " : ""
            let value = cobbDegrees(shape.arc.degrees, in: overlay.language)
            arc(shape.arc, center: center, radius: radius, section: shape.section,
                value: "\(prefix)\(angle.projection.title(in: overlay.language)) · \(value)", color: angleInk, in: drawing)
        }

        for length in measurements.lengths where !length.hidden {
            guard let value = length.millimetres else { continue }
            let positions = length.points.map { scenePoint($0.position) }
            let color = paperInk(.systemMint)
            stroke(positions, color, in: root)
            if length.section != nil, let first = positions.first, let last = positions.last,
               let chord = length.chord {
                for point in positions { dot(point, color, radius: 0.003, in: root) }
                let middle = (positions[(positions.count - 1) / 2] + positions[positions.count / 2]) / 2
                let sagitta = length.sagitta
                let bitangent = length.section.map { SIMD3<Float>(simd_cross($0.normal, $0.tangent)) } ?? SIMD3(0, 1, 0)
                drawLabel("L " + lengthText(value, in: overlay.language), at: middle + bitangent * 0.035,
                          size: 0.017, color: color, in: root)
                stroke([first, last], DraftingPaper.ink, in: root)
                drawLabel("C " + lengthText(chord, in: overlay.language), at: (first + last) / 2 - bitangent * 0.028,
                          size: 0.017, color: DraftingPaper.ink, in: root)
                if let sagitta, abs(sagitta.signedMM) > 1e-6 {
                    let peak = scenePoint(sagitta.point), foot = scenePoint(sagitta.foot)
                    stroke([peak, foot], DraftingPaper.ink, in: root)
                    let sign = sagitta.signedMM > 0 ? "+" : ""
                    drawLabel("h " + sign + lengthText(sagitta.signedMM, in: overlay.language),
                              at: (peak + foot) / 2, size: 0.017, color: DraftingPaper.ink, in: root)
                } else {
                    let value = sagitta == nil ? overlay.language.text("Undefined") : lengthText(0, in: overlay.language)
                    drawLabel("h " + value, at: (first + last) / 2 + bitangent * 0.07,
                              size: 0.017, color: DraftingPaper.ink, in: root)
                }
            } else if let first = positions.first, let last = positions.last {
                dot(first, color, radius: 0.003, in: root)
                dot(last, color, radius: 0.003, in: root)
                let middle = (positions[(positions.count - 1) / 2] + positions[positions.count / 2]) / 2
                drawLabel(lengthText(value, in: overlay.language), at: middle, size: 0.017, color: color, in: root)
            }
        }
        drawConstructions(overlay, in: root)
        stroke(draft.map { scenePoint($0.position) }, DraftingPaper.ink, in: root)
        for point in draft { dot(scenePoint(point.position), DraftingPaper.ink, in: root) }
        return root
    }

    private static func drawConstructions(_ overlay: MeasureOverlay, in root: SCNNode) {
        let model = overlay.measurements
        let scale = 2 / Double(overlay.frame.diameter)
        func scene(_ point: SIMD3<Double>) -> SIMD3<Float> {
            SIMD3<Float>((point - SIMD3<Double>(overlay.frame.center)) * scale)
        }
        func ring(_ center: SIMD3<Float>, radius: Float, u: SIMD3<Float>, v: SIMD3<Float>, ink: NSColor) {
            guard radius.isFinite, radius > 0 else { return }
            let vertices = (0...72).map { i -> SIMD3<Float> in
                let t = Float(i) * 2 * .pi / 72
                return center + (u * cos(t) + v * sin(t)) * radius
            }
            stroke(vertices, ink, in: root)
        }
        func centerMarker(_ center: SIMD3<Float>, item: MeasureConstruction, ink: NSColor) {
            dot(center, ink, radius: 0.005, in: root)
            let pick = node(SCNSphere(radius: 0.024), color: .white, in: root)
            pick.geometry?.firstMaterial?.colorBufferWriteMask = []
            pick.categoryBitMask = constructionCategory
            pick.name = item.id.uuidString
            pick.simdPosition = center
        }
        func label(_ value: Double, prefix: String = "", at point: SIMD3<Float>, ink: NSColor, signed: Bool = false) {
            let sign = signed && value > 0 ? "+" : ""
            drawLabel(prefix + sign + lengthText(value, in: overlay.language), at: point, size: 0.018, color: ink, in: root)
        }
        func segment(_ from: SIMD3<Double>, _ to: SIMD3<Double>, value: Double, ink: NSColor, signed: Bool = false) {
            let a = scene(from), b = scene(to)
            stroke([a, b], ink, in: root)
            dot(a, ink, radius: 0.004, in: root)
            dot(b, ink, radius: 0.004, in: root)
            label(value, at: (a + b) * 0.5, ink: ink, signed: signed)
        }

        for item in model.constructions where !item.hidden {
            let ink = paperInk(overlay.selectedConstructions.contains(item.id) ? .systemOrange : .systemMint)
            switch item.geometry {
            case .axis(let a, let b):
                segment(a.position, b.position, value: simd_distance(a.position, b.position), ink: ink)
            case .screw(let trajectory):
                guard trajectory.isValid else { continue }
                let a = scene(trajectory.entry.position), b = scene(trajectory.tip.position)
                let midpoint = (a + b) * 0.5
                let envelope = SCNCylinder(radius: trajectory.diameter * scale / 2, height: trajectory.length * scale)
                let preview = node(envelope, color: ink.withAlphaComponent(0.25), in: root)
                if overlay.pickScrewCylinder {
                    preview.name = item.id.uuidString
                    preview.categoryBitMask = constructionCategory
                }
                preview.simdPosition = midpoint
                preview.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: SIMD3<Float>(trajectory.direction))
                segment(trajectory.entry.position, trajectory.tip.position, value: trajectory.length, ink: ink)
                centerMarker(midpoint, item: item, ink: ink)
                dot(a, ink, radius: 0.008, in: root)
            case .pointToPlane(let point, let id):
                if let offset = model.perpendicular(from: point.position, to: id) {
                    segment(point.position, offset.foot, value: offset.signedMM, ink: ink, signed: true)
                }
            case .circle(let circle):
                let c = scene(circle.center)
                let scaleRadius = Float(circle.radius * scale)
                let tangent = SIMD3<Float>(circle.tangent)
                ring(c, radius: scaleRadius, u: tangent,
                     v: simd_cross(SIMD3<Float>(circle.normal), tangent), ink: ink)
                centerMarker(c, item: item, ink: ink)
                label(circle.radius, prefix: "R ", at: c + tangent * scaleRadius, ink: ink)
            case .sphere(let sphere):
                let c = scene(sphere.center)
                let radius = Float(sphere.radius * scale)
                guard radius.isFinite, radius > 0 else { continue }
                let x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)
                ring(c, radius: radius, u: x, v: y, ink: ink)
                ring(c, radius: radius, u: x, v: z, ink: ink)
                ring(c, radius: radius, u: y, v: z, ink: ink)
                centerMarker(c, item: item, ink: ink)
                label(sphere.radius, prefix: "R ", at: c + z * radius, ink: ink)
            case .sphereCenters(let first, let second):
                if let a = model.center(of: first), let b = model.center(of: second) {
                    segment(a, b, value: simd_distance(a, b), ink: ink)
                }
            case .profile(let profile):
                let a = scene(profile.top), b = scene(profile.bottom)
                stroke([a, b], DraftingPaper.ink, in: root)
                dot(a, DraftingPaper.ink, radius: 0.004, in: root)
                dot(b, DraftingPaper.ink, radius: 0.004, in: root)
                for offset in profile.offsets {
                    segment(offset.foot, offset.point, value: offset.signedMM,
                            ink: paperInk(offset.signedMM < 0 ? .systemCyan : .systemOrange), signed: true)
                }
            }
        }
    }

    private static func paperInk(_ color: NSColor) -> NSColor {
        color.blended(withFraction: 0.10, of: DraftingPaper.ink) ?? color
    }

    private static let labels = NSCache<NSString, SCNText>()

    private static func arc(_ shape: AngleGeometry, center: SIMD3<Float>, radius: Float, section: SIMD3<Double>?,
                            value: String, color: NSColor, in parent: SCNNode) {
        let first = SIMD3<Float>(shape.first), second = SIMD3<Float>(shape.second)
        var tangent = second - first * simd_dot(first, second)
        if simd_length(tangent) < 1e-5 {
            let axis = section.map { SIMD3<Float>($0) } ?? (abs(first.z) < 0.8 ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0))
            tangent = simd_cross(axis, first)
        }
        tangent = simd_normalize(tangent)
        func at(_ radians: Float, _ distance: Float) -> SIMD3<Float> {
            center + (first * cos(radians) + tangent * sin(radians)) * distance
        }
        let span = Float(abs(shape.radians))
        if span > 1e-6 { stroke((0...24).map { at(span * Float($0) / 24, radius) }, color, in: parent) }
        drawLabel(value, at: at(span / 2, radius * 1.4), size: min(max(radius * 0.25, 0.012), 0.044),
                  color: color, in: parent)
    }

    private static func drawLabel(_ value: String, at position: SIMD3<Float>, size: Float,
                                  color: NSColor, in parent: SCNNode, occluded: Bool = false) {
        let key = value as NSString
        let text: SCNText
        if let cached = labels.object(forKey: key), let copy = cached.copy() as? SCNText {
            text = copy
        } else {
            text = SCNText(string: value, extrusionDepth: 0)
            text.font = .monospacedDigitSystemFont(ofSize: 1, weight: .semibold)
            text.flatness = 0.08
            labels.countLimit = 128
            labels.setObject(text, forKey: key)
        }
        let label = node(text, color: color, in: parent, occluded: occluded)
        label.simdPosition = position
        label.simdScale = SIMD3(repeating: size)
        label.constraints = [SCNBillboardConstraint()]
        label.renderingOrder = 24
    }

    private static func handles(at center: SIMD3<Float>, normal: SIMD3<Float>, tangent: SIMD3<Float>,
                                bitangent: SIMD3<Float>, in parent: SCNNode) {
        let gizmo = SCNNode()
        gizmo.name = gizmoName
        gizmo.simdPosition = center
        gizmo.simdScale = SIMD3(repeating: 0.12)
        parent.addChildNode(gizmo)

        func targets(_ geometry: () -> SCNGeometry, hit: () -> SCNGeometry, handle: MeasureHandle, ink: NSColor,
                     in root: SCNNode, orientation: simd_quatf, position: SIMD3<Float> = .zero) {
            let visual = node(geometry(), color: ink, in: root, occluded: true)
            visual.renderingOrder = 26
            let pick = node(hit(), color: .white, in: root)
            pick.geometry?.firstMaterial?.colorBufferWriteMask = []
            pick.name = handle.rawValue
            pick.categoryBitMask = MeasureHandle.category
            for piece in [visual, pick] {
                piece.simdPosition = position
                piece.simdOrientation = orientation
            }
        }

        func ring(_ handle: MeasureHandle, axis: SIMD3<Float>, radius: CGFloat, color: NSColor, in root: SCNNode) {
            func torus(pipe: CGFloat) -> SCNTorus {
                let geometry = SCNTorus(ringRadius: radius, pipeRadius: pipe)
                geometry.ringSegmentCount = 64
                geometry.pipeSegmentCount = 6
                return geometry
            }
            targets({ torus(pipe: 0.014) }, hit: { torus(pipe: 0.055) }, handle: handle, ink: color, in: root,
                    orientation: simd_quatf(from: SIMD3(0, 1, 0), to: axis))
        }
        ring(.tiltU, axis: tangent, radius: 0.91, color: .systemRed, in: gizmo)
        ring(.tiltV, axis: bitangent, radius: 0.91, color: .systemGreen, in: gizmo)
        ring(.spin, axis: normal, radius: 0.91, color: .systemBlue, in: gizmo)
        let outerRing = SCNNode()
        outerRing.name = viewRingName
        gizmo.addChildNode(outerRing)
        ring(.view, axis: SIMD3(0, 0, 1), radius: 1.08, color: DraftingPaper.ink.withAlphaComponent(0.88), in: outerRing)

        let rotation = simd_quatf(from: SIMD3(0, 1, 0), to: normal)
        let ink = DraftingPaper.ink.withAlphaComponent(0.92)
        targets({ SCNSphere(radius: 0.047) }, hit: { SCNSphere(radius: 0.10) }, handle: .move,
                ink: .systemMint, in: gizmo, orientation: rotation)
        targets({ SCNCylinder(radius: 0.015, height: 0.46) }, hit: { SCNCylinder(radius: 0.052, height: 0.46) },
                handle: .slide, ink: ink, in: gizmo, orientation: rotation, position: normal * 0.35)
        targets({ SCNCone(topRadius: 0, bottomRadius: 0.052, height: 0.15) },
                hit: { SCNSphere(radius: 0.07) },
                handle: .slide, ink: ink, in: gizmo, orientation: rotation, position: normal * 0.64)
    }

    @discardableResult
    private static func node(_ geometry: SCNGeometry, color: NSColor, in parent: SCNNode,
                             occluded: Bool = false) -> SCNNode {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = occluded
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.categoryBitMask = 1 << 6
        node.renderingOrder = 20
        parent.addChildNode(node)
        return node
    }

    private static func dot(_ point: SIMD3<Float>, _ color: NSColor, radius: CGFloat = 0.006, in parent: SCNNode) {
        node(SCNSphere(radius: radius), color: color, in: parent).simdPosition = point
    }

    private static func stroke(_ points: [SIMD3<Float>], _ color: NSColor, in parent: SCNNode,
                               occluded: Bool = false) {
        guard points.count >= 2 else { return }
        let indices = (1..<points.count).flatMap { [UInt32($0 - 1), UInt32($0)] }
        lines(points, indices: indices, color, in: parent, occluded: occluded)
    }

    private static func lines(_ points: [SIMD3<Float>], indices: [UInt32], _ color: NSColor, in parent: SCNNode,
                              occluded: Bool = false) {
        let vertices = points.map { SCNVector3($0.x, $0.y, $0.z) }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
        node(geometry, color: color, in: parent, occluded: occluded)
    }

    private static func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ color: NSColor,
                             radius: CGFloat = 0.002, in parent: SCNNode) {
        let delta = b - a, length = simd_length(delta)
        guard length > 1e-6 else { return }
        let geometry = SCNCylinder(radius: radius, height: CGFloat(length))
        geometry.radialSegmentCount = 8
        let segment = node(geometry, color: color, in: parent)
        segment.simdPosition = (a + b) / 2
        segment.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: delta / length)
    }
}
