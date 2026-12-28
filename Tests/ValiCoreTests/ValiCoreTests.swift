import Foundation
import Testing
@testable import ValiCore

private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

@Test func discoversNamedProfilesAndExcludesStaleOrTemporaryEntries() throws {
    try withDirectory { directory in
        let state = #"""
        {"profile":{"info_cache":{
          "Default":{"name":"Work","user_name":"work@example.com"},
          "Profile 2":{"name":"Personal"},
          "Profile 3":{"name":"Work","user_name":"other@example.com"},
          "Profile 4":{"name":"Deleted"},
          "Guest Profile":{"name":"Guest","is_ephemeral":true},
          "Hidden":{"name":"Hidden","is_omitted_from_profile_list":true},
          "Empty":{"name":""},
          "../escape":{"name":"Unsafe"}
        }}}
        """#
        for id in ["Default", "Profile 2", "Profile 3", "Guest Profile", "Hidden", "Empty"] {
            try FileManager.default.createDirectory(at: directory.appendingPathComponent(id), withIntermediateDirectories: true)
        }
        try Data(state.utf8).write(to: directory.appendingPathComponent("Local State"))
        let profiles = try ChromeProfile.load(from: directory)
        #expect(profiles.map(\.id) == ["Empty", "Profile 2", "Default", "Profile 3"])
        #expect(profiles.map(\.name) == ["Empty", "Personal", "Work", "Work"])
        #expect(profiles.map(\.email) == ["", "", "work@example.com", "other@example.com"])
    }
}

@Test func malformedLocalStateIsAnError() throws {
    try withDirectory { directory in
        try Data("{}".utf8).write(to: directory.appendingPathComponent("Local State"))
        #expect(throws: (any Error).self) { try ChromeProfile.load(from: directory) }
    }
}

@Test func preservesURLBytesAndSeparatesChromeArguments() throws {
    let urls = ["https://example.com/a%2Fb?q=a+b&next=%23hello#fragment", "http://example.org/it's?q=$(touch%20/tmp/nope)"]
    #expect(try Browser.arguments(profile: "Profile 2", urls: urls) == [
        "--profile-directory=Profile 2", "--", urls[0], urls[1],
    ])
    #expect(try Browser.arguments(profile: "Default", urls: []) == ["--profile-directory=Default", "--new-window"])
}

@Test(arguments: ["--incognito", "javascript:alert(1)", "file:///tmp/test", "chrome://settings", "https:///", "example.com", "https://example.com/\nnext"])
func rejectsNonWebURLs(value: String) {
    #expect(throws: (any Error).self) { try Browser.validate(value) }
}

@Test(arguments: ["", ".", "..", "../Default", "/tmp/profile", "Default\0"])
func rejectsUnsafeProfileDirectories(value: String) {
    #expect(throws: (any Error).self) { try Browser.arguments(profile: value, urls: []) }
}

@Test func queueSurvivesReloadAndRemovesOnlySelectedRequest() throws {
    try withDirectory { directory in
        let store = RequestStore(directory: directory.appendingPathComponent("Pending"))
        #expect(try store.pending().isEmpty)
        let first = try store.enqueue(["https://one.example/a", "http://two.example/b?x=1&y=2"])
        let second = try store.enqueue(["https://three.example/#fragment"])
        let reloaded = RequestStore(directory: store.directory)
        #expect(try reloaded.pending() == [first, second])
        #expect(try reloaded.read(first.id).urls == ["https://one.example/a", "http://two.example/b?x=1&y=2"])
        try reloaded.remove(first.id)
        #expect(try store.pending() == [second])
        #expect(throws: (any Error).self) { try store.read(first.id) }
        let permissions = try FileManager.default.attributesOfItem(atPath: store.directory.path)
        #expect((permissions[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let file = store.directory.appendingPathComponent(second.id.uuidString + ".json")
        let filePermissions = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((filePermissions[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}

@Test func invalidBatchWritesNothing() throws {
    try withDirectory { directory in
        let store = RequestStore(directory: directory)
        #expect(throws: (any Error).self) { try store.enqueue(["https://example.com", "file:///tmp/test"]) }
        #expect(throws: (any Error).self) { try store.enqueue([]) }
        let pending = try store.pending()
        #expect(pending.isEmpty)
    }
}

@Test func concurrentArrivalsDoNotOverwriteEachOther() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = RequestStore(directory: directory)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for index in 0..<30 {
            group.addTask { try store.enqueue(["https://example.com/\(index)"]) }
        }
        try await group.waitForAll()
    }
    let pending = try store.pending()
    #expect(pending.count == 30)
    #expect(Set(pending.flatMap(\.urls)) == Set((0..<30).map { "https://example.com/\($0)" }))
}

@Test func failedDeliveryRetainsRequestAndSuccessfulDeliveryCannotRepeat() throws {
    try withDirectory { directory in
        let store = RequestStore(directory: directory)
        let request = try store.enqueue(["https://example.com/retry"])
        #expect(throws: (any Error).self) {
            try store.deliver(request.id) { _ in throw ValiError.message("Launch failed") }
        }
        #expect(try store.read(request.id) == request)
        var delivered: [String] = []
        try store.deliver(request.id) { delivered = $0.urls }
        #expect(delivered == ["https://example.com/retry"])
        #expect(try store.pending().isEmpty)
        #expect(throws: (any Error).self) {
            try store.deliver(request.id) { _ in Issue.record("The same request launched twice.") }
        }
    }
}

@Test func concurrentSelectionsDeliverOnlyOnce() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = RequestStore(directory: directory)
    let request = try store.enqueue(["https://example.com/once"])
    let launches = await withTaskGroup(of: Int.self, returning: Int.self) { group in
        for _ in 0..<20 {
            group.addTask {
                do {
                    try store.deliver(request.id) { _ in Thread.sleep(forTimeInterval: 0.01) }
                    return 1
                } catch {
                    return 0
                }
            }
        }
        var count = 0
        for await result in group { count += result }
        return count
    }
    #expect(launches == 1)
    #expect(try store.pending().isEmpty)
}

private let vali = "/Users/me/Applications/Vali.app"
private let terminal = "/Applications/Terminal.app"

@Test func claimSavesPreviousHandlerAndReleaseGivesItBack() throws {
    var table = AuthSessionTable(ownPath: vali)
    let id = UUID()
    let claim = try table.claim(id: id, scheme: "Com.Example.ValiTest", currentHandler: terminal)
    #expect(claim.displaced == nil)
    #expect(claim.session.scheme == "com.example.valitest")
    #expect(claim.session.previousHandler == terminal)
    let pending = UUID()
    table.attach(pendingID: pending, to: id)
    #expect(table.journal == [JournalEntry(scheme: "com.example.valitest", previousHandler: terminal)])
    let released = table.release(id)
    #expect(released?.session.pendingID == pending)
    #expect(released?.restore == SchemeRestore(scheme: "com.example.valitest", handler: terminal))
    #expect(table.sessions.isEmpty)
    let again = table.release(id)
    #expect(again == nil)
}

@Test func schemeWithoutOtherHandlerStaysWithVali() throws {
    var table = AuthSessionTable(ownPath: vali)
    let none = UUID(), own = UUID()
    _ = try table.claim(id: none, scheme: "a.example", currentHandler: nil)
    // Vali kept this scheme after an earlier session. Vali is not a handler to give back.
    _ = try table.claim(id: own, scheme: "b.example", currentHandler: vali + "/")
    let first = table.release(none), second = table.release(own)
    #expect(first != nil && first?.restore == nil)
    #expect(second != nil && second?.restore == nil)
}

@Test func callbacksMatchByCaseInsensitiveScheme() throws {
    var table = AuthSessionTable(ownPath: vali)
    let id = UUID()
    _ = try table.claim(id: id, scheme: "com.ampcode.amp.macos.auth", currentHandler: nil)
    #expect(table.session(matching: URL(string: "COM.AMPCODE.AMP.MACOS.AUTH://callback?code=1")!)?.id == id)
    #expect(table.session(matching: URL(string: "com.ampcode.amp.macos.auth:done")!)?.id == id)
    #expect(table.session(matching: URL(string: "https://example.com/callback")!) == nil)
    #expect(table.session(matching: URL(string: "com.other.app://callback")!) == nil)
    table.release(id)
    // A stray callback after the session ends has no match.
    #expect(table.session(matching: URL(string: "com.ampcode.amp.macos.auth://late")!) == nil)
}

@Test(arguments: [nil, "", "http", "HTTPS", "https", "1abc", "bad scheme", "a/b", "ä.example", "a:b"] as [String?])
func rejectsWebAndInvalidCallbackSchemes(value: String?) {
    var table = AuthSessionTable(ownPath: vali)
    #expect(throws: (any Error).self) { try AuthSessionTable.callbackScheme(value) }
    let claimed = try? table.claim(id: UUID(), scheme: value, currentHandler: terminal)
    #expect(claimed == nil)
    #expect(table.sessions.isEmpty)
}

@Test func newSessionDisplacesOlderSessionAndKeepsOriginalHandler() throws {
    var table = AuthSessionTable(ownPath: vali)
    let older = UUID(), newer = UUID(), other = UUID()
    _ = try table.claim(id: older, scheme: "com.example.valitest", currentHandler: terminal)
    _ = try table.claim(id: other, scheme: "com.example.other", currentHandler: nil)
    // Vali holds the scheme now, so the current handler is Vali.
    let claim = try table.claim(id: newer, scheme: "COM.example.valitest", currentHandler: vali)
    #expect(claim.displaced?.id == older)
    #expect(claim.session.previousHandler == terminal)
    #expect(table.session(older) == nil)
    #expect(table.sessions.map(\.id) == [other, newer])
    let olderRelease = table.release(older), newerRelease = table.release(newer)
    #expect(olderRelease == nil)
    #expect(newerRelease?.restore == SchemeRestore(scheme: "com.example.valitest", handler: terminal))
    // The same session cannot claim a second scheme.
    let duplicate = try? table.claim(id: other, scheme: "com.example.third", currentHandler: nil)
    #expect(duplicate == nil)
}

@Test func journalRecoveryGivesBackSavedHandlersOnly() throws {
    try withDirectory { directory in
        let journal = SessionJournal(file: directory.appendingPathComponent("Vali/Sessions.json"))
        #expect(try journal.read().isEmpty)
        let entries = [
            JournalEntry(scheme: "com.example.valitest", previousHandler: terminal),
            JournalEntry(scheme: "com.example.none", previousHandler: nil),
            JournalEntry(scheme: "com.example.self", previousHandler: vali),
            JournalEntry(scheme: "https", previousHandler: terminal),
            JournalEntry(scheme: "COM.example.valitest", previousHandler: "/Applications/Other.app"),
        ]
        try journal.write(entries)
        let attributes = try FileManager.default.attributesOfItem(atPath: journal.file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let text = try String(contentsOf: journal.file, encoding: .utf8)
        #expect(!text.contains("://"))
        #expect(try journal.read() == entries)
        #expect(AuthSessionTable.recovery(from: entries, ownPath: vali) == [
            SchemeRestore(scheme: "com.example.valitest", handler: terminal),
        ])
        try journal.write([])
        #expect(!FileManager.default.fileExists(atPath: journal.file.path))
        try journal.clear()
    }
}
