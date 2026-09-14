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
