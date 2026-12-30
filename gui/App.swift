import AppKit
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

private let stlType = UTType(filenameExtension: "stl") ?? .data
private let stepType = UTType(filenameExtension: "step") ?? .data
private let modelExtensions: Set<String> = ["stl", "step", "stp"]

// STEP has multiple, sometimes conflicting, type registrations on macOS.
// Let the open panel navigate directories and match model files by extension.
@MainActor
final class ModelFileFilter: NSObject, NSOpenSavePanelDelegate {
    private let extensions: Set<String>
    init(_ extensions: Set<String>) { self.extensions = extensions }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        if url.hasDirectoryPath || extensions.contains(url.pathExtension.lowercased()) { return true }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    func choose(in panel: NSOpenPanel) -> [URL] {
        panel.delegate = self
        defer { panel.delegate = nil }
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.filter { extensions.contains($0.pathExtension.lowercased()) }
    }
}

private let objType = UTType(filenameExtension: "obj") ?? .data

@main
struct RulerApp: App {
    init() {
        UserDefaults.standard.register(defaults: [InterfaceLanguage.preference: "ru"])
    }

    @AppStorage(InterfaceLanguage.preference) private var language = InterfaceLanguage.english

    @AppStorage("darkTheme") private var darkTheme = true

    var body: some Scene {
        WindowGroup(Brand.name) {
            ModelWorkspace()
                .frame(minWidth: 760, minHeight: 540)
                .preferredColorScheme(darkTheme ? .dark : .light)
                .tint(Palette.accent)
                .environment(\.locale, language.locale)
                .background(BrandWindowTitle())
        }
        .defaultSize(width: 950, height: 680)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(language.text("About BRSH Ruler"), action: Brand.showAbout)
            }
            CommandGroup(after: .appInfo) {
                Toggle(language.text("Dark Theme"), isOn: $darkTheme)
                Menu(language.text("Language")) {
                    ForEach(InterfaceLanguage.allCases, id: \.rawValue) { choice in
                        Button {
                            language = choice
                        } label: {
                            Label(choice.label, systemImage: language == choice ? "checkmark" : "globe")
                        }
                    }
                }
            }
            WorkspaceFileCommands()
        }
        Settings { RulerSettings() }
    }
}

enum Palette {
    private static func adaptive(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
    static let canvas = adaptive(0xf5f1ea, 0x191c21)
    static let window = adaptive(0xf9f7f2, 0x202328)
    static let chrome = Color(nsColor: window)
    static let panel = Color(nsColor: adaptive(0xfffdf9, 0x292d33))
    static let button = Color(nsColor: adaptive(0xefe9e0, 0x383e46))
    static let border = Color(nsColor: adaptive(0x4a3624, 0xffffff)).opacity(0.16)
    static let textColor = adaptive(0x2e251d, 0xf3f4f6)
    static let ink = Color(nsColor: textColor)
    static let accent = Color(nsColor: adaptive(0xba450e, 0xe36c30))
}

struct WorkspaceDock<Content: View>: View {
    @ViewBuilder let content: () -> Content

    private var row: some View {
        HStack(spacing: 6, content: content)
            .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal) { row }.scrollIndicators(.hidden)
        }
        .padding(6)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.border).allowsHitTesting(false))
    }
}

struct WorkspaceInspectorRail<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 8, content: content)
                .padding(8)
        }
        .background(Color(nsColor: DraftingPaper.background))
    }
}

struct WorkspaceInspectorCard<Content: View>: View {
    var initialHeight: CGFloat? = nil
    var resizable = false
    @ViewBuilder let content: () -> Content
    @WorkspaceState private var height: CGFloat?
    @WorkspaceState private var naturalHeight: CGFloat = 80
    @GestureState private var drag: CGFloat = 0

    private var contentArea: some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
    }

    private var contentHeight: CGFloat { height ?? initialHeight ?? naturalHeight }

    var body: some View {
        VStack(spacing: 0) {
            if let target = height ?? initialHeight {
                ScrollView { contentArea }
                    .frame(height: limited(target + drag))
            } else {
                contentArea
                    .background {
                        GeometryReader { geometry in
                            Color.clear.onChange(of: geometry.size.height, initial: true) { _, size in
                                if drag == 0 { naturalHeight = size }
                            }
                        }
                    }
                    .frame(height: drag == 0 ? nil : limited(naturalHeight + drag), alignment: .top)
                    .clipped()
            }
            if resizable {
                Capsule()
                    .fill(.secondary.opacity(0.5))
                    .frame(width: 24, height: 2)
                    .frame(maxWidth: .infinity, minHeight: 12)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .updating($drag) { value, state, _ in state = value.translation.height }
                        .onEnded { height = limited(contentHeight + $0.translation.height) })
                    .help(ui("Resize Panel"))
                    .accessibilityLabel(ui("Resize Panel"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: height = limited(contentHeight + 24)
                        case .decrement: height = limited(contentHeight - 24)
                        @unknown default: break
                        }
                    }
            }
        }
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.border).allowsHitTesting(false))
    }

    private func limited(_ value: CGFloat) -> CGFloat { min(620, max(46, value)) }
}

private enum WorkspaceMode: String, CaseIterable, Identifiable {
    case convert, measure, drawing, cad, dicom
    static let workspaces: [Self] = [.measure, .drawing, .dicom]
    var isModelingWorkspace: Bool { self == .measure || self == .cad || self == .convert }
    var workspaceTitle: String { isModelingWorkspace ? ui("Modeling") : title }
    var workspaceIcon: String { isModelingWorkspace ? "cube" : icon }
    var id: Self { self }
    var shortcut: String {
        switch self {
        case .convert: "7"
        case .measure: "8"
        case .drawing: "9"
        case .cad: "0"
        case .dicom: "6"
        }
    }
    var summary: String {
        switch self {
        case .convert: ui("Convert mesh geometry to STEP with mtbo.")
        case .measure: ui("Measure distances, angles, and sections.")
        case .drawing: ui("Create views, dimensions, and annotations.")
        case .cad: ui("Build and edit solid geometry.")
        case .dicom: ui("Browse DICOM series in three linked views.")
        }
    }
    var title: String {
        switch self {
        case .convert: ui("Converter")
        case .measure: ui("Measure")
        case .drawing: ui("Drawing")
        case .cad: "CAD"
        case .dicom: ui("DICOM Viewer")
        }
    }
    var icon: String {
        switch self {
        case .convert: "arrow.left.arrow.right"
        case .measure: "angle"
        case .drawing: "square.grid.3x3"
        case .cad: "cube"
        case .dicom: "square.stack.3d.up"
        }
    }
}

private struct WorkspaceKeyAction: EnvironmentKey {
    static let defaultValue: (NSEvent) -> Bool = { _ in false }
}

private extension EnvironmentValues {
    var workspaceKeyAction: (NSEvent) -> Bool {
        get { self[WorkspaceKeyAction.self] }
        set { self[WorkspaceKeyAction.self] = newValue }
    }
}

private struct WorkspaceLesson: View {
    let module: WorkspaceMode
    @Environment(\.dismiss) private var dismiss
    @WorkspaceState private var step = 0

    private var steps: [String] {
        switch module {
        case .convert:
            ["Import an STL and select the body you want to convert.",
             "Choose mtbo for a smooth STEP. Install Blender in Applications before running it.",
             "Compare the STL and STEP previews, then choose File → Export STEP."]
        case .measure:
            ["Import an STL or STEP. Select a body or an existing measurement plane.",
             "Press F and choose Section Through Body or Section Through Plane. Adjust the depth until the contour is visible.",
             "Choose Section Polyline. Click points on one contour and press Return. L is the sum of segments, C is the chord, and h is the signed sagitta.",
             "Save the project to keep the points and plane. In Lengths, choose Show Saved Section to reopen that view."]
        case .drawing:
            ["Open a model in Drawing and choose the view of the part.",
             "Choose a dimension or note tool and click its reference points.",
             "Save the project to keep the drawing and its annotations."]
        case .cad:
            ["Open a STEP model. For an STL, create a STEP in Converter first.",
             "Select the body and choose the CAD operation you want to perform.",
             "Inspect the result, then use File → Export STEP or save the project to continue editing later."]
        case .dicom:
            ["Choose Open DICOM and select a series or its folder.",
             "Scroll through a slice view. Press Q and click to place the linked cursor.",
             "Press L and mark two points in the same view to measure a length."]
        }
    }

    var body: some View {
        let pages = steps
        VStack(alignment: .leading, spacing: 14) {
            Label(module.title, systemImage: module.icon).font(.title2.bold())
            Text(ui(pages[step]))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 55, alignment: .topLeading)
            HStack {
                Button(ui("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Text("\(step + 1) / \(pages.count)").monospacedDigit().foregroundStyle(.secondary)
                Button(ui("Back")) { step -= 1 }.disabled(step == 0)
                Button(ui(step == pages.count - 1 ? "Done" : "Next")) {
                    if step == pages.count - 1 { dismiss() }
                    else { step += 1 }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}

struct MatteButtonStyle: ButtonStyle {
    let highlighted: Bool
    let compact: Bool
    @Environment(\.isEnabled) private var enabled

    init(highlighted: Bool = false, compact: Bool = false) {
        self.highlighted = highlighted
        self.compact = compact
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, compact ? 0 : 11)
            .frame(minWidth: compact ? 34 : 0)
            .frame(height: 32)
            .foregroundStyle((highlighted && enabled ? Color.white : Palette.ink).opacity(enabled ? 1 : 0.42))
            .background((highlighted && enabled ? Palette.accent : Palette.button)
                .opacity(configuration.isPressed ? 0.66 : 1),
                in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct ModelWorkspace: View {
    @StateObject private var tabs = OpenModels()
    @StateObject private var dicom = DICOMWorkspace()
    @AppStorage("rulerPrepareSTEP") private var prepareSTEP = true
    @WorkspaceState private var showTargets = false
    @WorkspaceState private var targets = Anatomy.spine
    @WorkspaceState private var showSurfaceReport = false
    @WorkspaceState private var mode: WorkspaceMode?
    @AppStorage("rulerHiddenModules") private var hiddenModules = ""
    @WorkspaceState private var showLearning = false
    @WorkspaceState private var lesson: WorkspaceMode?

    private var availableModules: [WorkspaceMode] {
        let hidden = Set(hiddenModules.split(separator: ",").map(String.init))
        let visible = WorkspaceMode.workspaces.filter { module in
            if module == .measure {
                return !["measure", "cad", "convert"].allSatisfy(hidden.contains)
            }
            return !hidden.contains(module.rawValue)
        }
        return visible.isEmpty ? [.measure] : visible
    }

    var body: some View {
        let job = tabs.documents.first { ObjectIdentifier($0) == tabs.selected } ?? tabs.empty
        WorkspaceDocument(job: job, cad: job.cad) { document in
            documentView(document)
                .background(Palette.chrome)
                .focusedSceneValue(\.quadloomFiles, fileActions(document))
        }
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "quadloom" {
                tabs.openProject(url)
                if mode == nil || mode == .dicom { mode = availableModules.first(where: { $0 != .dicom }) ?? .measure }
            } else if ["dcm", "dicom", "ima"].contains(url.pathExtension.lowercased()) {
                mode = .dicom
                dicom.open(url)
            } else if modelExtensions.contains(url.pathExtension.lowercased()) {
                tabs.open([url])
                if mode == nil { mode = availableModules.first(where: { $0 != .dicom }) ?? .measure }
            }
        }
    }

    private func fileActions(_ job: Conversion) -> WorkspaceFileActions {
        let inDICOM = mode == .dicom
        return WorkspaceFileActions(
            open: openProject, importModels: importModels, document: job,
            canSave: (!inDICOM || job.ctPlan != nil) && job.canSaveProject,
            canExportModel: !inDICOM && job.canExportModel,
            canExportSelected: !inDICOM && job.canExportSelectedModel,
            openDICOM: inDICOM ? { dicom.chooseSource() } : nil
        )
    }

    @ViewBuilder private func documentView(_ job: Conversion) -> some View {
        if let mode {
            VStack(spacing: 0) {
                toolbar(job: job, mode: mode)
                Divider()
                if mode == .measure || mode == .drawing, let status = job.displayStatus {
                    HStack(spacing: 8) {
                        if !job.canEditBodies { ProgressView().controlSize(.small) }
                        Text(status).lineLimit(1)
                        Spacer()
                        if job.canCancel {
                            Button(ui("Stop"), action: job.cancel)
                                .buttonStyle(.borderless)
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Palette.panel)
                    Divider()
                }
                SurfaceWindow(job: job, cad: job.cad, mode: mode, availableModules: availableModules.flatMap { $0 == .measure ? [.measure, .cad, .convert] : [$0] },
                              chooseMode: { self.mode = $0 }, importModels: importModels, openDemo: { tabs.open([$0]) }, dicom: dicom)
                    .id(ObjectIdentifier(job))
            }
        } else {
            launcher
        }
    }

    private var launcher: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 18) {
                    BrandMark(size: 66)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Brand.name).font(.system(size: 32, weight: .semibold))
                        Text(ui("Choose a workspace")).font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 252), spacing: 14)], spacing: 14) {
                    ForEach(availableModules) { module in
                        Button { mode = module } label: {
                            VStack(alignment: .leading, spacing: 12) {
                                Image(systemName: module.workspaceIcon)
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(Palette.accent)
                                    .frame(width: 38, height: 38)
                                    .background(Palette.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                                Text(module.workspaceTitle).font(.headline)
                                Text(module == .measure ? ui("Measure, plan trajectories and model STEP bodies.") : module.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
                            .padding(16)
                            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.border).allowsHitTesting(false))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                DisclosureGroup(isExpanded: $showLearning) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(WorkspaceMode.allCases) { module in
                            Button(module.title, systemImage: module.icon) { lesson = module }
                                .buttonStyle(.borderless)
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Label(ui("Learning"), systemImage: "graduationcap")
                        .font(.headline)
                }
                .padding(12)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.border).allowsHitTesting(false))

                HStack(spacing: 16) {
                    Button(ui("Open Project…"), systemImage: "folder", action: openProject)
                    Spacer()
                    Menu(ui("Manage Workspaces")) {
                        ForEach(WorkspaceMode.workspaces) { module in
                            let shown = availableModules.contains(module)
                            Toggle(module.workspaceTitle, isOn: Binding(get: { availableModules.contains(module) }, set: { enabled in
                                var hidden = Set(hiddenModules.split(separator: ",").map(String.init))
                                let keys = module == .measure ? ["measure", "cad", "convert"] : [module.rawValue]
                                if enabled { hidden.subtract(keys) }
                                else { hidden.formUnion(keys) }
                                hiddenModules = hidden.sorted().joined(separator: ",")
                            }))
                            .disabled(shown && availableModules.count == 1)
                        }
                    }
                    .fixedSize()
                }
            }
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: 650)
            .padding(.horizontal, 34)
            .padding(.vertical, 44)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: Palette.canvas))
        .sheet(item: $lesson) { WorkspaceLesson(module: $0) }
    }

    private func toolbar(job: Conversion, mode: WorkspaceMode) -> some View {
        HStack(spacing: 12) {
            Button(ui("Workspaces"), systemImage: "square.grid.2x2") {
                if job.isInCAD { job.endCAD() }
                if job.isPresenting { job.endPresentation() }
                self.mode = nil
            }
            .labelStyle(.iconOnly).help(ui("Workspaces"))
            .buttonStyle(MatteButtonStyle())
            .disabled(!job.canClose)
            Divider().frame(height: 20)
            if mode.isModelingWorkspace {
                Picker(ui("Modeling"), selection: Binding(get: { mode }, set: { self.mode = $0 })) {
                    Text(ui("Measurements") + " · STL").tag(WorkspaceMode.measure)
                    Text("CAD · STEP").tag(WorkspaceMode.cad)
                    if mode == .convert { Text("STL → STEP").tag(WorkspaceMode.convert) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(!job.canClose)
                if mode == .measure {
                    Menu {
                        Button(ui("Convert selected (%ld)", job.conversionIDs(selectedOnly: true).count)) {
                            job.sendToCAD(selectedOnly: true) { self.mode = .cad }
                        }.disabled(job.conversionIDs(selectedOnly: true).isEmpty)
                        Button(ui("Convert all (%ld)", job.conversionIDs(selectedOnly: false).count)) {
                            job.sendToCAD(selectedOnly: false) { self.mode = .cad }
                        }
                        Divider()
                        Button(ui("Conversion settings and comparison")) { self.mode = .convert }
                    } label: { Text("STL → STEP") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(!job.canClose || !job.hasOriginalSTL)
                    Button(ui("Ungroup"), systemImage: "square.on.square.dashed") {
                        if let id = job.visibleSelection.first { job.ungroup(id) }
                    }.labelStyle(.iconOnly).buttonStyle(MatteButtonStyle(compact: true))
                    .disabled(!job.canClose || job.visibleSelection.count != 1)
                    .help(ui("Separate disconnected STL shells"))
                }
            } else {
                Menu {
                    ForEach(availableModules) { module in
                        Button(module.workspaceTitle, systemImage: mode == module ? "checkmark" : module.workspaceIcon) { self.mode = module }
                    }
                } label: {
                    Label(mode.title, systemImage: mode.icon)
                }
                .menuStyle(.borderlessButton).fixedSize().disabled(!job.canClose)
            }

            if mode == .dicom {
                if !tabs.documents.isEmpty {
                    Menu {
                        ForEach(tabs.documents) { document in
                            Button(document.documentName, systemImage: document === job ? "checkmark" : "cube") {
                                tabs.selected = ObjectIdentifier(document)
                            }
                        }
                    } label: {
                        Text(job.documentName).lineLimit(1).truncationMode(.middle).frame(maxWidth: 150)
                    }
                    .menuStyle(.borderlessButton).disabled(!job.canClose)
                }
                if let title = dicom.selected?.title {
                    Text(title).lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let status = dicom.segmentationStatus {
                    ProgressView().controlSize(.small)
                    Text(status).lineLimit(1).foregroundStyle(.secondary)
                    Button(ui("Stop"), action: dicom.cancelSegmentation).buttonStyle(MatteButtonStyle())
                } else if job.loading && job.segmentationSeriesID != nil {
                    ProgressView().controlSize(.small)
                    Text(ui("Loading model…"))
                } else if dicom.volume != nil {
                    if job.segmentationSeriesID != nil, dicom.matchesSegmentationSeries(job), job.sourcePreview != nil {
                        if job.surfaceReports.isEmpty {
                            Text(ui("Segmentation · %ld models", job.sourceFiles.count)).font(.caption)
                        } else {
                            let warning = job.surfaceReports.values.contains { $0.clipped || $0.review == true }
                            Button(ui("Surface report"), systemImage: warning ? "exclamationmark.triangle" : "list.bullet") {
                                showSurfaceReport = true
                            }.popover(isPresented: $showSurfaceReport) {
                                SurfaceReportView(reports: job.surfaceReports)
                            }
                        }
                    }
                    Button(ui("Segmentation"), systemImage: "figure.stand") { showTargets = true }
                        .buttonStyle(MatteButtonStyle(highlighted: job.source == nil))
                        .disabled(!dicom.canSegment || !job.canClose)
                        .sheet(isPresented: $showTargets) {
                            SegmentationPicker(prepareSTEP: $prepareSTEP, selection: $targets) { labels in
                                dicom.segment(targets: labels, prepareSTEP: prepareSTEP) { output, series in
                                    self.mode = .dicom
                                    tabs.openSegmentation(output, series: series, plan: dicom.currentPlan)
                                }
                            }
                        }
                }
                Button(ui("Open DICOM…"), systemImage: "square.and.arrow.down", action: dicom.chooseSource)
                    .buttonStyle(MatteButtonStyle()).disabled(dicom.loading || job.cad.busy)
                if dicom.source != nil || dicom.loading {
                    Button(ui("Close DICOM Series"), systemImage: "xmark.circle", action: dicom.close)
                        .labelStyle(.iconOnly).buttonStyle(MatteButtonStyle(compact: true))
                        .help(ui("Close DICOM Series")).disabled(job.cad.busy)
                }
            } else {
                Menu {
                    Button(ui("New Scene"), systemImage: "plus.square") { tabs.selected = nil }
                        .disabled(!job.canClose || tabs.selected == nil)
                    Button(ui("Open Project…"), action: openProject)
                    if !tabs.documents.isEmpty { Divider() }
                    ForEach(tabs.documents) { document in
                        let chosen = tabs.selected == ObjectIdentifier(document)
                        Button(document.documentName, systemImage: chosen ? "checkmark" : "doc") {
                            tabs.selected = ObjectIdentifier(document)
                        }
                    }
                    if !tabs.documents.isEmpty {
                        Divider()
                        Button(ui("Close Current Document")) { tabs.close(job) }.disabled(!job.canClose)
                    }
                } label: {
                    Text(tabs.selected == nil ? ui("Documents") : job.documentName)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 160)
                }
                .menuStyle(.borderlessButton)
                Spacer(minLength: 4)
                if mode.isModelingWorkspace && tabs.selected != nil {
                    Button(ui("Clear Scene"), systemImage: "plus.square") { tabs.selected = nil }
                        .labelStyle(.iconOnly).buttonStyle(MatteButtonStyle(compact: true))
                        .help(ui("Clear Scene · keep the document open")).disabled(!job.canClose)
                }
                Button(ui("Import"), systemImage: "square.and.arrow.down", action: importModels)
                    .buttonStyle(MatteButtonStyle())
                Button(ui("Save Project"), systemImage: "tray.and.arrow.down") { job.saveProject() }
                    .labelStyle(.iconOnly).buttonStyle(MatteButtonStyle(compact: true)).disabled(!job.canSaveProject)
                    .help(ui("Save Project"))
                Menu {
                    Button(ui("Export STL…")) { job.exportSTL() }
                    Button(ui("Export STEP…")) { job.exportSTEP() }
                    if mode != .cad || job.cad.initialized {
                        Divider()
                        Button(ui("Export Selected STL…")) { job.exportSTL(selectedOnly: true) }.disabled(!job.canExportSelectedModel)
                        Button(ui("Export Selected STEP…")) { job.exportSTEP(selectedOnly: true) }.disabled(!job.canExportSelectedModel)
                    }
                } label: {
                    Label(ui("Export"), systemImage: "square.and.arrow.up")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(!job.canExportModel)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Palette.chrome)
    }

    private func importModels() {
        let panel = NSOpenPanel()
        panel.title = ui("Import STL or STEP")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let urls = ModelFileFilter(modelExtensions).choose(in: panel)
        guard !urls.isEmpty else { return }
        tabs.open(urls)
        if mode == nil { mode = availableModules.first(where: { $0 != .dicom }) ?? .measure }
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.title = ui("Open BRSH Ruler Project")
        panel.allowedContentTypes = [projectType]
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        tabs.openProject(url)
        if mode == nil || mode == .dicom { mode = availableModules.first(where: { $0 != .dicom }) ?? .measure }
    }
}

private struct WorkspaceDocument<Content: View>: View {
    @ObservedObject var job: Conversion
    @ObservedObject var cad: CADWorkspace
    @ViewBuilder let content: (Conversion) -> Content

    var body: some View { content(job) }
}

@MainActor
private final class OpenModels: ObservableObject {
    let empty = Conversion()
    @Published private(set) var documents: [Conversion] = []
    @Published var selected: ObjectIdentifier?

    func open(_ urls: [URL]) {
        if let selected, documents.contains(where: {
            ObjectIdentifier($0) == selected && $0.sourceFiles == urls && $0.hasReusableScene
        }) { return }
        let document = Conversion()
        document.openSource(urls)
        documents.append(document)
        selected = ObjectIdentifier(document)
    }

    func openSegmentation(_ output: DICOMSegmentation.Output, series: String, plan: CTPlan?) {
        let document = Conversion()
        document.ctPlan = plan
        document.surfaceReports = output.reports
        document.openSource(output.models, generatedDirectory: output.directory, segmentationSeries: series)
        documents.append(document)
        selected = ObjectIdentifier(document)
    }

    func close(_ document: Conversion) {
        guard document.canClose else { return }
        if document.projectDirty {
            let alert = NSAlert()
            alert.messageText = ui("Save Project “%@”?", document.documentName)
            alert.informativeText = ui("This tab has unsaved changes.")
            alert.addButton(withTitle: ui("Save"))
            alert.addButton(withTitle: ui("Cancel"))
            alert.addButton(withTitle: ui("Close Without Saving"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                document.saveProject { [weak self, weak document] in
                    if let document { self?.remove(document) }
                }
            case .alertThirdButtonReturn: remove(document)
            default: break
            }
            return
        }
        remove(document)
    }

    private func remove(_ document: Conversion) {
        let id = ObjectIdentifier(document)
        guard let index = documents.firstIndex(where: { $0 === document }) else { return }
        documents.remove(at: index)
        if selected == id {
            selected = documents.isEmpty ? nil : ObjectIdentifier(documents[min(index, documents.count - 1)])
        }
    }

    func openProject(_ url: URL) {
        let url = url.standardizedFileURL
        if let existing = documents.first(where: { $0.projectURL == url }) {
            selected = ObjectIdentifier(existing)
            return
        }
        let document = Conversion()
        document.openProject(url)
        documents.append(document)
        selected = ObjectIdentifier(document)
    }
}

private struct ModelTab: View {
    @ObservedObject var document: Conversion
    let selected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                Label(document.documentName, systemImage: document.sourceFiles.count > 1 ? "cube.transparent" : "cube")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 205)
                    .padding(.leading, 9)
                    .frame(height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 25, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ui("Close Tab"))
            .disabled(!document.canClose)
            .opacity(document.canClose ? 0.72 : 0.3)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Palette.ink.opacity(selected ? 1 : 0.7))
        .background(selected ? Palette.button : Palette.panel, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottom) {
            if selected {
                Capsule().fill(Palette.accent).frame(height: 2).padding(.horizontal, 6)
                    .allowsHitTesting(false)
            }
        }
        .help(document.source?.path ?? "")
    }
}

typealias WorkspaceState<Value> = SwiftUI.State<Value>

enum ModelViewportLayout: String, CaseIterable {
    case source, comparison, result

    var title: String {
        switch self {
        case .source: "STL"
        case .comparison: ui("Split")
        case .result: "STEP"
        }
    }

    var showsSource: Bool { self != .result }
    var showsResult: Bool { self != .source }

    func available(hasResult: Bool) -> Self { hasResult ? self : .source }

    func aspect(for size: CGSize) -> CGFloat {
        let width = self == .comparison ? size.width / 2 : size.width
        return max(width, 1) / max(size.height, 1)
    }
}

struct ViewportInspectorToggle: View {
    @Binding var isVisible: Bool

    var body: some View {
        let title = ui(isVisible ? "Hide Inspector" : "Show Inspector")
        Button(title, systemImage: "sidebar.right") { isVisible.toggle() }
            .labelStyle(.iconOnly)
            .buttonStyle(MatteButtonStyle(highlighted: isVisible, compact: true))
            .help(title)
    }
}

private struct SurfaceWindow: View {
    @ObservedObject var job: Conversion
    @ObservedObject var cad: CADWorkspace
    let mode: WorkspaceMode
    let availableModules: [WorkspaceMode]
    let chooseMode: (WorkspaceMode) -> Void
    let importModels: () -> Void
    let openDemo: (URL) -> Void
    @ObservedObject var dicom: DICOMWorkspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("modelViewportLayout") private var preferredLayout = ModelViewportLayout.comparison
    @WorkspaceState private var confirmsDeleteOthers = false
    @WorkspaceState private var modulesPinned = false
    private var camera: PreviewCamera { job.camera }

    var body: some View {
        Group {
            if mode == .dicom {
                DICOMView(workspace: dicom, job: job, cad: cad, importModels: importModels,
                          openCAD: { chooseMode(.cad) })
            } else if job.isInCAD && mode == .cad {
                CADView(job: job, cad: job.cad, dicom: dicom)
            } else if job.isDrafting && mode == .drawing {
                DraftingView(job: job)
            } else if job.isPresenting && mode == .measure {
                MeasureView(job: job, dicom: dicom)
            } else if mode == .convert && job.source != nil {
                workspace
            } else {
                ContentUnavailableView {
                    Label(mode.title, systemImage: mode.icon)
                } description: {
                    Text(job.sourcePreviewNote ?? ui("Import an STL or STEP file to get started."))
                } actions: {
                    if job.loading { ProgressView().controlSize(.small) }
                    else {
                        Button(ui("Import STL or STEP"), action: importModels).buttonStyle(.borderedProminent)
                        if mode.isModelingWorkspace, let url = Bundle.main.url(forResource: "Guide-demo", withExtension: "step") {
                            Button(ui("Try a guide with an inclined cylinder")) { openDemo(url) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: Palette.canvas))
                .background(BodyShortcuts(undo: { false }))
            }
        }
        .overlay(alignment: .top) {
            if modulesPinned {
                WorkspaceDock {
                    ForEach(availableModules) { module in
                        Button {
                            modulesPinned = false
                            chooseMode(module)
                        } label: {
                            Label(module.title, systemImage: module.icon)
                            Text(module.shortcut).monospacedDigit()
                        }
                        .buttonStyle(MatteButtonStyle(highlighted: mode == module))
                        .disabled(!job.canClose)
                    }
                }
                .padding(.top, 8)
            }
        }
        .environment(\.workspaceKeyAction, moduleKey)
        .onChange(of: job.loading, initial: true) { _, loading in
            guard !loading, mode.isModelingWorkspace else { return }
            if !job.hasOriginalSTL && job.hasResult { chooseMode(.cad) }
            else if mode == .cad && job.hasOriginalSTL && !job.hasResult && !cad.initialized { chooseMode(.measure) }
        }
        .onChange(of: mode, initial: true) { _, _ in applyMode() }
        .onChange(of: job.canEditBodies) { _, ready in if ready { applyMode() } }
    }

    private func applyMode() {
        guard job.canClose else { return }
        if job.isInCAD {
            if mode == .cad { return }
            job.endCAD()
        }
        if job.isPresenting {
            if (job.isDrafting && mode == .drawing) || (!job.isDrafting && mode == .measure) { return }
            job.endPresentation()
        }
        job.bodiesMenu = nil
        job.showLog = false
        switch mode {
        case .convert, .dicom: break
        case .measure: job.beginPresentation()
        case .drawing: job.beginDrafting()
        case .cad: job.beginCAD()
        }
    }

    private func moduleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        if event.keyCode == 48 {
            if !event.isARepeat { modulesPinned.toggle() }
            return true
        }
        guard modulesPinned else { return false }
        if event.keyCode == 53 {
            modulesPinned = false
            return true
        }
        let key = [22: "6", 26: "7", 28: "8", 25: "9", 29: "0"][Int(event.keyCode)]
            ?? event.charactersIgnoringModifiers
        guard job.canClose, let key,
              let module = availableModules.first(where: { $0.shortcut == key }) else { return false }
        if !event.isARepeat {
            modulesPinned = false
            chooseMode(module)
        }
        return true
    }

    private var workspace: some View {
        GeometryReader { geometry in workspace(size: geometry.size) }
    }

    private var currentLayout: ModelViewportLayout {
        if !job.hasOriginalSTL, job.resultPreview != nil { return .result }
        return preferredLayout.available(hasResult: job.resultPreview != nil)
    }

    private func workspace(size: CGSize) -> some View {
        let sidebarWidth: CGFloat = job.bodiesMenu != nil ? 272 : (job.showLog ? 288 : 0)
        let aspect = currentLayout.aspect(for: CGSize(width: max(1, size.width - sidebarWidth), height: size.height))
        return HStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                HStack(spacing: 0) {
                    if currentLayout.showsSource {
                        previewPane(
                            title: "STL",
                            detail: job.sourceTriangleCount > 0 ? ui("%@ · triangles", job.sourceTriangleCount.formatted()) : nil,
                            model: job.sourcePreview?.node,
                            empty: job.emptyPreviewNote(in: .stl),
                            showTitle: job.source != nil
                        )
                    }
                    if currentLayout.showsResult, let result = job.resultPreview {
                        previewPane(
                            title: "STEP",
                            detail: job.resultDetail,
                            model: result.faceCount > 0 ? result.node : nil,
                            empty: job.emptyPreviewNote(in: .step),
                            showTitle: true,
                            isResult: true
                        )
                        .overlay(alignment: .bottomTrailing) {
                            if job.showDeviation {
                                DeviationLegend()
                                    .padding(.trailing, 15)
                                    .padding(.bottom, 110)
                            }
                        }
                        .overlay(alignment: .leading) {
                            if currentLayout == .comparison { Divider() }
                        }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: job.resultPreview != nil)
                .clipped()
                .overlay(alignment: .topTrailing) {
                    HStack(alignment: .top, spacing: 5) {
                        if job.sourcePreview != nil || job.resultPreview != nil {
                            OrientationCube(camera: camera)
                                .frame(width: 84, height: 84)
                        }
                    }
                    .padding(7)
                }

                VStack(spacing: 8) {
                    if job.running || job.status != nil {
                        HStack(spacing: 9) {
                            if job.running { ProgressView().controlSize(.small) }
                            Text(job.displayStatus ?? ui("Preparing"))
                                .lineLimit(2)
                                .font(.callout)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
                    }

                    WorkspaceDock {
                        bodiesButton(.stl)
                        Rectangle().fill(Palette.border).frame(width: 1, height: 18)
                            .padding(.horizontal, 2)

                        Button(ui(job.running ? "Stop" : "Convert to STEP"),
                               systemImage: job.running ? "stop.fill" : "play.fill") {
                            if job.running { job.cancel() } else { job.start() }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(MatteButtonStyle(highlighted: true, compact: true))
                        .disabled(job.running ? !job.canCancel : !job.canStart)
                        .help(ui(job.needsSelection ? "Select a body in the viewport" : "Convert to STEP"))

                        toolbarMenu(job.mode.title) {
                            Picker(ui("Mode"), selection: $job.mode) {
                                ForEach(Conversion.Mode.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.inline)
                        }
                        .disabled(!job.canEditBodies)

                        Rectangle().fill(Palette.border).frame(width: 1, height: 18)
                            .padding(.horizontal, 2)
                        Button(ui("Mesh Edges"), systemImage: "grid") { job.showEdges.toggle() }
                            .buttonStyle(MatteButtonStyle(highlighted: job.showEdges, compact: true))
                            .accessibilityValue(ui(job.showEdges ? "On" : "Off"))
                            .help(ui("Show or hide edges in both viewports"))
                            .disabled(!job.canEditBodies || (job.sourcePreview == nil && job.resultPreview == nil))
                        if job.canSwitchResultView {
                            Button(ui(job.showingCage ? "Show NURBS" : "Show Quad Mesh"),
                                   systemImage: job.showingCage ? "cube" : "square.grid.3x3",
                                   action: job.toggleResultView)
                                .buttonStyle(MatteButtonStyle(compact: true))
                                .help(ui(job.showingCage ? "Show NURBS" : "Show Quad Mesh"))
                        }
                        if job.canShowDeviation {
                            Button(action: job.toggleDeviation) {
                                Label(ui("Deviation"), systemImage: "chart.bar.xaxis")
                                    .labelStyle(.titleAndIcon)
                            }
                            .buttonStyle(MatteButtonStyle(highlighted: job.showDeviation))
                            .accessibilityValue(ui(job.showDeviation ? "On" : "Off"))
                            .help(ui("Distance from the STEP preview surface to the original STL"))
                        }
                        Button(ui("Fit All"), systemImage: "viewfinder") { fitVisibleModels(aspect: aspect) }
                            .buttonStyle(MatteButtonStyle(compact: true))
                            .help(AppShortcut.fit.hint)
                            .disabled(job.sourcePreview == nil && job.resultPreview == nil)
                        if job.resultPreview != nil { layoutSelector }
                        Button(ui("Log"), systemImage: "text.alignleft") {
                            job.bodiesMenu = nil
                            job.showLog.toggle()
                        }
                            .buttonStyle(MatteButtonStyle(highlighted: job.showLog, compact: true))
                            .help(ui("Conversion Log"))
                        Rectangle().fill(Palette.border).frame(width: 1, height: 18)
                            .padding(.horizontal, 2)
                        bodiesButton(.step)
                        if job.quad != nil {
                            Button(ui("Export OBJ"), systemImage: "square.and.arrow.up", action: job.exportOBJ)
                                .buttonStyle(MatteButtonStyle(compact: true)).help(ui("Export OBJ"))
                        }
                        Button(ui("Delete Other Bodies…"), systemImage: "trash.slash") {
                            confirmsDeleteOthers = true
                        }
                        .buttonStyle(MatteButtonStyle(compact: true))
                        .disabled(!job.canDeleteOtherBodies)
                        .help(ui("Delete Other Bodies…"))
                        SettingsLink {
                            Image(systemName: "gearshape").accessibilityLabel(ui("Settings"))
                        }
                        .buttonStyle(MatteButtonStyle(compact: true))
                        .help(ui("Settings"))
                    }
                    .labelStyle(.iconOnly)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 11)
            }
            .layoutPriority(1)
            if let side = job.bodiesMenu {
                WorkspaceInspectorCard { BodyList(job: job, side: side) }
                    .padding(8).frame(width: sidebarWidth)
                    .background(Color(nsColor: DraftingPaper.background))
            } else if job.showLog {
                WorkspaceInspectorCard {
                    ScrollView {
                        Text(job.log.isEmpty ? ui("The conversion log is empty.") : job.log)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8).frame(width: sidebarWidth)
                .background(Color(nsColor: DraftingPaper.background))
            }
        }
        .background(BodyShortcuts(delete: job.deleteSelection, undo: job.undoDeletion,
                                  isolate: job.toggleIsolation, randomizeColor: job.randomizeBodyColors, keyDown: { fitShortcut($0, aspect: aspect) }))
        .alert(ui("Delete all other bodies?"), isPresented: $confirmsDeleteOthers) {
            Button(ui("Delete"), role: .destructive) { job.deleteOtherBodies() }
            Button(ui("Cancel"), role: .cancel) {}
        } message: {
            Text(ui("This removes both STL and STEP for the other bodies. Use Command-Z to undo."))
        }
    }

    private var layoutSelector: some View {
        HStack(spacing: 2) {
            ForEach(ModelViewportLayout.allCases, id: \.self) { layout in
                Button {
                    preferredLayout = layout
                    if layout == .source { job.activate(.stl) }
                    if layout == .result { job.activate(.step) }
                } label: {
                    Text(layout.title)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(currentLayout == layout ? Palette.button : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(currentLayout == layout ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ui("Viewport Layout"))
    }

    private func fitVisibleModels(aspect: CGFloat) {
        let source = currentLayout.showsSource ? job.sourcePreview?.node : nil
        let result = currentLayout.showsResult ? job.resultPreview?.node : nil
        camera.fit([source, result].compactMap { $0 }, aspect: aspect)
    }

    private func fitShortcut(_ event: NSEvent, aspect: CGFloat) -> Bool {
        guard AppShortcut.fit.matches(event), job.sourcePreview != nil || job.resultPreview != nil else { return false }
        if !event.isARepeat { fitVisibleModels(aspect: aspect) }
        return true
    }

    private func bodiesButton(_ side: Conversion.Side) -> some View {
        Button {
            job.activate(side)
            job.showLog = false
            job.bodiesMenu = job.bodiesMenu == side ? nil : side
        } label: {
            Label(side.rawValue, systemImage: "list.bullet")
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .frame(width: 62)
        }
        .buttonStyle(MatteButtonStyle(highlighted: job.bodiesMenu == side))
        .accessibilityLabel(ui("%@ Bodies", side.rawValue))
        .disabled(job.source == nil || job.loading)

    }

    private func toolbarMenu<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) {
            HStack(spacing: 8) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(Palette.button, in: RoundedRectangle(cornerRadius: 6))
        .fixedSize()
    }

    private func previewPane(title: String, detail: String?, model: SCNNode?,
                             empty: String, showTitle: Bool, isResult: Bool = false) -> some View {
        let side: Conversion.Side = isResult ? .step : .stl
        return ZStack(alignment: .top) {
            QuadPreview(model: model, showEdges: job.showEdges && !(isResult && job.showDeviation), camera: camera,
                        selection: job.selectedParts, partName: job.selectedName, isResult: isResult,
                        deviation: isResult ? job.visibleDeviation : [:],
                        select: { job.select($0, in: side, extending: $1, toggling: $2) }, rename: job.rename,
                        bodyColors: job.bodyColors,
                        cadOverlay: (isResult ? job.resultPreview : job.sourcePreview).flatMap {
                            dicom.ctOverlay(for: job, side: side, in: $0.frame)
                        },
                        paperFrame: isResult ? job.resultPreview?.frame : job.sourcePreview?.frame)
            if model == nil {
                VStack(spacing: 9) {
                    Image(systemName: "cube")
                        .font(.system(size: 31, weight: .light))
                    Text(empty)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(Color(nsColor: DraftingPaper.ink))
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
            if showTitle {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(nsColor: DraftingPaper.ink))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Palette.panel, in: Capsule())
                    .padding(.top, modulesPinned ? 54 : 12)
                    .help(detail ?? title)
                    .accessibilityValue(detail ?? "")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BodyList: View {
    @ObservedObject var job: Conversion
    let side: Conversion.Side

    var body: some View {
        let rows = job.rows(in: side)
        let selectedRows = rows.filter { job.selectedParts.contains($0.id) }
        VStack(alignment: .leading, spacing: 8) {
            Text(ui("%@ Bodies", side.rawValue))
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 12)
            Divider()
            if rows.isEmpty {
                Text(ui(side == .step ? "No converted bodies yet" : "No STL bodies"))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { row in
                            let selected = job.selectedParts.contains(row.id)
                            HStack(spacing: 6) {
                                Button {
                                    let extend = NSEvent.modifierFlags.contains(.shift)
                                    job.select([row.id], in: side, extending: extend, toggling: extend)
                                } label: {
                                    Label(row.name, systemImage: "cube")
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .frame(height: 26)
                                        .contentShape(Rectangle())
                                }
                                .help(row.name)
                                .foregroundStyle(row.hidden ? .secondary : .primary)
                                .accessibilityAddTraits(selected ? .isSelected : [])

                                BodyColorControl(name: row.name, color: row.color) { job.setBodyColor($0, for: row.id) }
                                    .disabled(!job.canEditBodies)

                                Button(ui("Delete"), systemImage: "trash", role: .destructive) {
                                    job.delete(row.id, in: side)
                                }
                                .labelStyle(.iconOnly)
                                .disabled(!job.canEditBodies)
                                .help(ui("Delete"))
                                .accessibilityLabel(ui("Delete %@", row.name))
                                .frame(width: 24)
                            }
                            .padding(.horizontal, 8)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill((side == .stl ? Color.yellow : Palette.accent).opacity(0.16))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderless)
                .frame(height: CGFloat(min(rows.count, 10) * 28))
                if !selectedRows.isEmpty {
                    Divider()
                    HStack {
                        Button(ui("Randomize Body Colors"), systemImage: "paintpalette") { job.randomizeBodyColors() }
                            .disabled(!job.canRandomizeBodyColors)
                            .help(AppShortcut.randomizeColor.hint)
                        Spacer()
                        if selectedRows.count > 1 {
                            Button(ui("Delete %ld", selectedRows.count), systemImage: "trash", role: .destructive) {
                                job.deleteSelected(in: side)
                            }
                            .disabled(!job.canEditBodies)
                        }
                    }
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 10)
                }
            }
        }
        .font(.system(size: 12))
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct BodyShortcuts: NSViewRepresentable {
    @Environment(\.workspaceKeyAction) private var workspaceKeyAction
    var delete: () -> Bool = { false }
    var undo: () -> Bool
    var isolate: () -> Bool = { false }
    var randomizeColor: () -> Bool = { false }
    var keyDown: (NSEvent) -> Bool = { _ in false }
    var keyDownWhileEditing: (NSEvent) -> Bool = { _ in false }

    func makeNSView(context: Context) -> Monitor { Monitor() }

    func updateNSView(_ view: Monitor, context: Context) {
        view.deleteBody = delete
        view.undoDelete = undo
        view.isolateBodies = isolate
        view.randomizeColorAction = randomizeColor
        view.keyDownAction = keyDown
        view.editKeyAction = keyDownWhileEditing
        view.workspaceAction = workspaceKeyAction
    }

    final class Monitor: NSView {
        var deleteBody: () -> Bool = { false }
        var undoDelete: () -> Bool = { false }
        var isolateBodies: () -> Bool = { false }
        var randomizeColorAction: () -> Bool = { false }
        var keyDownAction: (NSEvent) -> Bool = { _ in false }
        var editKeyAction: (NSEvent) -> Bool = { _ in false }
        var workspaceAction: (NSEvent) -> Bool = { _ in false }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                if self.window?.firstResponder is NSTextView { return self.editKeyAction(event) ? nil : event }
                if self.workspaceAction(event) { return nil }
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if modifiers.isEmpty, event.keyCode == 51 || event.keyCode == 117 {
                    return self.deleteBody() ? nil : event
                }
                if modifiers == .command,
                   event.charactersIgnoringModifiers?.lowercased() == "z" || event.keyCode == 6 {
                    return self.undoDelete() ? nil : event
                }
                if AppShortcut.isolate.matches(event) {
                    return event.isARepeat || self.isolateBodies() ? nil : event
                }
                if self.keyDownAction(event) { return nil }
                if AppShortcut.randomizeColor.matches(event) {
                    return event.isARepeat || self.randomizeColorAction() ? nil : event
                }
                return event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

@MainActor
final class Conversion: ObservableObject, Identifiable {
    let camera = PreviewCamera()
    // Both tools use the document frame. Keep the viewport alive across tool changes.
    lazy var modelingCamera: PreviewCamera = {
        cad.camera.restore(camera.state)
        return cad.camera
    }()

    enum Mode: String, CaseIterable {
        case quadFlow = "fitted"
        case planarFaces = "planar"

        var title: String {
            switch self {
            case .quadFlow: Brand.engine
            case .planarFaces: ui("Planar Faces")
            }
        }
    }

    enum Side: String {
        case stl = "STL"
        case step = "STP"
    }

    struct BodyRow: Identifiable {
        let id: Int
        let name: String
        let hidden: Bool
        let color: BodyColor?
    }

    private struct Part {
        var name: String
        let source: URL
        var triangles = 0
        var preview: PreviewMesh.Display?
        var sourceHidden = false
        var sourceDeleted = false
        var result: ConvertedPart?
        var color: BodyColor?
        var sourceRevision = UUID()

        mutating func unloadPreview() {
            preview?.node.removeFromParentNode()
            preview = nil
        }
    }

    private struct ConvertedPart {
        let step: URL
        var preview: PreviewMesh.Display?
        let previewURL: URL?
        let detail: String?
        let cage: URL?
        var cagePreview: PreviewMesh.Display?
        var showingCage = false
        var hidden = false
        var deviation: DeviationSamples?
        var externalSTEP = false
        var revision = UUID()

        mutating func unloadPreviews() {
            preview?.node.removeFromParentNode()
            cagePreview?.node.removeFromParentNode()
            preview = nil
            cagePreview = nil
            deviation = nil
        }
    }

    private enum Deletion {
        case source(Int)
        case result(Int, ConvertedPart)
    }

    private enum PreviewKind: Hashable { case source, surface, cage }

    private struct PreviewRequest: Hashable {
        let part: Int
        let kind: PreviewKind
        let url: URL
    }

    private struct PresentationSession {
        let id = UUID()
        let drafting: Bool
        var selection: Set<Int>
        var hidden: Set<Int>
        var choices: [Int: [Side]]?
        var deviation = false
    }

    @Published private(set) var sourceFiles: [URL] = []
    @Published private(set) var projectURL: URL?
    @Published private(set) var projectDirty = false
    @Published private(set) var selectedParts: Set<Int> = []
    @Published private var parts: [Part] = []
    @Published private(set) var sourcePreview: PreviewMesh.Display?
    @Published private(set) var sourcePreviewNote: String?
    @Published private(set) var resultPreview: PreviewMesh.Display?
    @Published private(set) var measurePreview: PreviewMesh.Display?
    @Published private(set) var loading = false
    @Published private(set) var running = false
    @Published private(set) var successfulConversions = 0
    @Published private(set) var stopping = false
    @Published private var exporting = false
    @Published private(set) var status: String?
    @Published private var progressText: String?
    @Published private(set) var log = ""
    @Published var mode = Mode.quadFlow {
        didSet { if oldValue != mode, !loading, source != nil { projectDirty = true } }
    }
    @Published var showEdges = true {
        didSet { if oldValue != showEdges, !loading, source != nil { projectDirty = true } }
    }
    @Published private(set) var showDeviation = false
    @Published private var presentation: PresentationSession?
    @Published private(set) var isInCAD = false
    let cad = CADWorkspace()
    let documentID = UUID()
    private(set) var dicomSTLHeaderAlignment: DICOMAlignment?

    var dicomFormatsShareCoordinates: Bool {
        hasOriginalSTL && !parts.contains { $0.result?.externalSTEP == true }
    }

    func dicomPreview(_ side: Side) -> PreviewMesh.Display? {
        let preview = side == .stl ? sourcePreview : resultPreview
        guard let display = preview, !isPresenting, display.faceCount > 0 else { return nil }
        return display
    }
    @Published var selectedCADBodies = Set<Int>()
    @Published var selectedTrajectoryID: UUID?
    var visibleTrajectories: [MeasureConstruction] {
        measurements.constructions.filter { $0.screw != nil && !$0.hidden }
    }
    var activeTrajectory: MeasureConstruction? {
        let visible = visibleTrajectories
        return visible.count == 1 ? visible.first : visible.first { $0.id == selectedTrajectoryID }
    }
    @Published var measurements = Measurements() {
        didSet { if oldValue != measurements, !loading { projectDirty = true } }
    }
    @Published var drafting = DraftingDocument() {
        didSet { if oldValue.sheets != drafting.sheets, !loading { projectDirty = true } }
    }
    private(set) var draftingNavigation: [DraftingSide: DraftingFraming] = [:]
    private(set) var initialDraftingFramings: [DraftingSide: DraftingFraming] = [:]
    private(set) var draftingSide: DraftingSide?
    var measurementFrame: PreviewMesh.Frame? { previewFrame }
    var measureHiddenBodies: Set<Int> { presentation?.hidden.filter(containsMeasureBody) ?? [] }
    var bodyColors: [Int: BodyColor] {
        Dictionary(uniqueKeysWithValues: parts.enumerated().compactMap { index, part in
            part.color.map { (index, $0) }
        })
    }
    var preparingMeasurePreview: Bool { isPresenting && presentation?.choices == nil }

    @Published var showLog = false
    @Published var bodiesMenu: Side?
    private var activeSide = Side.stl
    private var deletions: [[Deletion]] = []
    @Published private var isolatedBodies: Set<Int>?
    private var previewFrame: PreviewMesh.Frame?
    private var failedPreviews: Set<PreviewRequest> = []
    private var reloadingPreviews = false
    @Published private var measuringDeviation = false
    private var unavailableDeviation: Set<URL> = []

    var source: URL? { sourceFiles.first }
    var documentName: String {
        if let projectURL { return projectURL.deletingPathExtension().lastPathComponent }
        if segmentationSeriesID != nil { return ui("Segmentation · %ld models", sourceFiles.count) }
        return sourceFiles.count > 1 ? ui("Assembly · %ld files", sourceFiles.count) : (source?.lastPathComponent ?? "")
    }
    var isPresenting: Bool { presentation != nil }
    var isDrafting: Bool { presentation?.drafting == true }
    var visibleSelection: Set<Int> { presentation?.selection ?? selectedParts }
    var deviationActive: Bool { presentation?.deviation ?? showDeviation }
    var hasResult: Bool { parts.contains { $0.result != nil } }
    var hasOriginalSTL: Bool { parts.contains { !$0.sourceDeleted && $0.result?.externalSTEP != true } }
    private var selectedPart: Int? { visibleSelection.count == 1 ? visibleSelection.first : nil }
    var selectedName: String? { selectedPart.map { parts[$0].name } }
    var needsSelection: Bool { hasOriginalSTL && sourceCount > 1 && calculationParts.isEmpty }
    var canStart: Bool { !loading && !exporting && !calculationParts.isEmpty }
    var canCancel: Bool { running && !stopping }
    var displayStatus: String? {
        guard let progressText else { return status }
        return [progressText, status].compactMap { $0 }.joined(separator: " · ")
    }
    var canEditBodies: Bool { !loading && !running && !exporting }
    var canClose: Bool { canEditBodies && !cad.busy }
    var canSaveProject: Bool { canEditBodies && !cad.busy && !parts.isEmpty }
    var canExportSTEP: Bool { !running && !exporting && parts.contains { $0.result != nil } }
    var canExportSelectedSTEP: Bool { canExportSTEP && selectedPart.flatMap { parts[$0].result } != nil }
    var canExportModel: Bool { canClose && (isInCAD ? !cad.bodies.isEmpty : isPresenting && !isDrafting ? hasOriginalSTL : bodyCount > 0) }
    var hasReusableScene: Bool { loading || (bodyCount > 0 && (!cad.initialized || !cad.bodies.isEmpty)) }
    private var selectedSolids: [CADBody] { cad.bodies.filter { selectedCADBodies.contains($0.id) && !$0.hidden } }
    var canExportSelectedModel: Bool {
        canExportModel && (isInCAD ? !selectedSolids.isEmpty : isPresenting && !isDrafting ? !conversionIDs(selectedOnly: true).isEmpty : selectedPart != nil)
    }
    var quad: URL? { parts.count == 1 ? parts.first?.result?.cage : nil }
    var canSwitchResultView: Bool { !showDeviation && resultPart.flatMap { parts[$0].result?.cage } != nil }
    var showingCage: Bool { resultPart.flatMap { parts[$0].result?.showingCage } ?? false }
    var sourceTriangleCount: Int { parts.reduce(0) { $0 + ($1.sourceDeleted ? 0 : $1.triangles) } }
    var resultDetail: String? {
        let results = parts.compactMap(\.result)
        if showDeviation {
            if measuringDeviation { return ui("Measuring distances to the STL…") }
            if visibleDeviation.isEmpty { return ui("No deviation map for visible bodies") }
            return ui("Preview measurement · STEP → STL")
        }
        if bodyCount > 1 { return ui("%ld of %ld · STEP parts", results.count, bodyCount) }
        guard let result = results.first else { return nil }
        if result.showingCage && !showDeviation, let cage = result.cagePreview { return ui("%@ · quads", cage.faceCount.formatted()) }
        return result.detail?
            .replacingOccurrences(of: "плоские грани STEP", with: "planar STEP faces")
            .replacingOccurrences(of: "NURBS-грани STEP", with: "NURBS STEP faces")
            .replacingOccurrences(of: "planar STEP faces", with: ui("planar STEP faces"))
            .replacingOccurrences(of: "NURBS STEP faces", with: ui("NURBS STEP faces"))
    }
    var canShowDeviation: Bool { parts.contains { $0.result?.previewURL != nil } }
    var visibleDeviation: [Int: DeviationSamples] {
        guard deviationActive else { return [:] }
        return Dictionary(uniqueKeysWithValues: parts.indices.compactMap { id in
            guard !isHidden(id, in: .step), let samples = parts[id].result?.deviation else { return nil }
            return (id, samples)
        })
    }

    private var sourceCount: Int { parts.filter { !$0.sourceDeleted }.count }
    private var bodyCount: Int { parts.filter { !$0.sourceDeleted || $0.result != nil }.count }
    private var calculationParts: [Int] {
        let meshes = parts.indices.filter { contains($0, in: .stl) && parts[$0].result?.externalSTEP != true }
        if !visibleSelection.isEmpty { return meshes.filter(visibleSelection.contains) }
        if isPresenting { return meshes.filter { !isHidden($0, in: .stl) } }
        return meshes.count == 1 ? meshes : []
    }
    private var resultPart: Int? { selectedPart ?? (parts.count == 1 ? 0 : nil) }
    private let work = FileManager.default.temporaryDirectory
        .appendingPathComponent(Brand.name, isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var process: Process?
    private var isCheckingSurfaceCandidate = false
    var surfaceReports: [String: DICOMSegmentation.SurfaceReport] = [:]
    private var generatedDirectory: URL?
    @Published var ctPlan: CTPlan? {
        didSet { if ctPlan != oldValue && !loading { projectDirty = true } }
    }
    private(set) var segmentationSeriesID: String?

    deinit {
        try? FileManager.default.removeItem(at: work)
        if let generatedDirectory { try? FileManager.default.removeItem(at: generatedDirectory) }
    }

    func openSource(_ urls: [URL], generatedDirectory: URL? = nil, segmentationSeries: String? = nil) {
        self.generatedDirectory = generatedDirectory
        segmentationSeriesID = segmentationSeries
        sourceFiles = urls
        loading = true
        sourcePreviewNote = ui("Loading model…")
        let work = self.work
        Task {
            let imported = await Task.detached(priority: .userInitiated) {
                Result {
                    let (parts, frame) = try Self.importParts(urls, work: work)
                    return (parts, frame, DICOMAlignment.fromSTLHeaders(urls))
                }
            }.value
            switch imported {
            case .success(let (parts, frame, detectedAlignment)):
                self.parts = parts
                dicomSTLHeaderAlignment = detectedAlignment
                previewFrame = frame
                showSources()
                showResults()
                sourcePreviewNote = nil
                projectDirty = true
            case .failure(let error):
                if urls.count == 1, let url = urls.first, url.pathExtension.lowercased() == "stl" {
                    parts = [Part(name: url.deletingPathExtension().lastPathComponent, source: url)]
                }
                sourcePreviewNote = generatedDirectory == nil ? error.localizedDescription
                    : ui("Could not display the segmented models.") + " " + error.localizedDescription
                log += "\n\(error.localizedDescription)\n"
            }
            loading = false
        }
    }

    private nonisolated static func importParts(_ urls: [URL], work: URL) throws -> ([Part], PreviewMesh.Frame) {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var inputs: [(name: String, mesh: PreviewMesh, originalSTL: URL?, step: CADBody.Files?)] = []
        for (fileIndex, url) in urls.enumerated() {
            let base = url.deletingPathExtension().lastPathComponent
            if url.pathExtension.lowercased() == "stl" {
                let mesh = try PreviewMesh.load(url)
                let byteCount = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                let binary = (try? PreviewMesh.stlTriangleCount(url)).map { byteCount == 84 + 50 * $0 } == true
                inputs.append((base, mesh, binary ? url : nil, nil))
            } else {
                let folder = work.appendingPathComponent("step-\(fileIndex)", isDirectory: true)
                let loaded = try CADWorker.run(.init(action: .readSTEP, inputs: [.init(base, url)]),
                                               directory: folder, session: CADWorker.Session())
                guard let bodies = loaded.bodies, !bodies.isEmpty else {
                    throw CADIssue.engine(loaded.failures?.first?.error ?? "read")
                }
                for (index, body) in bodies.enumerated() {
                    let files = CADBody.Files(folder: folder, prefix: String(index))
                    inputs.append((body.name, try PreviewMesh.load(files.mesh), nil, files))
                }
            }
        }
        let frame = try PreviewMesh.frame(for: inputs.map(\.mesh))
        var parts: [Part] = []
        for (id, model) in inputs.enumerated() {
            let input = work.appendingPathComponent("part-\(id).stl")
            if let original = model.originalSTL {
                try FileManager.default.copyItem(at: original.resolvingSymlinksInPath(), to: input)
            } else {
                try model.mesh.writeSTL(input)
            }
            let loaded = try model.mesh.makeDisplay(in: frame, part: id)
            var part = Part(name: model.name, source: input, triangles: model.mesh.faceCount, preview: loaded)
            if let step = model.step {
                // The tessellation of an imported STEP is only a display asset.
                part.sourceDeleted = true
                part.preview = nil
                part.result = ConvertedPart(step: step.step, preview: loaded, previewURL: step.mesh,
                                            detail: ui("Imported STEP"), cage: nil, externalSTEP: true)
            }
            parts.append(part)
        }
        return (parts, frame)
    }

    func openProject(_ url: URL) {
        projectURL = url
        loading = true
        sourcePreviewNote = ui("Opening project…")
        let work = self.work.appendingPathComponent("project", isDirectory: true)
        Task {
            let opened = await Task.detached(priority: .userInitiated) {
                Result { try Self.restoreProject(url, work: work) }
            }.value
            switch opened {
            case .success(let (manifest, restored, cadBodies, cuts)):
                ctPlan = manifest.ctPlan
                segmentationSeriesID = manifest.ctPlan?.series
                dicomSTLHeaderAlignment = manifest.ctPlan == nil ? nil : .lps
                parts = restored
                cad.restore(cadBodies, construction: manifest.cadConstruction, cuts: cuts)
                measurements = manifest.measurements ?? Measurements()
                drafting = manifest.drafting ?? DraftingDocument()
                draftingNavigation = [:]
                initialDraftingFramings = [:]
                draftingSide = nil
                sourceFiles = restored.map(\.source)
                previewFrame = manifest.frame
                showSources()
                sourcePreviewNote = nil
                mode = Mode(rawValue: manifest.mode) ?? .quadFlow
                showEdges = manifest.showEdges
                activeSide = Side(rawValue: manifest.activeSide) ?? .stl
                selectedParts = Set(manifest.selection.filter { contains($0, in: activeSide) })
                camera.restore(manifest.camera)
                showResults()
            case .failure(let error):
                sourcePreviewNote = ui("Could not open the project.")
                status = error.localizedDescription
                log += "\n\(error.localizedDescription)\n"
            }
            loading = false
        }
    }

    private nonisolated static func restoreProject(_ url: URL, work: URL)
        throws -> (ProjectManifest, [Part], [CADBody]?, [CADRecordedCut]) {
        let (manifest, assets) = try ProjectStorage.read(url, into: work)
        let cadBodies = try ProjectStorage.readCAD(manifest, from: url, into: work)
        let cuts = try ProjectStorage.readCuts(manifest, from: url, into: work)
        let frame = manifest.frame
        if let frame, !frame.diameter.isFinite || frame.diameter <= 0 { throw PreviewError.badGeometry }
        let parts = try zip(manifest.bodies, assets).enumerated().map { id, body in
            let (metadata, files) = body
            var part = Part(name: metadata.name, source: files.source, sourceHidden: metadata.sourceHidden,
                            sourceDeleted: metadata.sourceDeleted || metadata.output?.externalSTEP == true, color: metadata.color,
                            sourceRevision: metadata.sourceRevision ?? UUID())
            if frame != nil {
                if metadata.sourceHidden || part.sourceDeleted {
                    part.triangles = try PreviewMesh.stlTriangleCount(files.source)
                } else {
                    let display = try makePreview(PreviewRequest(part: id, kind: .source, url: files.source), frame: frame)
                    part.preview = display
                    part.triangles = display.faceCount
                }
            }
            if let output = metadata.output, let step = files.step {
                let showingCage = output.showingCage && files.cage != nil
                let preview = try (!output.hidden && !showingCage ? files.preview : nil).map {
                    try PreviewMesh.load($0).makeDisplay(in: frame, part: id)
                }
                let cage = try (!output.hidden && showingCage ? files.cage : nil).map {
                    try PreviewMesh.load($0).makeDisplay(in: frame, part: id)
                }
                part.result = ConvertedPart(step: step, preview: preview, previewURL: files.preview,
                                            detail: output.detail, cage: files.cage, cagePreview: cage,
                                            showingCage: showingCage, hidden: output.hidden,
                                            externalSTEP: output.externalSTEP ?? false, revision: output.revision ?? UUID())
            }
            return part
        }
        return (manifest, parts, cadBodies, cuts)
    }

    func saveProject(saveAs: Bool = false, onSaved: (() -> Void)? = nil) {
        guard canSaveProject else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        let destination: URL
        if !saveAs, let projectURL {
            destination = projectURL
        } else {
            let panel = NSSavePanel()
            panel.title = ui("Save BRSH Ruler Project")
            panel.allowedContentTypes = [projectType]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = projectURL?.deletingPathExtension().lastPathComponent
                ?? (sourceFiles.count > 1 ? ui("Assembly") : source?.deletingPathExtension().lastPathComponent ?? ui("Project"))
            if projectURL == nil, let input = sourceFiles.first { panel.directoryURL = input.deletingLastPathComponent() }
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url.pathExtension.isEmpty ? url.appendingPathExtension("quadloom") : url
        }
        let bodies = parts.map { part in
            let output = part.result.map {
                ProjectManifest.Body.Output(detail: $0.detail, hidden: $0.hidden, showingCage: $0.showingCage,
                                            externalSTEP: $0.externalSTEP ? true : nil, revision: $0.revision)
            }
            return ProjectManifest.Body(name: part.name, sourceHidden: part.sourceHidden,
                                        sourceDeleted: part.sourceDeleted, output: output, color: part.color,
                                        sourceRevision: part.sourceRevision)
        }
        var recordedDrawing = drafting
        recordedDrawing.framings.merge(draftingNavigation) { _, newer in newer }
        recordedDrawing.side = draftingSide ?? drafting.side
        let cadAssets: [CADBody]? = cad.initialized ? cad.bodies : nil
        let cutAssets = cad.cuts
        let manifest = ProjectManifest(ctPlan: ctPlan, version: 1, bodies: bodies, mode: mode.rawValue, showEdges: showEdges,
                                       selection: visibleSelection.sorted(), frame: previewFrame,
                                       camera: (isPresenting && !isDrafting || isInCAD) ? modelingCamera.state : camera.state, activeSide: activeSide.rawValue,
                                       measurements: measurements.isEmpty && measurements.anatomicalFrame == nil ? nil : measurements,
                                       drafting: recordedDrawing.isEmpty ? nil : recordedDrawing, cad: cadAssets?.map(\.record),
                                       cadConstruction: cad.construction.isEmpty ? nil : cad.construction,
                                       cadCuts: cutAssets.isEmpty ? nil : cutAssets.map(\.record))
        let assets = parts.map {
            ProjectAssets(source: $0.source, step: $0.result?.step, preview: $0.result?.previewURL, cage: $0.result?.cage)
        }
        exporting = true
        status = ui("Saving project…")
        Task {
            let saved = await Task.detached(priority: .utility) {
                Result { try ProjectStorage.write(manifest, assets: assets, cad: cadAssets, cuts: cutAssets, to: destination) }
            }.value
            exporting = false
            switch saved {
            case .success:
                projectURL = destination.standardizedFileURL
                projectDirty = ctPlan != manifest.ctPlan || measurements != (manifest.measurements ?? Measurements())
                    || drafting.sheets != (manifest.drafting?.sheets ?? [:])
                    || parts.map(\.color) != manifest.bodies.map(\.color)
                    || (cad.initialized ? cad.bodies : nil) != cadAssets
                    || cad.construction != (manifest.cadConstruction ?? CADConstruction())
                    || cad.cuts != cutAssets
                drafting.framings = recordedDrawing.framings
                drafting.side = recordedDrawing.side
                status = ui("Project saved · %@", destination.lastPathComponent)
                onSaved?()
            case .failure(let error):
                status = ui("Could not save the project.")
                log += "\n\(error.localizedDescription)\n"
            }
        }
    }

    func activate(_ side: Side) { activeSide = side }

    func select(_ ids: Set<Int>, in side: Side, extending: Bool, toggling: Bool) {
        let valid = ids.filter { contains($0, in: side) }
        var selection = visibleSelection
        if toggling {
            selection.formSymmetricDifference(valid)
        } else if extending {
            selection.formUnion(valid)
        } else {
            selection = valid
        }
        if isPresenting {
            presentation?.selection = selection
        } else {
            activate(side)
            selectedParts = selection
        }
    }

    private func contains(_ id: Int, in side: Side) -> Bool {
        guard parts.indices.contains(id) else { return false }
        return side == .stl ? !parts[id].sourceDeleted : parts[id].result != nil
    }

    private func storedHidden(_ id: Int, in side: Side) -> Bool {
        side == .stl ? parts[id].sourceHidden : parts[id].result?.hidden == true
    }

    var isIsolated: Bool { isolatedBodies != nil }
    private var hasSavedHiddenBodies: Bool {
        parts.indices.contains { id in
            [.stl, .step].contains { contains(id, in: $0) && storedHidden(id, in: $0) }
        }
    }

    @discardableResult
    func toggleIsolation() -> Bool {
        guard canEditBodies else { return false }
        let selected = visibleSelection.filter(containsMeasureBody)
        if isIsolated || selected.isEmpty {
            let savedHidden = hasSavedHiddenBodies
            let sessionHidden = !measureHiddenBodies.isEmpty
            guard isIsolated || savedHidden || sessionHidden else { return false }
            isolatedBodies = nil
            if sessionHidden { presentation?.hidden = [] }
            if savedHidden {
                for id in parts.indices {
                    parts[id].sourceHidden = false
                    parts[id].result?.hidden = false
                }
                projectDirty = true
            }
            if savedHidden || sessionHidden {
                failedPreviews.removeAll()
                unavailableDeviation.removeAll()
            }
        } else {
            isolatedBodies = selected
        }
        if isPresenting { refreshPresentationVisibility() }
        else {
            showSources()
            showResults()
            reloadPreviews()
        }
        return true
    }

    private func isHidden(_ id: Int, in side: Side, includingIsolation: Bool = true) -> Bool {
        if includingIsolation, let isolatedBodies { return !isolatedBodies.contains(id) }
        if let presentation { return presentation.hidden.contains(id) }
        return storedHidden(id, in: side)
    }

    func beginPresentation() { beginPresentation(drafting: false) }

    func beginCAD() {
        guard canEditBodies, !isPresenting, source != nil || cad.initialized else { return }
        configureCAD()
        isInCAD = true
    }

    private func configureCAD() {
        cad.configure(directory: work.appendingPathComponent("cad", isDirectory: true))
        cad.didEdit = { [weak self] in self?.projectDirty = true }
    }

    func addDICOMCylinder(_ endpoints: [SIMD3<Double>], diameter: Double, name: String, importSTEP: Bool,
                         onComplete: @escaping (Bool) -> Void) {
        guard canClose, endpoints.count == 2, simd_distance(endpoints[0], endpoints[1]) > 1e-6,
              diameter.isFinite, diameter > 1e-6 else { onComplete(false); return }
        configureCAD()
        let inputs = !cad.initialized && importSTEP ? cadResults(preferSelection: false) : []
        let values = endpoints.flatMap { [$0.x, $0.y, $0.z] } + [diameter]
        cad.apply(.init(action: .trajectoryCylinder, inputs: inputs, values: values, name: name), onComplete: onComplete)
    }

    func endCAD() {
        guard !cad.busy else { return }
        isInCAD = false
    }

    func cadResults(preferSelection: Bool) -> [CADRequest.Input] {
        parts.indices.filter { !preferSelection || selectedParts.contains($0) }.compactMap(cadInput)
    }

    func beginDrafting() { beginPresentation(drafting: true) }

    func rememberDrafting(_ framing: DraftingFraming, on side: DraftingSide, baseline: DraftingFraming? = nil) {
        guard framing.isValid else { return }
        if let baseline, baseline.isValid, initialDraftingFramings[side] == nil {
            initialDraftingFramings[side] = baseline
        }
        draftingNavigation[side] = framing
        draftingSide = side
    }

    private func beginPresentation(drafting: Bool) {
        guard !isPresenting, source != nil, canEditBodies else { return }
        let hidden = Set(parts.indices.filter { id in
            if !drafting { return !isOriginal(id) || parts[id].sourceHidden }
            return [.stl, .step].allSatisfy { !contains(id, in: $0) || storedHidden(id, in: $0) }
        })
        let session = PresentationSession(drafting: drafting, selection: selectedParts.subtracting(hidden), hidden: hidden)
        presentation = session
        sourcePreview = nil
        resultPreview = nil
        failedPreviews.removeAll()
        if !drafting {
            activeSide = .stl
            presentation?.choices = [:]
            refreshPresentationVisibility()
            return
        }
        let candidates = parts.map { part in
            (sourceCount: part.sourceDeleted ? nil : part.triangles, resultURL: part.result?.previewURL,
             resultCount: (part.result?.preview?.node as? PreviewSurface).map {
                $0.triangleIndices.count / (3 * MemoryLayout<UInt32>.size)
            })
        }
        Task { [weak self] in
            let choices = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: candidates.enumerated().map { id, candidate in
                    var sides: [Side] = candidate.sourceCount == nil ? [] : [.stl]
                    if let url = candidate.resultURL {
                        let count = candidate.resultCount ?? (try? PreviewMesh.objTriangleCount(url)) ?? Int.max
                        if let sourceCount = candidate.sourceCount, sourceCount > 0, sourceCount <= count {
                            sides.append(.step)
                        } else {
                            sides.insert(.step, at: 0)
                        }
                    }
                    return (id, sides)
                })
            }.value
            guard let self, self.presentation?.id == session.id else { return }
            self.presentation?.choices = choices
            self.refreshPresentationVisibility()
        }
    }

    func endPresentation() {
        guard isPresenting else { return }
        if let session = presentation, !session.drafting {
            selectedParts = session.selection
        }
        presentation = nil
        measurePreview = nil
        refreshPresentationVisibility()
    }

    private func isOriginal(_ id: Int) -> Bool {
        contains(id, in: .stl) && parts[id].result?.externalSTEP != true
    }

    private func containsMeasureBody(_ id: Int) -> Bool {
        if isPresenting && !isDrafting { return isOriginal(id) }
        return contains(id, in: .stl) || contains(id, in: .step)
    }

    func selectMeasure(_ ids: Set<Int>, extending: Bool, toggling: Bool) {
        let visible = ids.filter(containsMeasureBody)
        guard let session = presentation else { return }
        if toggling { presentation?.selection = session.selection.symmetricDifference(visible) }
        else if extending { presentation?.selection = session.selection.union(visible) }
        else { presentation?.selection = visible }
    }

    var measureRows: [BodyRow] {
        parts.indices.compactMap { id in
            guard containsMeasureBody(id) else { return nil }
            return BodyRow(id: id, name: parts[id].name, hidden: isHidden(id, in: .stl), color: parts[id].color)
        }
    }

    func sectionSource(for body: Int) -> (revision: UUID, needsSTLUnits: Bool)? {
        guard parts.indices.contains(body), let side = measureSide(for: body) else { return nil }
        let part = parts[body]
        if side == .stl {
            return (part.sourceRevision, part.result?.externalSTEP != true)
        }
        return part.result.map { ($0.revision, false) }
    }

    func hasSectionSource(_ section: MeasuredSection) -> Bool {
        guard parts.indices.contains(section.body) else { return false }
        let part = parts[section.body]
        return (!part.sourceDeleted && part.sourceRevision == section.revision)
            || part.result?.revision == section.revision
    }

    func exportMeasurements() {
        guard !measurements.isEmpty,
              let destination = exportDestination(title: ui("Export Measurements"), type: .commaSeparatedText,
                                                  fileExtension: "csv") else { return }
        do {
            try measurements.csv().write(to: destination, atomically: true, encoding: .utf8)
            status = ui("Measurements exported")
        } catch {
            status = ui("Could not export measurements. ") + error.localizedDescription
        }
    }

    private func refreshPresentationVisibility() {
        guard !preparingMeasurePreview else { return }
        for id in parts.indices {
            let honorIsolation = isolatedBodies?.contains(id) == true
            let useSTL = isPresenting ? measureSide(for: id, includingIsolation: honorIsolation) == .stl : !isHidden(id, in: .stl, includingIsolation: honorIsolation)
            let useSTEP = isPresenting ? measureSide(for: id, includingIsolation: honorIsolation) == .step : !isHidden(id, in: .step, includingIsolation: honorIsolation)
            if !useSTL, parts[id].preview != nil { parts[id].unloadPreview() }
            if !useSTEP, let result = parts[id].result,
               result.preview != nil || result.cagePreview != nil || result.deviation != nil {
                parts[id].result?.unloadPreviews()
            }
            if isPresenting, useSTEP, parts[id].result?.cagePreview != nil {
                parts[id].result?.cagePreview?.node.removeFromParentNode()
                parts[id].result?.cagePreview = nil
            }
        }
        if isPresenting {
            showMeasurePreview()
        } else {
            showSources()
            showResults()
        }
        reloadPreviews()
    }

    func rows(in side: Side) -> [BodyRow] {
        parts.indices.compactMap { id in
            guard contains(id, in: side), side != .stl || isOriginal(id) else { return nil }
            let part = parts[id]
            let hidden = isHidden(id, in: side)
            return BodyRow(id: id, name: part.name, hidden: hidden, color: part.color)
        }
    }

    func emptyPreviewNote(in side: Side) -> String {
        if side == .stl {
            if let sourcePreviewNote { return sourcePreviewNote }
            if source == nil { return ui("Import an STL to get started") }
            if sourceCount == 0 { return ui("No STL bodies") }
            if !parts.indices.contains(where: { contains($0, in: .stl) && !isHidden($0, in: .stl) }) { return ui("All STL bodies are hidden") }
            return ui(nextPreview(for: .stl) == nil ? "STL preview unavailable" : "Loading STL preview…")
        }
        if !parts.indices.contains(where: { contains($0, in: .step) && !isHidden($0, in: .step) }) { return ui("All STEP bodies are hidden") }
        return ui(nextPreview(for: .step) == nil ? "STEP preview unavailable" : "Loading STEP preview…")
    }

    @discardableResult
    func deleteMeasureBodies(_ ids: Set<Int>) -> Bool {
        guard isPresenting, !isDrafting, canClose, !ids.isEmpty, ids.allSatisfy(isOriginal) else { return false }
        return delete(ids.sorted(), in: .stl)
    }

    func deleteSelection() -> Bool {
        deleteSelected(in: activeSide)
    }

    @discardableResult
    func deleteSelected(in side: Side) -> Bool {
        delete(selectedParts.sorted(), in: side)
    }

    @discardableResult
    func delete(_ id: Int, in side: Side) -> Bool {
        delete([id], in: side)
    }

    var canDeleteOtherBodies: Bool {
        canEditBodies && !isPresenting && selectedParts.contains(where: containsMeasureBody)
            && parts.indices.contains { !selectedParts.contains($0) && containsMeasureBody($0) }
    }

    func deleteOtherBodies() {
        guard canDeleteOtherBodies else { return }
        let others = parts.indices.filter { !selectedParts.contains($0) }
        _ = delete(others, in: [.stl, .step])
    }

    private func delete(_ ids: [Int], in side: Side) -> Bool { delete(ids, in: [side]) }

    private func delete(_ ids: [Int], in sides: [Side]) -> Bool {
        guard canEditBodies else { return false }
        var group: [Deletion] = []
        for side in sides {
            for id in ids where contains(id, in: side) {
                selectedParts.remove(id)
                switch side {
                case .stl:
                    parts[id].sourceDeleted = true
                    parts[id].unloadPreview()
                    group.append(.source(id))
                case .step:
                    if var result = parts[id].result {
                        result.unloadPreviews()
                        parts[id].result = nil
                        group.append(.result(id, result))
                    }
                }
            }
        }
        guard !group.isEmpty else { return false }
        projectDirty = true
        deletions.append(group)
        if deletions.count > 3 { deletions.removeFirst() }
        if isPresenting {
            presentation?.selection.subtract(ids)
            if let isolatedBodies, !isolatedBodies.contains(where: containsMeasureBody) { self.isolatedBodies = nil }
            refreshPresentationVisibility()
            status = ui("Removed %ld · ⌘Z to undo", ids.count)
            return true
        }
        if let isolatedBodies, !isolatedBodies.contains(where: containsMeasureBody) {
            self.isolatedBodies = nil
            showSources()
            showResults()
        } else {
            if sides.contains(.stl) { showSources() }
            if sides.contains(.step) { showResults() }
        }
        reloadPreviews()
        status = nil
        return true
    }

    func undoDeletion() -> Bool {
        guard canEditBodies, let group = deletions.popLast() else { return false }
        projectDirty = true
        var restored: Set<Int> = []
        var refreshSources = false
        var refreshResults = false
        for deletion in group {
            switch deletion {
            case .source(let id):
                parts[id].sourceDeleted = false
                refreshSources = true
                if activeSide == .stl { restored.insert(id) }
            case .result(let id, let result):
                parts[id].result = result
                refreshResults = true
                if activeSide == .step { restored.insert(id) }
            }
        }
        if isPresenting {
            presentation?.selection = restored
            refreshPresentationVisibility()
            status = nil
            return true
        }
        if !restored.isEmpty { selectedParts = restored }
        if refreshSources { showSources() }
        if refreshResults { showResults() }
        reloadPreviews()
        status = nil
        return true
    }

    var canRandomizeBodyColors: Bool {
        canEditBodies && visibleSelection.contains(where: containsMeasureBody)
    }

    @discardableResult
    func randomizeBodyColors() -> Bool {
        guard canRandomizeBodyColors else { return false }
        let ids = visibleSelection.filter(containsMeasureBody).sorted()
        var colored = parts
        for (id, color) in zip(ids, BodyColor.randomPalette(count: ids.count)) {
            colored[id].color = color
        }
        parts = colored
        projectDirty = true
        return true
    }

    func setBodyColor(_ color: BodyColor?, for id: Int) {
        guard canEditBodies, containsMeasureBody(id), parts[id].color != color else { return }
        parts[id].color = color
        projectDirty = true
    }

    func rename(_ part: Int, _ name: String) {
        guard !exporting, parts.indices.contains(part) else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, parts[part].name != name {
            parts[part].name = name
            projectDirty = true
        }
    }

    func start(mode requestedMode: Mode? = nil) {
        guard canStart else { return }
        runQueue(calculationParts, mode: requestedMode ?? mode)
    }

    func conversionIDs(selectedOnly: Bool) -> [Int] {
        let selection = visibleSelection
        return parts.indices.filter { isOriginal($0) && (!selectedOnly || selection.contains($0)) }
    }

    func stepReady(_ id: Int) -> Bool { parts.indices.contains(id) && parts[id].result != nil }

    func inCAD(_ id: Int) -> Bool {
        guard let revision = parts[id].result?.revision else { return false }
        return cad.bodies.contains { $0.record.importRevision == revision }
    }

    private func cadInput(_ id: Int) -> CADRequest.Input? {
        guard let result = parts[id].result, !inCAD(id) else { return nil }
        return .init(parts[id].name, result.step, revision: result.revision)
    }

    func sendToCAD(selectedOnly: Bool, open: @escaping () -> Void) {
        let ids = conversionIDs(selectedOnly: selectedOnly)
        guard canClose, isPresenting, !isDrafting, !ids.isEmpty else { return }
        let pending = ids.filter { !stepReady($0) }
        func transfer(_ complete: Bool) {
            guard complete else { return }
            let imported = cad.initialized ? [] : parts.indices.filter { parts[$0].result?.externalSTEP == true }
            let inputs = (ids + imported).compactMap(cadInput)
            guard !inputs.isEmpty else { open(); return }
            configureCAD()
            status = ui("Loading STEP into CAD…")
            cad.apply(.init(action: .add, inputs: inputs)) { success in
                self.status = self.cad.status ?? (success ? ui("STEP ready") : ui("No bodies in CAD"))
                if success { open() }
            }
        }
        if pending.isEmpty { transfer(true) }
        else { runQueue(pending, mode: mode, onComplete: transfer) }
    }

    func ungroup(_ id: Int) {
        guard canClose, isPresenting, !isDrafting, isOriginal(id), let frame = previewFrame else { return }
        let original = parts[id], firstNew = parts.count
        let source = original.source, name = original.name, color = original.color
        let folder = work.appendingPathComponent(UUID().uuidString)
        loading = true
        status = ui("Separating STL shells…")
        Task {
            defer { loading = false }
            do {
                let fragments = try await Task.detached(priority: .userInitiated) { () -> [Part] in
                    let shells = try PreviewMesh.load(source).stlComponents().sorted { $0.faceCount > $1.faceCount }
                    guard shells.count > 1 else { return [] }
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    return try shells.enumerated().map { n, mesh in
                        let url = folder.appendingPathComponent("\(n).stl")
                        try mesh.writeSTL(url)
                        let display = try mesh.makeDisplay(in: frame, part: n == 0 ? id : firstNew + n - 1)
                        return Part(name: n == 0 ? name : "\(name) · \(n + 1)",
                                    source: url, triangles: mesh.faceCount, preview: display, color: color)
                    }
                }.value
                guard let main = fragments.first else { status = ui("This STL is already one connected body"); return }
                parts[id].unloadPreview()
                parts[id] = main
                parts.append(contentsOf: fragments.dropFirst())
                if original.result != nil {
                    var snapshot = original
                    snapshot.sourceDeleted = true
                    snapshot.preview = nil
                    snapshot.result?.unloadPreviews()
                    parts.append(snapshot)
                }
                isolatedBodies = nil
                presentation?.hidden.remove(id)
                presentation?.selection = [id]
                projectDirty = true
                refreshPresentationVisibility()
                status = ui("Separated into %ld STL bodies", fragments.count)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                status = error.localizedDescription
            }
        }
    }

    private func runQueue(_ queue: [Int], mode: Mode, onComplete: ((Bool) -> Void)? = nil) {
        guard canClose, !queue.isEmpty, let resources = Bundle.main.resourceURL else { return }
        let script = resources.appendingPathComponent("engine/tools/convert.py")
        running = true
        stopping = false
        log = ""
        Task {
            var completed = 0
            var failures: [String] = []
            for (index, part) in queue.enumerated() {
                guard !stopping else { break }
                let name = parts[part].name
                progressText = queue.count > 1 ? "\(index + 1)/\(queue.count) · \(name)" : nil
                log += "\n\(index + 1)/\(queue.count) · \(name)\n"
                let success = await runPart(part, mode: mode, script: script)
                if success { completed += 1 }
                if stopping { break }
                if !success { failures.append("\(name) · \(status ?? "Conversion failed")") }
            }
            progressText = nil
            if stopping {
                status = ui("Conversion stopped · %ld of %ld complete", completed, queue.count)
            } else if queue.count > 1 {
                status = ui("%ld of %ld complete · %ld failed", completed, queue.count, failures.count)
            }
            if !failures.isEmpty { log += "\nConversion errors\n" + failures.joined(separator: "\n") + "\n" }
            let success = !stopping && completed == queue.count
            stopping = false
            running = false
            prepareDeviation()
            onComplete?(success)
        }
    }

    private func runPart(_ part: Int, mode: Mode, script: URL) async -> Bool {
        let source = parts[part].source
        let output = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let command = Process()
        let pipe = Pipe()
        command.executableURL = CADWorker.applicationPython
        command.arguments = ["-u", script.path, source.path, output.path,
                             "--mode", mode.rawValue]
        if mode == .quadFlow, let directory = generatedDirectory, !surfaceReports.isEmpty {
            command.arguments?.append(contentsOf: ["--segmentation-seeds", directory.appendingPathComponent("surfaces/step-seeds").path])
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        command.environment = environment
        command.standardOutput = pipe
        command.standardError = pipe
        do {
            try command.run()
        } catch {
            status = ui("Could not start the conversion.")
            log += error.localizedDescription + "\n"
            return false
        }
        process = command
        isCheckingSurfaceCandidate = false
        status = ui("Preparing…")

        let exitCode = await Task.detached(priority: .utility) { [weak self] in
            var buffer = Data()
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[..<end], as: UTF8.self)
                    buffer.removeSubrange(...end)
                    await self?.receive(line)
                }
            }
            if !buffer.isEmpty { await self?.receive(String(decoding: buffer, as: UTF8.self)) }
            command.waitUntilExit()
            return command.terminationStatus
        }.value
        process = nil
        guard !stopping else { return false }
        return await finished(exitCode, output: output, mode: mode, part: part)
    }

    private func receive(_ line: String) {
        guard !stopping else { return }
        switch line {
        case "OU_STAGE repair_sheet": status = ui("Checking the internal sheet and repairing the shell…")
        case "OU_STAGE simplify_fallback": status = ui("Preparing faceted STEP and checking deviation…")
        case "OU_STAGE planar":
            status = ui("Reconstructing planar faces and sharp edges…")
        case "OU_STAGE quad":
            isCheckingSurfaceCandidate = false
            status = ui("Building the quad mesh…")
        case "OU_STAGE quad_verify": status = ui("Checking the quad mesh…")
        case "OU_STAGE nurbs_candidate": isCheckingSurfaceCandidate = true
        case "OU_STAGE nurbs": status = ui("Building surfaces and STEP…")
        case "OU_STAGE nurbs_edges": status = ui("Refining the fit along source mesh edges…")
        case "OU_STAGE step_verify": status = ui("Checking the 0.25 mm tolerance and STEP…")
        case "OU_STAGE cad_verify": status = ui("Validating the solid in OCCT…")
        case "OU_STAGE done": break
        default:
            log += line + "\n"
            if log.count > 25_000 { log = String(log.suffix(20_000)) }
        }
    }

    private func finished(_ code: Int32, output: URL, mode: Mode, part: Int) async -> Bool {
        let conversion = readReport("conversion.json", in: output)
        guard code == 0 else {
            switch conversion?["error_code"] as? String {
            case "blender_missing":
                status = ui("mtbo requires Blender in the Applications folder.")
                return false
            case "planar_triangle_limit":
                status = ui("Planar STEP requires 4 to 30,000 triangles.")
                return false
            case "stl_topology_defects":
                let defects = conversion?["source_mesh_defects"] as? [String: Int] ?? [:]
                let details = [
                    ("non_manifold_edges", "non-manifold edges"),
                    ("boundary_edges", "open edges"),
                    ("inconsistent_winding_edges", "edges with inconsistent winding"),
                    ("degenerate_triangles", "degenerate triangles"),
                    ("nonfinite_triangles", "triangles with invalid coordinates")
                ].compactMap { key, label -> String? in
                    guard let count = defects[key], count > 0 else { return nil }
                    return "\(count.formatted()) \(ui(label))"
                }
                status = ui("STL defects · ") + details.joined(separator: " · ")
                return false
            case "source_topology", "quad_topology":
                status = ui("Could not preserve the closed STL topology. See the conversion log.")
                return false
            case "stl_format":
                status = ui("A valid binary STL is required.")
                return false
            case "solid_orientation":
                status = ui("Could not build a solid with positive volume.")
                return false
            case "repair_tolerance":
                status = ui("The repaired shell exceeded the tolerance.")
                return false
            case "faceted_intersections":
                status = ui("The faceted fallback contains intersecting triangles.")
                return false
            case "cad_check_failed":
                status = ui("OCCT rejected the STEP solid. See the conversion log.")
                return false
            case "step_shell":
                status = ui("The STEP shell could not be closed.")
                return false
            case "nurbs_tolerance":
                status = ui("mtbo could not verify the 0.25 mm NURBS tolerance. See the conversion log.")
                return false
            case "nurbs_regularity":
                status = ui("mtbo could not verify NURBS surface regularity. See the conversion log.")
                return false
            default:
                break
            }
            if isCheckingSurfaceCandidate {
                status = ui("The STEP surface failed validation. See the conversion log.")
            } else {
                switch mode {
                case .quadFlow:
                    status = ui("mtbo conversion or validation failed. See the conversion log.")
                case .planarFaces:
                    status = ui("Planar Faces could not build a STEP solid. See the conversion log.")
                }
            }
            return false
        }
        let result = output.appendingPathComponent("surface.step")
        guard FileManager.default.fileExists(atPath: result.path) else {
            status = ui("The STEP file could not be found.")
            return false
        }
        let metrics = readReport("surface_step_check.json", in: output)
        let cad = conversion?["cad_check"] as? [String: Any]
        let cadNote = cad?["status"] as? String == "PASS" ? ui(" · validated in OCCT") : ui(" · OCCT validation unavailable")
        var previewURL: URL?
        var detail: String?
        var cage: URL?
        if metrics?["mode"] as? String == "planar", let faces = metrics?["faces"] as? Int {
            let repaired = conversion?["internal_sheet_triangles_removed"] as? Int ?? 0
            let repairNote = repaired > 0 ? ui(" · internal sheet removed") : ""
            if let reason = conversion?["fallback_reason"] as? String,
               reason == "nurbs_tolerance" || reason == "nurbs_regularity" {
                status = ui("Faceted STEP · smooth NURBS failed validation") + cadNote
            } else {
                status = ui("Done · %@ planar STEP faces", faces.formatted()) + repairNote + cadNote
            }
            detail = "\(faces.formatted()) · planar STEP faces"
            previewURL = output.appendingPathComponent("surface-preview.obj")
        } else if let faces = metrics?["faces"] as? Int {
            let spans = metrics?["largest_sheet_spans"] as? [Int] ?? []
            let sheetNote = spans.count == 2 ? ui(" · largest sheet %ld×%ld quads", spans[0], spans[1]) : ""
            status = ui("Done · %@ surfaces", faces.formatted()) + sheetNote + cadNote
            detail = "\(faces.formatted()) · NURBS STEP faces"
            previewURL = output.appendingPathComponent("surface.obj")
            if conversion?["mode"] as? String == "fitted" {
                cage = output.appendingPathComponent("quad.obj")
                if conversion?["segmentation_seed_used"] as? Bool == true {
                    status = (status ?? "") + ui(" · CT mesh layout")
                }
            }
        } else {
            status = ui("Done · STEP ready to export") + cadNote
        }
        let wasHidden = storedHidden(part, in: .step)
        var preview: PreviewMesh.Display?
        if let url = previewURL, !isPresenting, !isHidden(part, in: .step) {
            let request = PreviewRequest(part: part, kind: .surface, url: url)
            switch await Self.readPreview(request, frame: previewFrame) {
            case .success(let display): preview = display
            case .failure(let error): markPreviewFailure(request, error: error)
            }
        }
        if isHidden(part, in: .step) { preview = nil }
        if let url = previewURL, !FileManager.default.fileExists(atPath: url.path) { previewURL = nil }
        parts[part].result = ConvertedPart(step: result, preview: preview,
            previewURL: previewURL, detail: detail, cage: cage, hidden: wasHidden)
        successfulConversions += 1
        projectDirty = true
        for i in deletions.indices {
            deletions[i].removeAll {
                if case .result(let id, _) = $0 { return id == part }
                return false
            }
        }
        deletions.removeAll(where: \.isEmpty)
        showResults()
        reloadPreviews()
        return true
    }

    private nonisolated static func makePreview(_ request: PreviewRequest, frame: PreviewMesh.Frame?)
        throws -> PreviewMesh.Display {
        let mesh = try PreviewMesh.load(request.url)
        return try mesh.makeDisplay(in: frame, part: request.part)
    }

    private nonisolated static func readPreview(_ request: PreviewRequest, frame: PreviewMesh.Frame?)
        async -> Result<PreviewMesh.Display, Error> {
        await Task.detached(priority: .userInitiated) {
            Result { try makePreview(request, frame: frame) }
        }.value
    }

    private func previewRequest(for id: Int, in side: Side) -> PreviewRequest? {
        guard parts.indices.contains(id), !isPresenting || measureSide(for: id) == side else { return nil }
        let part = parts[id]
        if side == .stl {
            guard previewFrame != nil, !isHidden(id, in: .stl), !part.sourceDeleted, part.preview == nil else { return nil }
            return PreviewRequest(part: id, kind: .source, url: part.source)
        }
        guard let result = part.result, !isHidden(id, in: .step) else { return nil }
        if result.showingCage && !isPresenting && !deviationActive {
            guard let url = result.cage, result.cagePreview == nil else { return nil }
            return PreviewRequest(part: id, kind: .cage, url: url)
        }
        guard let url = result.previewURL, result.preview == nil else { return nil }
        return PreviewRequest(part: id, kind: .surface, url: url)
    }

    private func nextPreview(for side: Side) -> PreviewRequest? {
        for id in parts.indices {
            if let request = previewRequest(for: id, in: side), !failedPreviews.contains(request) { return request }
        }
        return nil
    }

    private func measureSide(for id: Int, includingIsolation: Bool = true) -> Side? {
        guard let session = presentation, !isHidden(id, in: .stl, includingIsolation: includingIsolation) else { return nil }
        if !session.drafting {
            guard isOriginal(id), !failedPreviews.contains(PreviewRequest(part: id, kind: .source, url: parts[id].source)) else { return nil }
            return .stl
        }
        return session.choices?[id]?.first { side in
            if side == .stl {
                guard !parts[id].sourceDeleted else { return false }
                return !failedPreviews.contains(PreviewRequest(part: id, kind: .source, url: parts[id].source))
            }
            guard let url = parts[id].result?.previewURL else { return false }
            return !failedPreviews.contains(PreviewRequest(part: id, kind: .surface, url: url))
        }
    }

    private var nextPreview: PreviewRequest? {
        if isPresenting {
            for id in parts.indices {
                guard let side = measureSide(for: id) else { continue }
                if let request = previewRequest(for: id, in: side) { return request }
            }
            return nil
        }
        return nextPreview(for: .stl) ?? nextPreview(for: .step)
    }

    private func reloadPreviews() {
        guard !reloadingPreviews, nextPreview != nil else { return }
        reloadingPreviews = true
        Task { [weak self] in
            while let request = self?.nextPreview {
                let loaded = await Self.readPreview(request, frame: self?.previewFrame)
                self?.installPreview(loaded, for: request)
            }
            self?.reloadingPreviews = false
        }
    }

    private func installPreview(_ loaded: Result<PreviewMesh.Display, Error>, for request: PreviewRequest) {
        let id = request.part
        let side: Side = request.kind == .source ? .stl : .step
        // The eye may have been clicked again while the worker was reading the file.
        guard previewRequest(for: id, in: side) == request else { return }
        switch loaded {
        case .success(let display):
            switch request.kind {
            case .source: parts[id].preview = display
            case .surface: parts[id].result?.preview = display
            case .cage: parts[id].result?.cagePreview = display
            }
        case .failure(let error):
            markPreviewFailure(request, error: error)
        }
        if isPresenting { showMeasurePreview() }
        else if side == .stl { showSources() }
        else { showResults() }
    }

    private func markPreviewFailure(_ request: PreviewRequest, error: Error) {
        failedPreviews.insert(request)
        status = ui("Preview unavailable · %@", parts[request.part].name)
        log += "\n\(error.localizedDescription)\n"
    }

    private func showSources() {
        guard !isPresenting else { return }
        let displays = parts.indices.compactMap { id in
            !isOriginal(id) || isHidden(id, in: .stl) ? nil : parts[id].preview
        }
        sourcePreview = displays.isEmpty ? nil : previewFrame.map { .group(displays, in: $0) }
    }

    private func showResults() {
        guard !isPresenting else { return }
        let displays = parts.indices.compactMap { id -> PreviewMesh.Display? in
            guard let result = parts[id].result, !isHidden(id, in: .step) else { return nil }
            return result.showingCage && !isPresenting && !deviationActive ? (result.cagePreview ?? result.preview) : result.preview
        }
        if let frame = previewFrame ?? displays.first?.frame,
           parts.contains(where: { $0.result?.previewURL != nil || $0.result?.cage != nil }) {
            resultPreview = .group(displays, in: frame)
        } else {
            resultPreview = nil
        }
        if !canShowDeviation, !isPresenting { showDeviation = false }
        prepareDeviation()
    }

    private func showMeasurePreview() {
        let displays = parts.indices.compactMap { id -> PreviewMesh.Display? in
            switch measureSide(for: id) {
            case .stl: parts[id].preview
            case .step: parts[id].result?.preview
            case nil: nil
            }
        }
        if displays.isEmpty {
            if measurePreview != nil { measurePreview = nil }
            return
        }
        let current = measurePreview?.node.childNodes ?? []
        guard measurePreview?.faceCount != displays.reduce(0, { $0 + $1.faceCount }) || current.count != displays.count || !zip(current, displays).allSatisfy({ $0 === $1.node }) else { return }
        measurePreview = previewFrame.map { .group(displays, in: $0) }
    }

    func toggleResultView() {
        guard canEditBodies, let part = resultPart, let result = parts[part].result, result.cage != nil else { return }
        parts[part].result?.showingCage.toggle()
        failedPreviews = failedPreviews.filter { $0.part != part || $0.kind == .source }
        projectDirty = true
        showResults()
        reloadPreviews()
    }

    func toggleDeviation() {
        guard canShowDeviation else { return }
        if isPresenting { presentation?.deviation.toggle() } else { showDeviation.toggle() }
        if deviationActive { unavailableDeviation.removeAll() }
        showResults()
        reloadPreviews()
    }

    private var nextDeviationPart: Int? {
        parts.indices.first { id in
            guard let result = parts[id].result else { return false }
            return !isHidden(id, in: .step) && result.preview != nil && result.previewURL != nil && result.deviation == nil
                && !unavailableDeviation.contains(result.step)
        }
    }

    private func prepareDeviation() {
        guard deviationActive, !running, !measuringDeviation, nextDeviationPart != nil,
              let executable = Bundle.main.resourceURL?.appendingPathComponent("engine/build/ou-deviation") else { return }
        measuringDeviation = true
        let work = self.work
        Task {
            defer { measuringDeviation = false }
            while deviationActive, !running, let id = nextDeviationPart,
                  let step = parts[id].result?.step, let preview = parts[id].result?.previewURL {
                let source = parts[id].source
                let measured = await Task.detached(priority: .utility) {
                    Result { try DeviationSamples.calculate(using: executable, source: source, preview: preview, work: work) }
                }.value
                guard parts[id].result?.step == step, !isHidden(id, in: .step, includingIsolation: false) else { continue }
                switch measured {
                case .success(let samples): parts[id].result?.deviation = samples
                case .failure(let error):
                    unavailableDeviation.insert(step)
                    log += "\nDeviation map · \(parts[id].name) · \(error.localizedDescription)\n"
                }
            }
        }
    }

    private func readReport(_ name: String, in output: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: output.appendingPathComponent(name)) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func cancel() {
        guard canCancel else { return }
        stopping = true
        status = ui("Stopping…")
        if let process, process.isRunning { process.terminate() }
    }

    func exportSTL(selectedOnly: Bool = false) {
        guard canExportModel, !selectedOnly || canExportSelectedModel else { return }
        let paths: [URL]
        if isInCAD && !cad.bodies.isEmpty {
            paths = (selectedOnly ? selectedSolids : cad.bodies).map(\.files.mesh)
        } else {
            paths = exportParts(selectedOnly: selectedOnly).map { part in
                isPresenting && !isDrafting ? parts[part].source : parts[part].result?.previewURL ?? parts[part].source
            }
        }
        guard !paths.isEmpty else { return }
        exportMeshFiles(paths, suggestedName: selectedOnly ? selectedName : nil)
    }

    func exportMeshFiles(_ paths: [URL], suggestedName: String? = nil) {
        guard canClose, !paths.isEmpty,
              let destination = exportDestination(title: ui("Export STL"), type: stlType,
                                                  fileExtension: "stl", suggestedName: suggestedName) else { return }
        exporting = true
        status = ui("Exporting STL…")
        Task {
            let outcome = await Task.detached(priority: .utility) {
                Result { try PreviewMesh.writeSTL(paths.map { try PreviewMesh.load($0) }, to: destination) }
            }.value
            exporting = false
            switch outcome {
            case .success: status = ui("Saved · %@", destination.lastPathComponent)
            case .failure(let error):
                status = ui("Could not save the file.")
                log += "\n\(error.localizedDescription)\n"
            }
        }
    }

    private func exportParts(selectedOnly: Bool) -> [Int] {
        if isPresenting && !isDrafting { return conversionIDs(selectedOnly: selectedOnly) }
        if selectedOnly, let selectedPart { return [selectedPart] }
        return parts.indices.filter { !parts[$0].sourceDeleted || parts[$0].result != nil }
    }

    func exportSTEP(selectedOnly: Bool = false) {
        guard canExportModel, !selectedOnly || canExportSelectedModel else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        if isInCAD && !cad.bodies.isEmpty {
            guard let destination = exportDestination(title: ui("Export STEP"), type: stepType, fileExtension: "step") else { return }
            let inputs = (selectedOnly ? selectedSolids : cad.bodies).map { CADRequest.Input($0.name, $0.files.step) }
            cad.apply(.init(action: .export, inputs: inputs), export: destination)
            return
        }
        let requested = exportParts(selectedOnly: selectedOnly)
        let missing = requested.filter { parts[$0].result == nil }
        guard !requested.isEmpty,
              let destination = exportDestination(title: ui("Export STEP"), type: stepType, fileExtension: "step",
                                                  message: missing.isEmpty ? nil : ui("STL bodies will be converted to STEP before export."),
                                                  suggestedName: selectedOnly ? selectedName : nil) else { return }
        if missing.isEmpty { writeSTEP(requested, to: destination) }
        else {
            runQueue(missing, mode: mode) { success in
                if success { self.writeSTEP(requested, to: destination) }
            }
        }
    }

    private func writeSTEP(_ requested: [Int], to destination: URL) {
        guard canClose, let resources = Bundle.main.resourceURL else { return }
        let exports = requested.compactMap { part in
            parts[part].result.map { StepPart(name: parts[part].name, path: $0.step.path) }
        }
        guard exports.count == requested.count else { return }
        if exports.count == 1, let first = requested.first, parts[first].result?.externalSTEP == true {
            save(URL(fileURLWithPath: exports[0].path), to: destination)
            return
        }
        let requiresOCCT = requested.contains { parts[$0].result?.externalSTEP == true }
        let folder = work.appendingPathComponent("step-export-\(UUID().uuidString)", isDirectory: true)
        let manifest = folder.appendingPathComponent("parts.json")
        let output = folder.appendingPathComponent("export.step")
        let script = resources.appendingPathComponent("engine/tools/assemble_step.py")
        exporting = true
        status = ui("Assembling STEP…")
        Task {
            defer {
                exporting = false
                try? FileManager.default.removeItem(at: folder)
            }
            let outcome = await Task.detached(priority: .utility) {
                Result {
                    if requiresOCCT {
                        let inputs = exports.map { CADRequest.Input($0.name, URL(fileURLWithPath: $0.path)) }
                        _ = try CADWorker.run(.init(action: .exportModels, inputs: inputs), directory: folder,
                                              session: CADWorker.Session())
                    } else {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try JSONEncoder().encode(exports).write(to: manifest)
                        let process = Process()
                        let pipe = Pipe()
                        process.executableURL = CADWorker.applicationPython
                        process.arguments = ["-B", script.path, manifest.path, output.path]
                        process.standardError = pipe
                        try process.run()
                        let diagnostic = pipe.fileHandleForReading.readDataToEndOfFile()
                        process.waitUntilExit()
                        guard process.terminationStatus == 0 else {
                            throw NSError(domain: "BRSH Ruler STEP", code: Int(process.terminationStatus), userInfo: [
                                NSLocalizedDescriptionKey: String(decoding: diagnostic, as: UTF8.self)
                            ])
                        }
                    }
                }
            }.value
            switch outcome {
            case .success: save(output, to: destination)
            case .failure(let error):
                status = ui("Could not assemble the STEP file. See the conversion log.")
                log += "\n\(error.localizedDescription)\n"
            }
        }
    }

    private struct StepPart: Encodable {
        let name: String
        let path: String
    }

    func exportOBJ() {
        guard let quad, let destination = exportDestination(title: ui("Export OBJ"), type: objType,
                                                           fileExtension: "obj") else { return }
        save(quad, to: destination)
    }

    private func exportDestination(title: String, type: UTType, fileExtension: String,
                                   message: String? = nil, suggestedName: String? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        if let message { panel.message = message }
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        let base = suggestedName
            ?? projectURL?.deletingPathExtension().lastPathComponent
            ?? (sourceFiles.count > 1 ? "Assembly" : source?.deletingPathExtension().lastPathComponent ?? "Surface")
        if let projectURL { panel.directoryURL = projectURL.deletingLastPathComponent() }
        panel.nameFieldStringValue = base + "-export." + fileExtension
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func save(_ file: URL, to destination: URL) {
        do {
            try Data(contentsOf: file, options: .mappedIfSafe).write(to: destination, options: .atomic)
            status = ui("Saved · %@", destination.lastPathComponent)
        } catch {
            status = ui("Could not save the file.")
            log += "\n\(error.localizedDescription)\n"
        }
    }
}
