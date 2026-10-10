import Foundation

/// Runtime UI copy (errors, progress, AppKit panels, notifications).
/// SwiftUI literal labels continue to use the same Localizable catalog directly.
/// Never pass user metadata, persisted enum values or arbitrary filenames as keys.
enum L10n {
    static func text(_ key: String, bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func format(_ key: String, _ arguments: CVarArg...,
                       bundle: Bundle = .main, locale: Locale = .current) -> String {
        String(format: text(key, bundle: bundle), locale: locale, arguments: arguments)
    }

    /// Storage/source identifiers remain stable; only their UI labels are localized.
    static func fieldName(_ identifier: String) -> String {
        switch identifier {
        case "title": return text("Title")
        case "artist": return text("Artist")
        case "year": return text("Year")
        case "genre": return text("Genre")
        case "cover": return text("Cover")
        default: return identifier
        }
    }
}
