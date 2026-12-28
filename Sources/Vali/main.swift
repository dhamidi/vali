import AppKit
import AuthenticationServices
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
        // Route callbacks first. Then queue the web links. Drop other URLs, so one bad URL does not reject the batch.
        let web = urls.filter { !authSessions.complete(with: $0) }.compactMap { url -> String? in
            let value = url.absoluteString
            return (try? Browser.validate(value)) == nil ? nil : value
        }
        guard !web.isEmpty else { return }
        do {
            try store.enqueue(web)
            try openPicker()
        } catch {
            // Do not include URLs, profile names, or account details in system logs.
            logger.error("URL dispatch failed. Use the Vali command in Raycast to inspect pending links.")
        }
    }
}

@MainActor
func openPicker() throws {
    guard NSWorkspace.shared.open(Browser.pickerURL) else {
        throw ValiError.message("Raycast did not open. The links remain in the pending queue.")
    }
}

/// Holds a request while its work moves to the main actor. AuthenticationServices owns the object.
struct SessionRequest: @unchecked Sendable {
    let request: ASWebAuthenticationSessionRequest
}

/// Receives sessions from AuthenticationServices. It moves all work to the main actor, in order.
final class SessionHandler: NSObject, ASWebAuthenticationSessionWebBrowserSessionHandling {
    func begin(_ request: ASWebAuthenticationSessionRequest!) {
        guard let request else { return }
        let box = SessionRequest(request: request)
        DispatchQueue.main.async { MainActor.assumeIsolated { authSessions.begin(box.request) } }
    }

    func cancel(_ request: ASWebAuthenticationSessionRequest!) {
        guard let request else { return }
        let box = SessionRequest(request: request)
        DispatchQueue.main.async { MainActor.assumeIsolated { authSessions.cancel(box.request) } }
    }
}

/// Runs web authentication sessions in Chrome. Vali holds each session's callback scheme while it runs,
/// so Chrome sends the callback back to Vali.
@MainActor
final class AuthSessions {
    private var table: AuthSessionTable
    private var requests: [UUID: ASWebAuthenticationSessionRequest] = [:]
    private let journal: SessionJournal
    private let app: URL
    private var recovery: Task<Void, Never>?

    init(journal: SessionJournal, app: URL) {
        self.journal = journal
        self.app = app
        table = AuthSessionTable(ownPath: app.path)
    }

    /// Gives back the schemes that a crashed instance held. New sessions wait until this ends.
    func recover() {
        let entries: [JournalEntry]
        do {
            entries = try journal.read()
        } catch {
            logger.error("Vali could not read its session file. It deletes the file.")
            entries = []
        }
        let restores = AuthSessionTable.recovery(from: entries, ownPath: app.path)
        do { try journal.clear() } catch { logger.error("Vali could not delete its session file.") }
        guard !restores.isEmpty else { return }
        recovery = Task { @MainActor in
            for restore in restores { await give(restore) }
        }
    }

    func begin(_ request: ASWebAuthenticationSessionRequest) {
        let id = request.uuid
        let url: String
        let claim: AuthSessionTable.Claim
        do {
            url = try Browser.validate(request.url.absoluteString)
            let scheme = try AuthSessionTable.callbackScheme(callbackScheme(of: request))
            claim = try table.claim(id: id, scheme: scheme, currentHandler: currentHandler(scheme))
        } catch {
            logger.error("Vali rejected a web authentication session. It supports only HTTP or HTTPS pages with a custom-scheme callback.")
            request.cancelWithError(cancelled)
            return
        }
        requests[id] = request
        if let displaced = claim.displaced {
            logger.notice("A new web authentication session replaced an older session for the same callback.")
            removePending(displaced)
            requests.removeValue(forKey: displaced.id)?.cancelWithError(cancelled)
        }
        do {
            // Save the handler before Vali takes the scheme, so a crash cannot lose it.
            try journal.write(table.journal)
        } catch {
            logger.error("Vali could not save its session file. It cancels the session.")
            fail(id)
            return
        }
        Task { @MainActor in
            await recovery?.value
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: claim.session.scheme)
            } catch {
                logger.error("macOS did not let Vali take the callback scheme. Vali cancels the session.")
                fail(id)
                return
            }
            // The session can end while macOS changes the handler.
            guard table.session(id) != nil else { return }
            do {
                let pending = try store.enqueue([url])
                table.attach(pendingID: pending.id, to: id)
                try openPicker()
            } catch {
                logger.error("Vali could not open the profile picker. Use the Vali command in Raycast to open the pending sign-in.")
            }
        }
    }

    func cancel(_ request: ASWebAuthenticationSessionRequest) {
        end(request.uuid)
        // Confirm the cancel. AuthenticationServices sends the next session only after this one ends.
        request.cancelWithError(cancelled)
    }

    /// Completes the live session that matches a callback URL. Returns false when no session matches.
    func complete(with url: URL) -> Bool {
        guard let session = table.sessions.first(where: { matches($0, url) }),
              let request = requests[session.id] else {
            // A stray callback for a scheme that Vali kept has no live session. The caller drops it with other non-web URLs.
            return false
        }
        request.complete(withCallbackURL: url)
        end(session.id)
        return true
    }

    private func matches(_ session: AuthSession, _ url: URL) -> Bool {
        if #available(macOS 14.4, *), let callback = requests[session.id]?.callback {
            return callback.matchesURL(url)
        }
        return AuthSessionTable.matches(scheme: session.scheme, url)
    }

    private func fail(_ id: UUID) {
        let request = requests[id]
        end(id)
        request?.cancelWithError(cancelled)
    }

    private func end(_ id: UUID) {
        requests.removeValue(forKey: id)
        guard let (session, restore) = table.release(id) else { return }
        removePending(session)
        do { try journal.write(table.journal) } catch { logger.error("Vali could not update its session file.") }
        if let restore {
            Task { @MainActor in await give(restore) }
        }
    }

    private func removePending(_ session: AuthSession) {
        // Raycast can deliver or discard the request first. A missing file is not an error.
        guard let pending = session.pendingID else { return }
        try? store.remove(pending)
    }

    private func give(_ restore: SchemeRestore) async {
        // A new session can take the scheme again before this runs. Keep it for that session.
        guard table.sessions.allSatisfy({ $0.scheme != restore.scheme }) else { return }
        do {
            try await NSWorkspace.shared.setDefaultApplication(
                at: URL(fileURLWithPath: restore.handler), toOpenURLsWithScheme: restore.scheme
            )
        } catch {
            logger.error("Vali could not give a callback scheme back to its previous app.")
        }
    }

    private func currentHandler(_ scheme: String) -> String? {
        URL(string: "\(scheme)://").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0)?.path }
    }

    private var cancelled: Error {
        NSError(domain: ASWebAuthenticationSessionErrorDomain, code: ASWebAuthenticationSessionError.canceledLogin.rawValue)
    }
}

/// Reads the deprecated property through a protocol, so the call site has no deprecation warning.
/// AuthenticationServices still sets it for custom-scheme sessions.
private protocol LegacyCallbackScheme {
    var callbackURLScheme: String? { get }
}
extension ASWebAuthenticationSessionRequest: LegacyCallbackScheme {}

private func callbackScheme(of request: ASWebAuthenticationSessionRequest) -> String? {
    (request as LegacyCallbackScheme).callbackURLScheme
}

let authSessions = AuthSessions(
    journal: SessionJournal(file: home.appendingPathComponent("Library/Application Support/Vali/Sessions.json")),
    app: Bundle.main.bundleURL
)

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
    // AuthenticationServices can launch Vali for a session. Set the handler before the run loop starts.
    authSessions.recover()
    let sessionHandler = SessionHandler()
    ASWebAuthenticationSessionWebBrowserSessionManager.shared.sessionHandler = sessionHandler
    app.delegate = delegate
    app.run()
    withExtendedLifetime((delegate, sessionHandler)) {}
} else {
    do {
        try runCLI(args)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
