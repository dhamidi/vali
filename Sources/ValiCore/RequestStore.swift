import Foundation
import Darwin

public struct PendingRequest: Codable, Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let urls: [String]
}

public struct RequestStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    @discardableResult
    public func enqueue(_ urls: [String]) throws -> PendingRequest {
        guard !urls.isEmpty else { throw ValiError.message("The request contains no URLs.") }
        let request = PendingRequest(id: UUID(), createdAt: Date(), urls: try urls.map(Browser.validate))
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try JSONEncoder().encode(request)
        try data.write(to: path(request.id), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path(request.id).path)
        return request
    }

    public func pending() throws -> [PendingRequest] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try withLock {
            try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .map { try JSONDecoder().decode(PendingRequest.self, from: Data(contentsOf: $0)) }
                .sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
        }
    }

    public func read(_ id: UUID) throws -> PendingRequest {
        try JSONDecoder().decode(PendingRequest.self, from: Data(contentsOf: path(id)))
    }

    // Serialize selection across CLI processes. Failed launches leave the request intact.
    public func deliver(_ id: UUID, using launch: (PendingRequest) throws -> Void) throws {
        try withLock {
            try launch(read(id))
            try FileManager.default.removeItem(at: path(id))
        }
    }

    public func remove(_ id: UUID) throws {
        try withLock { try FileManager.default.removeItem(at: path(id)) }
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        let descriptor = Darwin.open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    private func path(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }
}
