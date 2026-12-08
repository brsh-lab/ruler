import AppKit
import SwiftUI

enum NavigationStyle: String, CaseIterable, Identifiable {
    case blender, mtbo

    static let preference = "navigationStyle"
    static let trackpadPreference = "trackpadNavigation"

    static var current: Self {
        UserDefaults.standard.string(forKey: preference).flatMap(Self.init(rawValue:)) ?? .blender
    }
    static var trackpadEnabled: Bool {
        UserDefaults.standard.object(forKey: trackpadPreference) as? Bool ?? true
    }
    static func usesTrackpadNavigation(_ event: NSEvent) -> Bool {
        trackpadEnabled && event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
    }

    var id: Self { self }
    var title: String { self == .blender ? ui("Blender") : ui("BRSH Ruler Classic") }
    var mouseHint: String {
        switch self {
        case .blender: ui("Middle drag to orbit   •   Shift + middle drag to pan   •   Wheel to zoom")
        case .mtbo: ui("Right drag to orbit   •   Middle drag to pan   •   Scroll to zoom")
        }
    }
}

enum AppShortcut: String, CaseIterable, Identifiable {
    case isolate, fit, planeAngle, rotatePlane, movePlane, pencil, randomizeColor

    var id: Self { self }
    var preference: String { "shortcut." + rawValue }

    var title: String {
        switch self {
        case .isolate: ui("Toggle Isolation")
        case .fit: ui("Fit All")
        case .planeAngle: ui("Plane Angle")
        case .rotatePlane: ui("Rotate Plane")
        case .movePlane: ui("Move Plane")
        case .pencil: ui("Pencil")
        case .randomizeColor: ui("Randomize Body Colors")
        }
    }

    var defaultKey: String {
        switch self {
        case .isolate: "/"
        case .fit: "f"
        case .planeAngle: "c"
        case .rotatePlane: "r"
        case .movePlane: "g"
        case .pencil: "p"
        case .randomizeColor: "y"
        }
    }

    static let availableKeys = "abcdefhijklmnopqrstuvw".map(String.init)
    private static let physicalKeys: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 31: "o", 32: "u",
        34: "i", 35: "p", 37: "l", 38: "j", 40: "k", 44: "/", 45: "n", 46: "m"
    ]

    var key: String {
        if self == .isolate || self == .randomizeColor || self == .movePlane { return defaultKey }
        let stored = UserDefaults.standard.string(forKey: preference)
        return stored.flatMap { Self.availableKeys.contains($0) ? $0 : nil } ?? defaultKey
    }

    var hint: String { ui("%@ (%@)", title, key.uppercased()) }

    func matches(_ event: NSEvent, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        Self.matches(key, event: event, modifiers: modifiers)
    }

    static func matches(_ key: String, event: NSEvent, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == modifiers else { return false }
        let character = event.charactersIgnoringModifiers?.lowercased()
        if let character, Self.availableKeys.contains(character) || ["/", "y", "g"].contains(character) { return character == key }
        return Self.physicalKeys[event.keyCode] == key
    }
}

private typealias SettingsState<Value> = SwiftUI.State<Value>

struct RulerSettings: View {
    @AppStorage(InterfaceLanguage.preference) private var language = InterfaceLanguage.english
    @AppStorage(NavigationStyle.preference) private var navigation = NavigationStyle.blender
    @AppStorage(NavigationStyle.trackpadPreference) private var trackpad = true
    @SettingsState private var bindings: [AppShortcut: String] = Dictionary(
        uniqueKeysWithValues: AppShortcut.allCases.map { ($0, $0.key) }
    )

    var body: some View {
        Form {
            Section(ui("General")) {
                Picker(ui("Interface Language"), selection: $language) {
                    ForEach(InterfaceLanguage.allCases, id: \.rawValue) { Text($0.label).tag($0) }
                }
            }
            Section(ui("Navigation")) {
                Picker(ui("Mouse Controls"), selection: $navigation) {
                    ForEach(NavigationStyle.allCases) { Text($0.title).tag($0) }
                }
                Text(navigation.mouseHint).foregroundStyle(.secondary)
                Toggle(ui("Use Trackpad Gestures"), isOn: $trackpad)
                if trackpad {
                    Text(ui("Two fingers to orbit · Shift + two fingers to pan · Pinch to zoom"))
                        .foregroundStyle(.secondary)
                    Text(ui("Drawing · Two fingers to pan · Pinch to zoom"))
                        .foregroundStyle(.secondary)
                }
            }
            Section(ui("Keyboard Shortcuts")) {
                ForEach(AppShortcut.allCases.filter { $0 != .isolate && $0 != .randomizeColor && $0 != .movePlane }) { shortcut in
                    Picker(shortcut.title, selection: Binding(
                        get: { bindings[shortcut] ?? shortcut.defaultKey },
                        set: { set($0, for: shortcut) }
                    )) {
                        ForEach(AppShortcut.availableKeys, id: \.self) { key in
                            Text(key.uppercased()).tag(key)
                                .disabled((shortcut != .fit && key == "f") || bindings.contains { $0.key != shortcut && $0.value == key })
                        }
                    }
                }
                Button(ui("Reset Shortcuts")) {
                    for shortcut in AppShortcut.allCases {
                        UserDefaults.standard.removeObject(forKey: shortcut.preference)
                        bindings[shortcut] = shortcut.defaultKey
                    }
                }
            }
            Section(ui("Standard Controls")) {
                LabeledContent(ui("Open / Save / Undo"), value: "⌘O / ⌘S / ⌘Z")
                LabeledContent(ui("Cancel / Delete / Views"), value: "Esc / ⌫ / 1–6")
                LabeledContent(ui("Toggle Isolation"), value: "/")
                LabeledContent(ui("Measure Commands"), value: "F")
                LabeledContent(ui("Randomize Body Colors"), value: "Y")
                LabeledContent(ui("Move Plane"), value: "G")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 565)
        .environment(\.locale, language.locale)
        .navigationTitle(ui("Settings"))
    }

    private func set(_ key: String, for shortcut: AppShortcut) {
        guard !bindings.contains(where: { $0.key != shortcut && $0.value == key }) else { return }
        bindings[shortcut] = key
        UserDefaults.standard.set(key, forKey: shortcut.preference)
    }
}
