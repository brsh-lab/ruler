import SwiftUI

enum Anatomy {
    struct Group: Identifiable {
        let id: String
        let title: String
        let labels: [String]
        let aliases: [String]
        init(_ id: String, _ title: String, _ labels: [String], _ aliases: String) {
            self.id = id
            self.title = title
            self.labels = labels
            self.aliases = aliases.components(separatedBy: "|") + [title.lowercased(), id]
        }
    }

    static let groups: [Group] = [
        Group("femur", "Femurs", ["femur_left","femur_right"], "бедро|бедра|бедер|бедренные кости|бедренная кость|бедренную кость|femora"),
        Group("hip", "Pelvic bones", ["hip_left","hip_right"], "таз|кости таза|тазовые кости|тазовая кость|тазовую кость|половина таза|pelvis|hips"),
        Group("sacrum", "Sacrum", ["sacrum"], "крестец"),
        Group("c", "Cervical", (1...7).map { "vertebrae_C\($0)" }, "шейный|шейный отдел|шея"),
        Group("t", "Thoracic", (1...12).map { "vertebrae_T\($0)" }, "грудной|грудной отдел"),
        Group("l", "Lumbar", (1...5).map { "vertebrae_L\($0)" }, "поясница|поясничный|поясничный отдел"),
        Group("s1", "S1", ["vertebrae_S1"], "s1"),
        Group("ribs", "Ribs", ["left","right"].flatMap { side in (1...12).map { "rib_\(side)_\($0)" } }, "ребра|ребро|rib"),
        Group("sternum", "Sternum", ["sternum"], "грудина|грудину"),
        Group("costal_cartilages", "Costal cartilages", ["costal_cartilages"], "хрящ|хрящи|реберные хрящи|реберный хрящ|хрящи ребер|cartilage|costal cartilage"),
        Group("scapula", "Scapulae", ["scapula_left","scapula_right"], "лопатки|лопатка|лопатку"),
        Group("clavicula", "Clavicles", ["clavicula_left","clavicula_right"], "ключицы|ключица|ключицу"),
        Group("humerus", "Humeri", ["humerus_left","humerus_right"], "плечевые кости|плечевая кость|плечевую кость"),
        Group("skull", "Skull", ["skull"], "череп")
    ]
    static let labels = groups.flatMap(\.labels)
    static let spine = Set(groups.filter { ["c","t","l","sacrum"].contains($0.id) }.flatMap(\.labels))
    static func name(_ label: String) -> String {
        if label == "sacrum" { return "Sacrum" }
        return label.replacingOccurrences(of: "vertebrae_", with: "")
    }

    static func caption(_ label: String) -> String {
        let side = label.contains("_left") ? ui("Left") : ui("Right")
        if label.hasPrefix("rib_") { return side + " " + String(label.split(separator: "_").last!) }
        if label.hasSuffix("_left") || label.hasSuffix("_right") { return side }
        return name(label)
    }

    static func parse(_ text: String) -> (labels: Set<String>, unknown: [String]) {
        let value = text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: #"\s*-\s*"#, with: "-", options: .regularExpression)
            .replacingOccurrences(of: #"\s+(и|and)\s+"#, with: ",", options: .regularExpression)
        var result = Set<String>()
        var unknown = [String]()
        let levels = labels.filter { $0.hasPrefix("vertebrae_") }
        func level(_ word: String) -> Int? {
            levels.firstIndex { name($0).lowercased() == word.replacingOccurrences(of: "th", with: "t") }
        }
        for item in value.components(separatedBy: CharacterSet(charactersIn: ",;+\n")) {
            var words = item.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !words.isEmpty else { continue }
            let raw = words.joined(separator: " ")
            if ["позвоночник","позвонки","spine"].contains(raw) { result.formUnion(spine); continue }
            if let exact = labels.first(where: { $0.lowercased() == raw }) { result.insert(exact); continue }
            let range = raw.components(separatedBy: "-")
            if let a = level(range[0]), range.count <= 2,
               let b = level(range.last!), a <= b {
                result.formUnion(levels[a...b]); continue
            }
            if words.allSatisfy({ level($0) != nil }) {
                result.formUnion(words.compactMap { level($0).map { levels[$0] } }); continue
            }
            let left = ["левое","левые","левая","левую","слева","left"]
            let right = ["правое","правые","правая","правую","справа","right"]
            let sides = words.filter { left.contains($0) || right.contains($0) }
            words.removeAll { sides.contains($0) }
            let number = words.last.flatMap { Int($0) }
            if number != nil { words.removeLast() }
            let key = words.joined(separator: " ")
            guard sides.count <= 1, let group = groups.first(where: { $0.aliases.contains(key) }),
                  number == nil || group.id == "ribs" else { unknown.append(raw); continue }
            let matches = group.labels.filter { label in
                if let side = sides.first, !label.contains(left.contains(side) ? "_left" : "_right") { return false }
                if let n = number, !label.hasSuffix("_\(n)") { return false }
                return true
            }
            if matches.isEmpty { unknown.append(raw) }
            result.formUnion(matches)
        }
        return (result, unknown)
    }
}

struct SegmentationPicker: View {
    @Binding var prepareSTEP: Bool
    @Binding var selection: Set<String>
    let start: (Set<String>) -> Void
    @Environment(\.dismiss) private var dismiss
    @WorkspaceState private var query = ""
    @WorkspaceState private var expanded = Set<String>()
    private var parsed: (labels: Set<String>, unknown: [String]) { Anatomy.parse(query) }
    private var typing: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var chosen: Set<String> { typing ? parsed.labels : selection }

    private func change(_ labels: [String], _ state: Bool) {
        var next = chosen
        if state { next.formUnion(labels) } else { next.subtract(labels) }
        selection = next
        query = ""
    }

    private func row(_ group: Anatomy.Group) -> some View {
        let count = chosen.intersection(group.labels).count
        let all = count == group.labels.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    change(group.labels, !all)
                } label: {
                    Label(ui(group.title), systemImage: all ? "checkmark.square.fill" : count == 0 ? "square" : "minus.square.fill")
                        .foregroundStyle(count > 0 ? Color.accentColor : Color.primary)
                }.buttonStyle(.plain)
                Spacer()
                if group.labels.count > 1 {
                    Button {
                        if !expanded.insert(group.id).inserted { expanded.remove(group.id) }
                    } label: {
                        HStack {
                            Text("\(count) / \(group.labels.count)").monospacedDigit()
                            Image(systemName: expanded.contains(group.id) ? "chevron.up" : "chevron.down")
                        }.font(.caption)
                    }.buttonStyle(.plain)
                }
            }
            if group.labels.count > 1 && (expanded.contains(group.id) || (count > 0 && !all)) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))], alignment: .leading) {
                    ForEach(group.labels, id: \.self) { label in
                        Toggle(Anatomy.caption(label), isOn: Binding(get: { chosen.contains(label) },
                            set: { change([label], $0) })).toggleStyle(.checkbox).font(.caption)
                    }
                }.padding(.leading, 20)
            }
        }.padding(.vertical, 4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(ui("What should be segmented?")).font(.title2.bold())
                Spacer()
                Button(ui("Clear")) { query = ""; selection = [] }
            }
            TextField(ui("Femurs and pelvis, L2-L5, left rib 4"), text: $query)
                .textFieldStyle(.roundedBorder)
            if !parsed.unknown.isEmpty {
                Text(ui("Unrecognized · %@", parsed.unknown.joined(separator: ", "))).foregroundStyle(.orange).lineLimit(2)
            } else {
                Text(ui("Typing replaces the selection. Check the highlighted structures below.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(ui("Spine")) { query = ""; selection = Anatomy.spine }
                Button(ui("Pelvis + femurs")) { query = ""; selection = Anatomy.parse("hip,femur,sacrum").labels }
                Button(ui("Thoracic cage")) { query = ""; selection = Anatomy.parse("ribs,sternum,costal_cartilages").labels }
            }.controlSize(.small)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Anatomy.groups) { group in row(group) }
                }.padding(.trailing, 10)
            }.frame(height: 298)
            Text(ui("Only costal cartilages are supported. Joint cartilage is unavailable."))
                .font(.caption).foregroundStyle(.secondary)
            Toggle(ui("Prepare for STEP"), isOn: $prepareSTEP)
                .help(ui("Build a lighter layout mesh. Fit STEP to the original surface."))
            Divider()
            HStack {
                Text(ui("Selected · %ld", chosen.count)).monospacedDigit()
                Spacer()
                Button(ui("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(ui("Start segmentation")) {
                    let targets = chosen
                    selection = targets
                    dismiss()
                    start(targets)
                }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty || !parsed.unknown.isEmpty)
            }
        }.padding(20).frame(width: 520)
    }
}
