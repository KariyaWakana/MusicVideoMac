import AppKit
import CoreText

// A CI font is visible only to this test process. Copying it into ~/Library/Fonts
// can race font discovery on a fresh runner.
func registerTestFontIfProvided() throws {
    guard let path = ProcessInfo.processInfo.environment["MV_TEST_LEXEND_PATH"] else { return }
    let url = URL(fileURLWithPath: path)
    var error: Unmanaged<CFError>?
    guard CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) else {
        if let error { throw error.takeRetainedValue() }
        throw CocoaError(.fileReadUnknown)
    }
    guard let font = NSFont(name: "Lexend", size: 24), font.familyName == "Lexend" else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Cannot resolve Lexend from \(path)"])
    }
    print("Registered test font: \(font.fontName)")
}
