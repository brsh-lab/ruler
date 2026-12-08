import Foundation

enum InterfaceLanguage: String, CaseIterable {
    case english = "en"
    case russian = "ru"

    static let preference = "interfaceLanguage"
    private static let russianBundle = Bundle.main.path(forResource: "ru", ofType: "lproj")
        .flatMap(Bundle.init(path:))

    static var current: Self {
        UserDefaults.standard.string(forKey: preference).flatMap(Self.init(rawValue:)) ?? .english
    }

    var locale: Locale { Locale(identifier: self == .russian ? "ru_RU" : "en_US") }
    var label: String { self == .russian ? "Русский" : "English" }

    func text(_ key: String, arguments: [CVarArg] = []) -> String {
        let format = self == .russian ? Self.russianBundle?.localizedString(forKey: key, value: key, table: nil) ?? key : key
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }

    func planeRole(first: Bool) -> String {
        switch (self, first) {
        case (.english, true): "A"
        case (.english, false): "B"
        case (.russian, true): "А"
        case (.russian, false): "Б"
        }
    }

    func generatedName(_ name: String) -> String {
        for (prefix, title) in [("Cobb Angle ", "Angle"), ("Angle ", "Angle"), ("Free Plane ", "Free Plane"), ("Plane ", "Plane"), ("Part ", "Part")] {
            guard name.hasPrefix(prefix) else { continue }
            let suffix = String(name.dropFirst(prefix.count))
            if !suffix.isEmpty, suffix.allSatisfy(\.isNumber) { return text(title) + " " + suffix }
            if prefix == "Plane ", let letter = suffix.first, letter == "A" || letter == "B",
               suffix.count == 1 || suffix.dropFirst().hasPrefix(" · ") {
                return text(title) + " " + planeRole(first: letter == "A") + String(suffix.dropFirst())
            }
        }
        return name
    }
}

func ui(_ key: String, _ arguments: CVarArg...) -> String {
    InterfaceLanguage.current.text(key, arguments: arguments)
}
