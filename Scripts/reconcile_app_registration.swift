// Runs on the development host from shared scheme actions, outside the app sandbox.
// Registration changes never launch, activate, terminate, or delete an application.
import AppKit
import CoreServices
import Darwin

let bundleID = "com.musicvideo.MusicVideoMacApp"
let arguments = CommandLine.arguments
guard arguments.count == 2 || (arguments.count == 3 && arguments[2] == "--prefer-built") else {
    fputs("Usage: reconcile_app_registration.swift <built.app> [--prefer-built]\n", stderr)
    exit(1)
}

func normalized(_ url: URL) -> URL {
    if let resolved = realpath(url.path, nil) {
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }
    return url.standardizedFileURL.resolvingSymlinksInPath()
}

let built = normalized(URL(fileURLWithPath: arguments[1], isDirectory: true))
guard Bundle(url: built)?.bundleIdentifier == bundleID else {
    // A failed build or an unrelated target must not change the existing registration.
    fputs("MusicVideo registration: no matching built application; skipped.\n", stderr)
    exit(0)
}

// Concurrent builds must reconcile serially, including when no app is running.
let lockPath = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("musicvideo-launchservices.lock").path
let lock = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
guard lock >= 0, flock(lock, LOCK_EX) == 0 else {
    fputs("MusicVideo registration: unable to lock reconciliation.\n", stderr)
    exit(1)
}
defer { close(lock) }

let running = NSWorkspace.shared.runningApplications
    .filter { $0.bundleIdentifier == bundleID }
    .compactMap { $0.bundleURL }
    .map(normalized)
    .sorted { $0.path < $1.path }
let keep = arguments.count == 3 ? built : (running.first ?? built)
guard Bundle(url: keep)?.bundleIdentifier == bundleID else {
    fputs("MusicVideo registration: retained application unavailable; skipped.\n", stderr)
    exit(0)
}

var lookupError: Unmanaged<CFError>?
let lookup = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, &lookupError)
if let lookupError {
    let error = lookupError.takeRetainedValue()
    // A first build may have no visible registered application yet.
    if CFErrorGetCode(error) != Int(kLSApplicationNotFoundErr) {
        fputs("MusicVideo registration lookup failed: \(error)\n", stderr)
        exit(1)
    }
}
let registered = (lookup?.takeRetainedValue() as? [URL] ?? []).map(normalized)
let registrar = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")

@discardableResult
func register(_ arguments: [String]) throws -> Bool {
    let process = Process()
    let output = Pipe()
    process.executableURL = registrar
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    // Repeated incremental builds may have no entry left to unregister.
    if process.terminationStatus != 0, arguments.first == "-u", message.contains("-10814") {
        return false
    }
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "MusicVideoRegistration", code: Int(process.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "lsregister failed for \(arguments): \(message)"])
    }
    return true
}

do {
    // Establish the retained entry first, so a registration failure removes nothing.
    try register(["-f", keep.path])
    // Launch Services lookup can omit temporary-directory builds, even though
    // Xcode registered them. Always include this build's known output URL.
    for duplicate in Set(registered + [built]).filter({ $0 != keep }).sorted(by: { $0.path < $1.path }) {
        // Existing bundles must still belong to this app; stale URLs came from the
        // bundle-specific lookup, never from a broad filename or filesystem scan.
        if FileManager.default.fileExists(atPath: duplicate.path),
           Bundle(url: duplicate)?.bundleIdentifier != bundleID { continue }
        if try register(["-u", duplicate.path]) {
            print("MusicVideo registration: removed duplicate entry \(duplicate.path)")
        }
    }
    print("MusicVideo registration: retained \(keep.path)")
} catch {
    fputs("MusicVideo registration reconciliation failed: \(error)\n", stderr)
    exit(1)
}
