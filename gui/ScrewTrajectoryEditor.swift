import SwiftUI
import simd

private typealias EditorState<Value> = SwiftUI.State<Value>

struct ScrewTrajectoryEditor: View {
    @EditorState private var trajectory: ScrewTrajectory
    let save: (ScrewTrajectory) -> Void
    let cancel: () -> Void

    init(trajectory: ScrewTrajectory, save: @escaping (ScrewTrajectory) -> Void, cancel: @escaping () -> Void) {
        _trajectory = EditorState(wrappedValue: trajectory)
        self.save = save
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ui("Screw Trajectory")).font(.headline)
            TextField(ui("Name"), text: $trajectory.name)
            HStack {
                TextField(ui("Screw Diameter (mm)"), value: $trajectory.diameter, format: .number)
                Menu {
                    ForEach([3.5, 4.0, 4.5, 5.0, 5.5, 6.0, 6.5, 7.0, 7.5, 8.0], id: \.self) { diameter in
                        Button(ui("%@ mm", diameter.formatted(.number))) { trajectory.diameter = diameter }
                    }
                } label: { Text(ui("Diameters")) }
                    .fixedSize()
            }
            coordinates("Entry (mm)", entry: true)
            coordinates("Tip (mm)", entry: false)
            HStack {
                Text(ui("Length")).foregroundStyle(.secondary)
                Text(ui("%@ mm", trajectory.length.formatted(.number.precision(.fractionLength(2))))).monospacedDigit()
                Spacer()
                Button(ui("Reverse Direction")) {
                    let entry = trajectory.entry
                    trajectory.entry = trajectory.tip
                    trajectory.tip = entry
                }
            }
            HStack {
                Spacer()
                Button(ui("Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(ui("Save")) { save(trajectory) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!trajectory.isValid)
            }
        }
        .padding(22)
        .frame(width: 450)
    }

    private func coordinates(_ label: String, entry: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(ui(label)).font(.callout)
            HStack {
                ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { index, axis in
                    TextField(axis, value: Binding(get: {
                        (entry ? trajectory.entry : trajectory.tip).position[index]
                    }, set: { coordinate in
                        let point = entry ? trajectory.entry : trajectory.tip
                        var position = point.position
                        position[index] = coordinate
                        if entry { trajectory.entry = MeasurePoint(body: point.body, position: position) }
                        else { trajectory.tip = MeasurePoint(body: point.body, position: position) }
                    }), format: .number.precision(.fractionLength(0...4)))
                }
            }
        }
    }
}
