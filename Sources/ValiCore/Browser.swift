import Foundation

public enum ValiError: Error, LocalizedError {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

public struct ChromeProfile: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let email: String

    public static func load(from directory: URL) throws -> [ChromeProfile] {
        struct LocalState: Decodable {
            struct Profile: Decodable {
                struct Info: Decodable {
                    let name: String?
                    let user_name: String?
                    let is_ephemeral: Bool?
                    let is_omitted_from_profile_list: Bool?
                }
                let info_cache: [String: Info]
            }
            let profile: Profile
        }
        let data = try Data(contentsOf: directory.appendingPathComponent("Local State"))
        let state = try JSONDecoder().decode(LocalState.self, from: data)
        return state.profile.info_cache.compactMap { id, info in
            guard validDirectory(id), info.is_ephemeral != true,
                  info.is_omitted_from_profile_list != true else { return nil }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(id).path, isDirectory: &isDirectory
            ), isDirectory.boolValue else { return nil }
            let name = info.name.flatMap { $0.isEmpty ? nil : $0 } ?? id
            return ChromeProfile(id: id, name: name, email: info.user_name ?? "")
        }.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    public static func validDirectory(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\0")
    }
}

public enum Browser {
    public static func validate(_ value: String) throws -> String {
        guard let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ValiError.message("Use an absolute HTTP or HTTPS URL.")
        }
        return value
    }

    public static func arguments(profile: String, urls: [String]) throws -> [String] {
        guard ChromeProfile.validDirectory(profile) else {
            throw ValiError.message("The Chrome profile directory is invalid.")
        }
        return ["--profile-directory=\(profile)"] + (urls.isEmpty ? ["--new-window"] : ["--"] + (try urls.map(validate)))
    }

    // Only the command address crosses the Raycast URL scheme. URLs stay in the private queue.
    public static let pickerURL = URL(string: "raycast://extensions/dhamidi/vali/pick-profile")!
}
