import AppKit
import SwiftUI
import SceneKit
import simd

private typealias DraftState<Value> = SwiftUI.State<Value>

@MainActor
struct DraftingView: View {
    @ObservedObject var job: Conversion
    @AppStorage("drawingInspectorVisible") private var showInspector = true
    @AppStorage("draftingPencilWidth") private var pencilWidth = 1.6
    @AppStorage("draftingPencilColor") private var pencilColorData = Data()
    @DraftState private var side: DraftingSide
    @DraftState private var navigation: [DraftingSide: DraftingFraming]
    @DraftState private var tool: DraftingTool?
    @DraftState private var anchor = DraftingAnchor.model
    @DraftState private var points: [SIMD2<Double>] = []
    @DraftState private var selection: UUID?
    @DraftState private var moving: UUID?
    @DraftState private var pendingNote: DraftingAnnotation?
    @DraftState private var note = ""
    @DraftState private var issue: String?
    @DraftState private var history: [Change] = []
    @DraftState private var showBodyColors = false

    private struct Change {
        let side: DraftingSide
        let old: [DraftingAnnotation]
    }

    private struct VisibleFrame: Equatable {
        let side: DraftingSide
        let framing: DraftingFraming
        let ready: Bool
    }

    init(job: Conversion) {
        self.job = job
        _side = DraftState(initialValue: job.draftingSide ?? job.drafting.side)
        _navigation = DraftState(initialValue: job.draftingNavigation)
    }

    private var annotations: [DraftingAnnotation] { job.drafting.sheets[side] ?? [] }
    private var model: SCNNode? { job.measurePreview?.node }
    private var pencilColor: BodyColor? { try? JSONDecoder().decode(BodyColor.self, from: pencilColorData) }
    private var selectingSurface: Bool { anchor == .model && (tool.map { $0 != .pencil && points.count < $0.pointCount } ?? false) }

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { area in drawingViewport(area.size) }
            if showInspector {
                WorkspaceInspectorCard { inspector }
                    .padding(8)
                    .frame(width: 212)
                    .background(Color(nsColor: DraftingPaper.background))
            }
        }
        .background(Palette.chrome)
        .background(BodyShortcuts(delete: deleteSelection, undo: undo, isolate: job.toggleIsolation,
                                  randomizeColor: job.randomizeBodyColors, keyDown: handleKey))
        .alert(ui(pendingNote?.tool == .note ? "Free Note" : "Leader Note"), isPresented: Binding(
            get: { pendingNote != nil },
            set: { if !$0 { pendingNote = nil } }
        ), presenting: pendingNote) { draft in
            TextField(ui("Note"), text: $note)
            Button(ui(annotations.contains { $0.id == draft.id } ? "Save" : "Add")) {
                var annotation = draft
                annotation.note = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
                guard !annotation.note.isEmpty else { return }
                if let index = annotations.firstIndex(where: { $0.id == annotation.id }) {
                    var updated = annotations
                    updated[index] = annotation
                    replace(updated)
                    cancelDraft()
                    selection = annotation.id
                } else { add(annotation) }
            }
            .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(ui("Cancel"), role: .cancel) { cancelDraft() }
        } message: { _ in Text(ui("Enter the text to put on the drawing.")) }
    }

    private var bodyPicker: ((Int?, Bool) -> Void)? {
        guard moving == nil else { return nil }
        return selectBody
    }

    private func drawingViewport(_ size: CGSize) -> some View {
        let defaultFrame = fit(aspect: size.width / max(size.height, 1))
        let base = job.drafting.framings[side].flatMap { $0.isValid ? $0 : nil }
            ?? job.initialDraftingFramings[side] ?? defaultFrame
        let framing = navigation[side] ?? base
        let visible = VisibleFrame(side: side, framing: framing, ready: model != nil)
        return DraftingPreview(model: model, frame: job.measurementFrame, side: side,
                        framing: framing, baseline: base.height,
                        annotations: annotations, selected: selection, points: points,
                        activeTool: tool, pickingSurface: selectingSurface,
                        navigate: { setFraming($0, baseline: base) }, click: canvasClick,
                        bodyColors: job.bodyColors, anchor: anchor,
                        brush: addStroke, selectBody: bodyPicker, editNote: editNote,
                        pencilColor: pencilColor, pencilWidth: pencilWidth)
            .overlay(alignment: .topLeading) { sheetBadge }
            .overlay(alignment: .bottom) { navigationBar(framing: framing, baseline: base) }
            .overlay {
                if model == nil && tool == nil && annotations.isEmpty {
                    if job.isIsolated || !job.measureHiddenBodies.isEmpty {
                        Text(ui("Press / to show all bodies")).foregroundStyle(.secondary)
                    } else if job.preparingMeasurePreview {
                        Text(ui("Preparing drawing preview…"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
            }
            .onChange(of: visible, initial: true) { _, value in
                if value.ready { job.rememberDrafting(value.framing, on: value.side) }
            }
    }

    private var sheetBadge: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(side.title).font(.callout.weight(.semibold))
            Text(ui("Orthographic · mm")).font(.caption)
        }
        .foregroundStyle(Color(nsColor: DraftingPaper.ink))
        .padding(11)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
        .padding(12)
        .allowsHitTesting(false)
    }

    private func navigationBar(framing: DraftingFraming, baseline: DraftingFraming) -> some View {
        VStack(spacing: 7) {
            Text(prompt).font(.callout).multilineTextAlignment(.center)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 6))
                .allowsHitTesting(false)
            WorkspaceDock {
                Picker(ui("View"), selection: Binding(get: { side }, set: { selectSide($0) })) {
                    ForEach(DraftingSide.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .help(ui("Choose a fixed view (1–6)"))

                Menu {
                    ForEach(DraftingTool.allCases.filter { !$0.isSketch }) { kind in
                        Button(kind.title, systemImage: kind.icon) { start(kind) }
                    }
                    Divider()
                    ForEach(DraftingTool.allCases.filter { $0.isSketch }) { kind in
                        Button(kind.title, systemImage: kind.icon) { start(kind) }
                    }
                } label: {
                    Label(tool?.title ?? ui("Mark Up"), systemImage: tool?.icon ?? "ruler")
                }

                if tool != .pencil && tool != .note {
                    Picker(ui("Anchor"), selection: $anchor) {
                        ForEach(DraftingAnchor.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .help(ui("Choose where drawing points snap"))
                }
                if tool == .pencil {
                    ColorPicker(ui("Pencil Color"), selection: Binding(
                        get: { Color(nsColor: pencilColor?.nsColor ?? DraftingPaper.ink) },
                        set: { color in
                            if let value = BodyColor(selection: color),
                               let data = try? JSONEncoder().encode(value) { pencilColorData = data }
                        }), supportsOpacity: false)
                        .labelsHidden()
                        .help(ui("Pencil Color"))
                    Menu {
                        Button("1 pt") { pencilWidth = 1 }
                        Button("1.6 pt") { pencilWidth = 1.6 }
                        Button("2.5 pt") { pencilWidth = 2.5 }
                        Button("4 pt") { pencilWidth = 4 }
                        Button("6 pt") { pencilWidth = 6 }
                    } label: {
                        Text(pencilWidth.formatted(.number.precision(.fractionLength(0...1))) + " pt")
                    }
                    .fixedSize()
                    .help(ui("Pencil Width"))
                }
                Divider().frame(height: 17)
                Text((baseline.height / framing.height).formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(ui("Sheet Zoom"))
                Button(ui("Reset Zoom"), systemImage: "arrow.counterclockwise") {
                    var restored = framing
                    restored.height = baseline.height
                    setFraming(restored, baseline: baseline)
                }
                .labelStyle(.iconOnly)
                .help(ui("Restore the original zoom and keep the current position on the sheet"))
                .disabled(abs(framing.height - baseline.height) <= baseline.height * 1e-7)
                Button(ui("Save Project"), systemImage: "square.and.arrow.down") { job.saveProject() }
                    .labelStyle(.iconOnly).help(ui("Save Project"))
                    .disabled(!job.canSaveProject)
                ViewportInspectorToggle(isVisible: $showInspector)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 14)
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 9) {
            DisclosureGroup(ui("Bodies"), isExpanded: $showBodyColors) {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(job.measureRows) { row in
                            HStack {
                                Button {
                                    selectBody(row.id, NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
                                } label: {
                                    Text(InterfaceLanguage.current.generatedName(row.name))
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(job.visibleSelection.contains(row.id) ? Color.accentColor : .primary)
                                Spacer(minLength: 3)
                                BodyColorControl(name: row.name, color: row.color) { job.setBodyColor($0, for: row.id) }
                                    .disabled(!job.canEditBodies)
                            }
                        }
                    }
                }
                .frame(maxHeight: 168)
            }
            Divider()
            HStack {
                Text(ui("Dimensions")).font(.headline)
                Spacer()
                Button(ui("Undo"), systemImage: "arrow.uturn.backward") { _ = undo() }
                    .labelStyle(.iconOnly)
                    .disabled(history.isEmpty && tool == nil && moving == nil)
            }
            if annotations.isEmpty {
                Text(ui("Choose a tool to mark up this view."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(annotations) { annotation in
                        HStack(spacing: 6) {
                            Button {
                                cancelDraft()
                                selection = annotation.id
                            } label: {
                                HStack {
                                    Image(systemName: annotation.tool.icon).frame(width: 16)
                                    Text(annotation.displayedValue).monospacedDigit().lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(selection == annotation.id ? Color.accentColor : .primary)
                            .accessibilityAddTraits(selection == annotation.id ? .isSelected : [])
                            .help(annotation.tool.title)
                            Menu {
                                if annotation.tool.isText {
                                    Button(ui("Edit Note")) { editNote(annotation.id) }
                                }
                                if annotation.tool.hasPlacement {
                                    Button(ui("Move Annotation")) {
                                        cancelDraft()
                                        selection = annotation.id
                                        moving = annotation.id
                                    }
                                }
                                Button(ui("Delete"), role: .destructive) { remove(annotation.id) }
                            } label: {
                                Image(systemName: "ellipsis").accessibilityLabel(ui("Annotation Actions"))
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                    }
                }
            }
            if let status = job.status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var prompt: String {
        if let issue { return issue }
        if moving != nil { return ui("Click to move the annotation · Esc to cancel") }
        guard let tool else { return ui("Scroll to zoom · Drag to pan · 1–6 to switch views") }
        if tool == .pencil { return ui("Drag to draw · Esc to finish") }
        if tool == .note { return ui("Click anywhere on the sheet to place a note.") }
        if points.count == tool.pointCount { return ui("Click to place the annotation · Esc to cancel") }
        if tool == .angle, points.count == 1 { return ui("Pick the vertex of the angle") }
        if anchor == .model {
            return ui("Pick point %ld of %ld on the model · Shift to snap", points.count + 1, tool.pointCount)
        }
        return ui("Pick point %ld of %ld on the sheet · Esc to cancel", points.count + 1, tool.pointCount)
    }

    private func fit(aspect: Double) -> DraftingFraming {
        guard let frame = job.measurementFrame else { return DraftingFraming(center: .zero, height: 1) }
        let center = side.project(SIMD3<Double>(frame.center))
        guard let model else { return DraftingFraming(center: center, height: Double(frame.diameter) * 1.5) }
        let (lower, upper) = model.boundingBox
        let lo = SIMD3<Double>(Double(lower.x), Double(lower.y), Double(lower.z))
        let hi = SIMD3<Double>(Double(upper.x), Double(upper.y), Double(upper.z))
        let scale = Double(frame.diameter) / 2
        let span = hi - lo
        let width = abs(simd_dot(span, side.right)) * scale
        let height = abs(simd_dot(span, side.up)) * scale
        return DraftingFraming(center: center + side.project((lo + hi) / 2) * scale,
            height: max(Double(frame.diameter) * 0.01, max(height, width / max(aspect, 0.2)) * 1.36))
    }

    private func selectSide(_ chosen: DraftingSide) {
        guard side != chosen else { return }
        cancelDraft()
        selection = nil
        side = chosen
    }

    private func setFraming(_ framing: DraftingFraming, baseline: DraftingFraming) {
        guard framing.isValid else { return }
        navigation[side] = framing
        job.rememberDrafting(framing, on: side, baseline: baseline)
    }

    private func start(_ kind: DraftingTool) {
        cancelDraft()
        selection = nil
        if kind.isSketch && kind != .pencil && anchor == .model { anchor = .grid }
        tool = kind
    }

    private func selectBody(_ id: Int?, _ extending: Bool) {
        if id != nil {
            selection = nil
            cancelDraft()
        }
        job.selectMeasure(id.map { [$0] } ?? [], extending: extending, toggling: extending)
    }

    private func addStroke(_ stroke: [SIMD2<Double>]) {
        guard tool == .pencil, let first = stroke.first else { return }
        add(DraftingAnnotation(tool: .pencil, points: stroke, placement: first,
                               pencilColor: pencilColor, pencilWidth: pencilWidth))
    }

    private func editNote(_ id: UUID) {
        guard let text = annotations.first(where: { $0.id == id && $0.tool.isText }) else { return }
        cancelDraft()
        selection = id
        note = text.note
        pendingNote = text
    }

    @discardableResult
    private func cancelDraft() -> Bool {
        let active = tool != nil || moving != nil || pendingNote != nil
        tool = nil
        points = []
        moving = nil
        pendingNote = nil
        issue = nil
        return active
    }

    private func canvasClick(_ rawPoint: SIMD2<Double>) {
        let point = tool == .note ? rawPoint : anchor.snap(rawPoint)
        if let moving, let index = annotations.firstIndex(where: { $0.id == moving }) {
            var edited = annotations
            edited[index].placement = point
            replace(edited)
            cancelDraft()
            return
        }
        guard let tool else { return }
        issue = nil
        if points.count < tool.pointCount {
            var next = points + [point]
            if next.count == tool.pointCount {
                let annotation = DraftingAnnotation(tool: tool, points: next, placement: point)
                guard annotation.canPlace else {
                    issue = ui("These points do not define a dimension. Choose another point.")
                    next.removeLast()
                    points = next
                    return
                }
                if !tool.hasPlacement { add(annotation); return }
            }
            points = next
            return
        }
        let annotation = DraftingAnnotation(tool: tool, points: points, placement: point)
        if tool.isText {
            cancelDraft()
            note = ""
            pendingNote = annotation
        } else {
            add(annotation)
        }
    }

    private func add(_ annotation: DraftingAnnotation) {
        guard annotation.canPlace else { return }
        replace(annotations + [annotation])
        selection = annotation.id
        cancelDraft()
        if annotation.tool == .pencil { tool = .pencil }
    }

    private func replace(_ updated: [DraftingAnnotation]) {
        guard annotations != updated else { return }
        history.append(Change(side: side, old: annotations))
        if history.count > 50 { history.removeFirst() }
        setAnnotations(updated, on: side)
    }

    private func setAnnotations(_ annotations: [DraftingAnnotation], on side: DraftingSide) {
        job.drafting.sheets[side] = annotations.isEmpty ? nil : annotations
    }

    private func remove(_ id: UUID) {
        replace(annotations.filter { $0.id != id })
        if selection == id { selection = nil }
        if moving == id { cancelDraft() }
    }

    private func deleteSelection() -> Bool {
        guard let selection else { return false }
        remove(selection)
        return true
    }

    private func undo() -> Bool {
        if tool != .pencil, cancelDraft() { return true }
        guard let previous = history.popLast() else { return false }
        selectSide(previous.side)
        setAnnotations(previous.old, on: previous.side)
        selection = nil
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        if event.keyCode == 53 {
            if !cancelDraft() { selection = nil }
            return true
        }
        if AppShortcut.pencil.matches(event) {
            if !event.isARepeat {
                if tool == .pencil { cancelDraft() }
                else { start(.pencil) }
            }
            return true
        }
        if let number = event.charactersIgnoringModifiers.flatMap(Int.init), (1...6).contains(number) {
            selectSide(DraftingSide.allCases[number - 1])
            return true
        }
        return false
    }
}
