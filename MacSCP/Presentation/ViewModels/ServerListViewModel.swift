import Combine
import Foundation

@MainActor
final class ServerListViewModel: ObservableObject {
    @Published private(set) var profiles: [ServerProfile] = []
    @Published var selectedProfileID: ServerProfile.ID?
    @Published var isLoading = false
    @Published var errorMessage: String?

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
            profiles = try await profileStore.loadProfiles()
            selectedProfileID = selectedProfileID ?? profiles.first?.id
        } catch {
            errorMessage = error.localizedDescription
        }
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
