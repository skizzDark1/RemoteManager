import Foundation

/// Outcome of reading `profiles.json`.
///
/// Reading is allowed to degrade, but the caller must be able to tell a clean read
/// from a partial one. Without that distinction a partial read gets promoted to the
/// canonical state, and the next `saveProfiles` silently overwrites the file without
/// the records that failed to decode — destroying them for good.
struct ProfilesLoadResult {
    var profiles: [ServerProfile]

    /// Records present in the file that could not be decoded and were left out.
    var droppedCount: Int

    /// True when the file existed but could not be parsed at all.
    var wasUnreadable: Bool

    /// Where the original bytes were copied before the file became replaceable.
    var quarantineURL: URL?

    /// True when the in-memory list is not a faithful view of what's on disk.
    var isDegraded: Bool { droppedCount > 0 || wasUnreadable }

    static let empty = ProfilesLoadResult(
        profiles: [],
        droppedCount: 0,
        wasUnreadable: false,
        quarantineURL: nil
    )
}

actor ServerProfileStore {
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    func loadProfiles() throws -> ProfilesLoadResult {
        let url = try profilesURL()
        guard fileManager.fileExists(atPath: url.path) else {
            return .empty
        }

        let data = try Data(contentsOf: url)

        // Clean read: the whole array decodes.
        if let profiles = try? decoder.decode([ServerProfile].self, from: data) {
            return ProfilesLoadResult(
                profiles: Self.sorted(profiles),
                droppedCount: 0,
                wasUnreadable: false,
                quarantineURL: nil
            )
        }

        // Degraded read. Copy the original bytes aside FIRST, before anything can
        // overwrite them, so the loss is always recoverable by hand.
        let quarantine = try? quarantineCopy(of: data)

        // Salvage what we can: decode element by element and keep the valid ones,
        // reporting how many were lost.
        if let rawArray = try? decoder.decode([FailableDecodable<ServerProfile>].self, from: data) {
            let valid = rawArray.compactMap(\.value)
            return ProfilesLoadResult(
                profiles: Self.sorted(valid),
                droppedCount: rawArray.count - valid.count,
                wasUnreadable: false,
                quarantineURL: quarantine
            )
        }

        // Not even an array. Report it instead of pretending the list is empty.
        return ProfilesLoadResult(
            profiles: [],
            droppedCount: 0,
            wasUnreadable: true,
            quarantineURL: quarantine
        )
    }

    func saveProfiles(_ profiles: [ServerProfile]) throws {
        let directory = try applicationSupportDirectory()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = try profilesURL()

        // Keep the previous contents as a rolling backup so a bad write — or a bad
        // in-memory state written over a good file — is still recoverable.
        if let existing = try? Data(contentsOf: url) {
            try? existing.write(
                to: directory.appendingPathComponent("profiles.backup.json"),
                options: [.atomic]
            )
        }

        let data = try encoder.encode(profiles)
        try data.write(to: url, options: [.atomic])
    }

    // MARK: - Helpers

    /// Preserves unreadable bytes under a timestamped name so nothing is lost
    /// irreversibly. Never overwrites an earlier quarantine file.
    private func quarantineCopy(of data: Data) throws -> URL {
        let directory = try applicationSupportDirectory()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        let stamp = formatter.string(from: Date())
            .replacingOccurrences(of: ":", with: "-")

        var url = directory.appendingPathComponent("profiles-corrupt-\(stamp).json")
        var suffix = 2
        while fileManager.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("profiles-corrupt-\(stamp)-\(suffix).json")
            suffix += 1
        }

        try data.write(to: url, options: [.atomic])
        return url
    }

    nonisolated private static func sorted(_ profiles: [ServerProfile]) -> [ServerProfile] {
        profiles.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func profilesURL() throws -> URL {
        try applicationSupportDirectory().appendingPathComponent("profiles.json")
    }

    private func applicationSupportDirectory() throws -> URL {
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw PersistenceError.applicationSupportDirectoryUnavailable
        }
        return base.appendingPathComponent("MacSCP", isDirectory: true)
    }
}

enum PersistenceError: LocalizedError {
    case applicationSupportDirectoryUnavailable

    var errorDescription: String? {
        switch self {
        case .applicationSupportDirectoryUnavailable:
            "Application Support directory is unavailable."
        }
    }
}

/// Decodes a value but degrades to `nil` (instead of throwing) when an element
/// is malformed, so one bad record can't discard the entire array.
private struct FailableDecodable<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = try? container.decode(T.self)
    }
}
