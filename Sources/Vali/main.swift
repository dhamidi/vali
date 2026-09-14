import AppKit
import OSLog
import ValiCore

let home = FileManager.default.homeDirectoryForCurrentUser
let chromeData = home.appendingPathComponent("Library/Application Support/Google/Chrome")
let store = RequestStore(directory: home.appendingPathComponent("Library/Application Support/Vali/Pending"))
let logger = Logger(subsystem: "com.dhamidi.vali", category: "browser")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.prohibited)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        do {
            try store.enqueue(urls.map(\.absoluteString))
            guard NSWorkspace.shared.open(Browser.pickerURL) else {
                throw ValiError.message("Raycast did not open. The links remain in the pending queue.")
            }
        } catch {
            // Do not include URLs, profile names, or account details in system logs.
            logger.error("URL dispatch failed. Use the Vali command in Raycast to inspect pending links.")
        }
    }
}

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(value)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

@MainActor
func openChrome(profile: String, urls: [String]) throws {
    guard try ChromeProfile.load(from: chromeData).contains(where: { $0.id == profile }) else {
        throw ValiError.message("This Chrome profile no longer exists. Refresh the profile list.")
    }
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
        throw ValiError.message("Install Google Chrome before using Vali.")
    }
    // Run Chrome directly so profile arguments reach its process singleton, including when Chrome is running.
    // Do not use the default URL handler, which would route the link back to Vali.
    let process = Process()
    process.executableURL = app.appendingPathComponent("Contents/MacOS/Google Chrome")
    process.arguments = try Browser.arguments(profile: profile, urls: urls)
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
}

@MainActor
func setDefault() throws {
    let app = Bundle.main.bundleURL
    guard app.pathExtension == "app" else {
        throw ValiError.message("Run set-default from the installed Vali.app bundle.")
    }
    for scheme in ["http", "https"] {
        let probe = URL(string: "\(scheme)://example.com")!
        if NSWorkspace.shared.urlForApplication(toOpen: probe)?.standardizedFileURL.path == app.standardizedFileURL.path {
            continue
        }
        var result: Result<Void, Error>?
        // AppKit calls its completion on a background queue. The async API resumes on MainActor.
        Task { @MainActor in
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
                result = .success(())
            } catch {
                result = .failure(error)
            }
        }
        while result == nil {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        guard NSWorkspace.shared.urlForApplication(toOpen: probe)?.standardizedFileURL.path == app.standardizedFileURL.path else {
            throw ValiError.message("macOS did not set Vali as the default for \(scheme). Select Vali in System Settings → Desktop & Dock → Default web browser.")
        }
    }
    print("Vali is the default browser for HTTP and HTTPS.")
}

@MainActor
func runCLI(_ args: [String]) throws {
    switch args.first {
    case "snapshot" where args.count == 1:
        struct Snapshot: Encodable {
            let profiles: [ChromeProfile]
            let pending: [PendingRequest]
        }
        try printJSON(Snapshot(profiles: ChromeProfile.load(from: chromeData), pending: store.pending()))
    case "open" where args.count >= 3:
        let profile = args[1]
        if args[2] == "--request", args.count == 4, let id = UUID(uuidString: args[3]) {
            try store.deliver(id) { request in
                try openChrome(profile: profile, urls: request.urls)
            }
        } else if args[2] == "--url", args.count == 4 {
            try openChrome(profile: profile, urls: [Browser.validate(args[3])])
        } else if args[2] == "--window", args.count == 3 {
            try openChrome(profile: profile, urls: [])
        } else {
            throw ValiError.message("Use open PROFILE --request UUID, --url URL, or --window.")
        }
    case "discard" where args.count == 2:
        guard let id = UUID(uuidString: args[1]) else { throw ValiError.message("The request ID is invalid.") }
        try store.remove(id)
    case "set-default" where args.count == 1:
        try setDefault()
    case "status" where args.count == 1:
        let schemes = ["http", "https"]
        let handlers = Dictionary(uniqueKeysWithValues: schemes.map { scheme in
            (scheme, NSWorkspace.shared.urlForApplication(toOpen: URL(string: "\(scheme)://example.com")!)?.path ?? "")
        })
        try printJSON(handlers)
    default:
        throw ValiError.message("Usage: Vali snapshot | open PROFILE (--request UUID | --url URL | --window) | discard UUID | set-default | status")
    }
}

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args.first?.hasPrefix("-psn_") == true {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
} else {
    do {
        try runCLI(args)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
