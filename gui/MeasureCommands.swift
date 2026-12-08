import SwiftUI

enum MeasureCommand: String, CaseIterable, Identifiable {
    case select = "Select"
    case surfacePlane = "Plane on Surface"
    case freePlane = "Free Plane"
    case planeAngle = "Plane Angle"
    case paintPlane = "Paint Surface"
    case tiltedPlane = "New Tilted Plane…"
    case lineAngle = "Line Angle"
    case sectionLine = "Section Line"
    case threePointAngle = "Angle from Three Points"
    case distance = "Distance"
    case polyline = "Polyline Length"
    case sectionPolyline = "Section Polyline"
    case axis = "Axis by Two Points"
    case screw = "Plan Screw"
    case pointPlane = "Point to Plane"
    case circle = "Section Circle"
    case sphere = "Sphere from Four Points"
    case sphereFit = "Fit Sphere to Points"
    case sphereFromCircle = "Sphere from Circle"
    case sphereCenters = "Sphere Center Distance"
    case profile = "Peak Section Offset"
    case sectionPlane = "Section Through Plane"
    case sectionBody = "Section Through Body"
    case adjustCut = "Adjust Section"
    case flipCut = "Flip Cut Side"
    case lookAlongCut = "Look Along Section"
    case fullModel = "Show Full Model"
    case isolate = "Toggle Isolation"
    case fit = "Fit All"
    case rotate = "Rotate Plane"
    case move = "Move Plane"
    case randomizeColor = "Randomize Body Colors"

    var id: Self { self }

    private var aliases: String {
        switch self {
        case .sectionPolyline: "contour chord sagitta L C h ломаная контур хорда прогиб"
        case .adjustCut: "slice depth tilt offset срез толщина регулировка глубина наклон"
        case .profile: "deformation curve maximum apex peak profile left right пик деформация максимум вершина профиль стороны"
        case .sphereFromCircle, .sphere, .sphereFit: "ball radius method of spheres шар радиус метод сфер сфера сферы сферу"
        case .pointPlane: "signed offset perpendicular отклонение перпендикуляр смещение"
        case .axis: "line baseline линия отрезок ось"
        case .screw: "trajectory винт траектория направляющая втулка"
        case .planeAngle: "cobb кобб"
        default: ""
        }
    }

    static func search(_ raw: String) -> [Self] {
        let terms = raw.lowercased().split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return allCases }
        return allCases.filter { command in
            let text = [command.rawValue, InterfaceLanguage.russian.text(command.rawValue), command.aliases]
                .joined(separator: " ").lowercased()
            return terms.allSatisfy { text.contains($0) }
        }
    }
}

struct MeasureCommandPalette: View {
    @Binding var query: String
    let matches: [MeasureCommand]
    let selected: Int
    let availability: (MeasureCommand) -> Bool
    let run: (MeasureCommand) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(ui("Search Measure Commands"), text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                Text("Esc").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(10)
            Divider()
            if matches.isEmpty {
                Text(ui("No matching commands")).font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(matches.enumerated()), id: \.element) { index, command in
                                Button { run(command) } label: {
                                    HStack {
                                        Text(ui(command.rawValue))
                                        Spacer()
                                        if index == selected { Text("↵").foregroundStyle(.secondary) }
                                    }
                                    .opacity(availability(command) ? 1 : 0.46)
                                    .padding(.horizontal, 9).frame(height: 26)
                                    .contentShape(Rectangle())
                                    .background(index == selected ? Color.accentColor.opacity(0.22) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .id(command)
                            }
                        }
                        .padding(5)
                    }
                    .frame(height: min(228, CGFloat(matches.count) * 27 + 10))
                    .onChange(of: selected) { _, index in
                        if matches.indices.contains(index) { reader.scrollTo(matches[index]) }
                    }
                }
            }
        }
        .frame(maxWidth: 350)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .task { focused = true }
    }
}
