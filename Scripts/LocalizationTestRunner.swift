import Foundation

/// Tests real compiled resources, not a parallel dictionary of mock translations.
@main
struct LocalizationTestRunner {
    static func main() throws {
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
        let catalog = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let strings = catalog["strings"] as! [String: [String: Any]]
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            guard condition else { fatalError("Localization regression: \(message)") }
            checks += 1
        }
        let filename = "雫・痕 100% \"live\".flac"
        for language in ["en", "zh-Hans", "ja", "fr"] {
            guard let bundle = Bundle(path: resources.appendingPathComponent(language + ".lproj").path) else {
                fatalError("Missing compiled bundle: \(language)")
            }
            let locale = Locale(identifier: language)
            for (key, entry) in strings where !key.isEmpty {
                let translations = entry["localizations"] as! [String: [String: Any]]
                if translations[language]?["substitutions"] == nil,
                   let unit = translations[language]?["stringUnit"] as? [String: String] {
                    check(L10n.text(key, bundle: bundle) == unit["value"], "\(language): \(key)")
                }
            }
            check(L10n.text("Unknown future key", bundle: bundle) == "Unknown future key", "Safe fallback")
            let error = L10n.format("Missing or ambiguous audio source: %@. Original tracks kept.", filename, bundle: bundle, locale: locale)
            check(error.contains(filename), "Filename must remain opaque and intact: \(language)")
            check(!error.contains("%@"), "Object interpolation: \(language)")
            let count = L10n.format("Track %lld has an invalid audio range.", Int64(4_294_967_296), bundle: bundle, locale: locale)
            check(count.filter(\.isNumber) == "4294967296", "64-bit integer: \(language): \(count)")
            let percent = L10n.format(" (%.0f%%)", 42.0, bundle: bundle, locale: locale)
            check(percent.contains("42%"), "Escaped percentage: \(language)")
            let decimal = L10n.format("%.1fx", 1.5, bundle: bundle, locale: locale)
            check(decimal.contains(language == "fr" ? "1,5" : "1.5"), "Decimal separator: \(language)")
            let report = L10n.format("%@ · %@ · %lld×%lld · %.2f fps · %.2f Mb/s\n%@ · %lld Hz · %lld ch · %.3f s",
                "MP4", "H.264", Int64(3840), Int64(2160), 30.0, 32.0, "AAC", Int64(48000), Int64(2), 123.456,
                bundle: bundle, locale: locale)
            check(report.filter(\.isNumber).contains("38402160") && report.contains("AAC"), "Mixed report arguments: \(language): \(report)")
            for n in [1, 2] {
                let duration = L10n.format("%lld tracks · %.2f seconds", Int64(n), 12.5, bundle: bundle, locale: locale)
                check(duration.contains(language == "fr" ? "12,50" : "12.50"), "Duration interpolation: \(language): \(duration)")
                let summary = L10n.format("Blank interval · %d tracks · %d:%02d · Track list hidden",
                    Int32(n), Int32(2), Int32(5), bundle: bundle, locale: locale)
                check(summary.contains("2:05"), "Clock formatting: \(language): \(summary)")
                if language == "en" {
                    check(duration.contains(n == 1 ? "1 track ·" : "2 tracks ·"), "English duration plural: \(duration)")
                    check(summary.contains(n == 1 ? "1 track ·" : "2 tracks ·"), "English plural: \(summary)")
                } else if language == "fr" {
                    check(duration.contains(n == 1 ? "1 piste ·" : "2 pistes ·"), "French duration plural: \(duration)")
                    check(summary.contains(n == 1 ? "1 piste ·" : "2 pistes ·"), "French plural: \(summary)")
                }
            }
            let permission = bundle.localizedString(forKey: "NSDesktopFolderUsageDescription", value: nil, table: "InfoPlist")
            check(permission != "NSDesktopFolderUsageDescription", "Localized permission: \(language)")
        }
        check(L10n.fieldName("unknown-provider-field") == "unknown-provider-field", "Unknown field is not invented")
        print("Localization runtime tests: \(checks) checks passed across four compiled language bundles")
    }
}
