import Combine
import Foundation

@MainActor
final class ServerListViewModel: ObservableObject {
    @Published private(set) var profiles: [ServerProfile] = []
    @Published var selectedProfileID: ServerProfile.ID?
    @Published var isLoading = false
    @Published var errorMessage: String?

    /// Set when the stored list was read only partially, so the UI can warn the
    /// user before they make an edit that overwrites the file.
    @Published var loadWarning: String?

    private let profileStore: ServerProfileStore
    private let credentialsManager: CredentialsManager

    init(profileStore: ServerProfileStore, credentialsManager: CredentialsManager) {
        self.profileStore = profileStore
        self.credentialsManager = credentialsManager
    }

    var selectedProfile: ServerProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    /// Current stored password for a profile, used to preload the editor when
    /// editing. Returns nil if none is stored or it can't be read.
    func storedPassword(for profile: ServerProfile) async -> String? {
        try? await credentialsManager.password(for: profile)
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let result = try await profileStore.loadProfiles()
            profiles = result.profiles
            selectedProfileID = selectedProfileID ?? profiles.first?.id

            // A partial read must never pass silently: the list on screen is not
            // what's on disk, and the next save would make the difference permanent.
            if result.isDegraded {
                loadWarning = Self.warningMessage(for: result)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func warningMessage(for result: ProfilesLoadResult) -> String {
        var parts: [String] = []

        if result.wasUnreadable {
            parts.append("The saved server list could not be read, so no servers were loaded.")
        } else if result.droppedCount > 0 {
            let noun = result.droppedCount == 1 ? "server" : "servers"
            parts.append("\(result.droppedCount) saved \(noun) could not be read and were left out of the list.")
        }

        parts.append("Adding, editing or deleting a server will rewrite the stored file without the missing entries.")

        if let url = result.quarantineURL {
            parts.append("The original file was preserved at:\n\(url.path)")
        }

        return parts.joined(separator: "\n\n")
    }

    func save(profile: ServerProfile, password: String?) async {
        do {
            var updatedProfile = profile
            updatedProfile.updatedAt = Date()

            // A trailing space or newline (trivial to introduce when pasting) would be
            // stored verbatim and sent as part of the password, causing silent auth
            // failures. Trim it before persisting.
            if let password = password?.trimmingCharacters(in: .whitespacesAndNewlines),
               !password.isEmpty {
                try await credentialsManager.savePassword(password, for: updatedProfile)
            }

            if let index = profiles.firstIndex(where: { $0.id == updatedProfile.id }) {
                profiles[index] = updatedProfile
            } else {
                profiles.append(updatedProfile)
            }

            profiles.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            try await profileStore.saveProfiles(profiles)
            selectedProfileID = updatedProfile.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSelectedProfile() async {
        guard let profile = selectedProfile else {
            return
        }

        do {
            try await credentialsManager.deletePassword(for: profile)
            profiles.removeAll { $0.id == profile.id }
            try await profileStore.saveProfiles(profiles)
            selectedProfileID = profiles.first?.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
