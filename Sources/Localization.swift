import Foundation

/// An app-only preference. Never change AppleLanguages or the system locale.
enum AppLanguage: String, CaseIterable {
    case system, en, ru

    private static let russian = Bundle.main.url(forResource: "ru", withExtension: "lproj").flatMap(Bundle.init(url:))
    private static let systemRussian = Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true

    var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        case .en: return Locale(identifier: "en_US")
        case .ru: return Locale(identifier: "ru_RU")
        }
    }

    func text(_ key: String) -> String {
        guard self == .ru || (self == .system && Self.systemRussian) else { return key }
        return Self.russian?.localizedString(forKey: key, value: key, table: nil) ?? key
    }
}

func L(_ key: String) -> String { Settings.shared.language.text(key) }
