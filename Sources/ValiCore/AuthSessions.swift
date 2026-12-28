import Foundation

/// One web authentication session that Vali routes through Chrome.
/// Vali holds the callback scheme while the session runs.
public struct AuthSession: Codable, Equatable, Sendable {
    public let id: UUID
    public let scheme: String
    /// The app that handled the scheme before Vali claimed it. Nil when no other app had it.
    public let previousHandler: String?
    public var pendingID: UUID?
}

/// The part of a session that survives a crash. It contains no URLs.
public struct JournalEntry: Codable, Equatable, Sendable {
    public let scheme: String
    public let previousHandler: String?
}

/// Gives back a callback scheme to the app that had it before.
public struct SchemeRestore: Equatable, Sendable {
    public let scheme: String
    public let handler: String
}

/// Tracks live sessions and the callback schemes that they hold. It has no side effects.
public struct AuthSessionTable: Sendable {
    public private(set) var sessions: [AuthSession] = []
    /// Vali's own bundle path. A scheme that Vali already holds has no previous handler.
    public let ownPath: String

    public init(ownPath: String) {
        self.ownPath = Self.standardize(ownPath)
    }

    /// Returns the lowercase scheme. Rejects missing, malformed, http, and https schemes.
    public static func callbackScheme(_ value: String?) throws -> String {
        guard let value, let first = value.unicodeScalars.first,
              CharacterSet.letters.contains(first), first.isASCII,
              value.unicodeScalars.allSatisfy({
                  $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "+-.".unicodeScalars.contains($0))
              }) else {
            throw ValiError.message("The session has no valid custom callback scheme.")
        }
        let scheme = value.lowercased()
        guard scheme != "http", scheme != "https" else {
            throw ValiError.message("Vali supports only custom-scheme callbacks.")
        }
        return scheme
    }

    public static func matches(scheme: String, _ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme.lowercased()
    }

    public struct Claim: Equatable, Sendable {
        public let session: AuthSession
        /// The older session that held the same scheme. The caller must cancel it.
        public let displaced: AuthSession?
    }

    /// Records a new session. When an older session holds the scheme, the new session replaces it
    /// and keeps the older session's saved handler, because the current handler is Vali.
    public mutating func claim(id: UUID, scheme rawScheme: String?, currentHandler: String?) throws -> Claim {
        let scheme = try Self.callbackScheme(rawScheme)
        guard !sessions.contains(where: { $0.id == id }) else {
            throw ValiError.message("This session is already active.")
        }
        let displaced = sessions.first { $0.scheme == scheme }
        let previous: String?
        if let displaced {
            sessions.removeAll { $0.id == displaced.id }
            previous = displaced.previousHandler
        } else {
            previous = currentHandler.map(Self.standardize).flatMap { $0 == ownPath ? nil : $0 }
        }
        let session = AuthSession(id: id, scheme: scheme, previousHandler: previous, pendingID: nil)
        sessions.append(session)
        return Claim(session: session, displaced: displaced)
    }

    public mutating func attach(pendingID: UUID, to id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].pendingID = pendingID
    }

    public func session(_ id: UUID) -> AuthSession? {
        sessions.first { $0.id == id }
    }

    /// Finds the live session for a callback URL by a case-insensitive scheme compare.
    public func session(matching url: URL) -> AuthSession? {
        sessions.first { Self.matches(scheme: $0.scheme, url) }
    }

    /// Forgets a session. Returns the restore to perform, if the scheme had another handler before.
    @discardableResult
    public mutating func release(_ id: UUID) -> (session: AuthSession, restore: SchemeRestore?)? {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return nil }
        let session = sessions.remove(at: index)
        let restore = session.previousHandler.map { SchemeRestore(scheme: session.scheme, handler: $0) }
        return (session, restore)
    }

    public var journal: [JournalEntry] {
        sessions.map { JournalEntry(scheme: $0.scheme, previousHandler: $0.previousHandler) }
    }

    /// The restores to perform after a crash. Entries without a previous handler need no restore.
    public static func recovery(from entries: [JournalEntry], ownPath: String) -> [SchemeRestore] {
        let own = standardize(ownPath)
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let scheme = try? callbackScheme(entry.scheme), seen.insert(scheme).inserted,
                  let handler = entry.previousHandler.map(standardize), handler != own else { return nil }
            return SchemeRestore(scheme: scheme, handler: handler)
        }
    }

    private static func standardize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

/// Stores the live sessions' schemes and saved handlers in a file with mode 0600.
public struct SessionJournal: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    public func read() throws -> [JournalEntry] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([JournalEntry].self, from: Data(contentsOf: file))
    }

    public func write(_ entries: [JournalEntry]) throws {
        guard !entries.isEmpty else { return try clear() }
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Create the file with mode 0600 before it holds data, then replace its contents.
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw ValiError.message("Vali could not create its session file.")
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: encoder.encode(entries))
        try handle.synchronize()
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }
}
