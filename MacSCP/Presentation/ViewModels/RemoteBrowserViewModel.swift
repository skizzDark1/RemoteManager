import Combine
import Foundation

@MainActor
final class RemoteBrowserViewModel: ObservableObject {
    @Published private(set) var items: [RemoteFileItem] = []
    @Published private(set) var currentPath = "/"
    @Published var filterText = ""
    @Published var showsHiddenFiles = false
    @Published var selectedItemIDs: Set<RemoteFileItem.ID> = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private var profile: ServerProfile?
    private var provider: (any RemoteFileProvider)?

    /// Items currently selected, in display order.
    var selectedItems: [RemoteFileItem] {
        filteredItems.filter { selectedItemIDs.contains($0.id) }
    }

    var hasSelection: Bool { !selectedItemIDs.isEmpty }

    /// True if at least one selected item is a file (directories can't be downloaded).
    var hasDownloadableSelection: Bool {
        selectedItems.contains { !$0.isDirectory }
    }

    var filteredItems: [RemoteFileItem] {
        items
            .filter { showsHiddenFiles || !$0.isHidden }
            .filter { item in
                filterText.isEmpty || item.name.localizedCaseInsensitiveContains(filterText)
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    func attach(profile: ServerProfile, provider: any RemoteFileProvider) async {
        self.profile = profile
        self.provider = provider
        currentPath = profile.remoteStartPath
        selectedItemIDs = []
        await loadCurrentDirectory()
    }

    func detach() {
        profile = nil
        provider = nil
        items = []
        currentPath = "/"
        selectedItemIDs = []
    }

    func loadCurrentDirectory() async {
        guard let provider else {
            items = []
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            items = try await provider.listDirectory(at: currentPath)
            selectedItemIDs = []
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func open(_ item: RemoteFileItem) async {
        guard item.isDirectory else {
            return
        }
        currentPath = item.path
        await loadCurrentDirectory()
    }

    func goUp() async {
        guard currentPath != "/" else {
            return
        }

        let parent = URL(fileURLWithPath: currentPath).deletingLastPathComponent().path
        currentPath = parent.isEmpty ? "/" : parent
        await loadCurrentDirectory()
    }

    /// Moves every selected item into `directory` on the server, keeping each
    /// item's own name. Works for one or many items.
    func moveSelectedItems(toDirectory directory: String) async {
        guard let provider else { return }
        let targets = selectedItems
        guard !targets.isEmpty else { return }

        let dir = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dir.isEmpty else {
            errorMessage = "Please enter a destination directory."
            return
        }

        do {
            for item in targets {
                let destination = Self.joinPath(dir, item.name)
                guard destination != item.path else { continue } // no-op move
                try await provider.moveItem(from: item.path, to: destination)
            }
            await loadCurrentDirectory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func enqueueDownloadSelected(using transferManager: TransferManager) {
        guard let provider, let profile else { return }

        let downloadsURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser

        for item in selectedItems where !item.isDirectory {
            transferManager.enqueueDownload(
                remotePath: item.path,
                localDirectory: downloadsURL,
                profileID: profile.id,
                provider: provider
            )
        }
    }

    func enqueueUpload(localURL: URL, using transferManager: TransferManager) {
        guard let provider, let profile else { return }

        transferManager.enqueueUpload(
            localURL: localURL,
            remoteDirectory: currentPath,
            profileID: profile.id,
            provider: provider
        )
    }

    /// Renames a single item in place (same directory, new name).
    func renameItem(_ item: RemoteFileItem, to newName: String) async {
        guard let provider else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != item.name else { return }

        let parent = URL(fileURLWithPath: item.path).deletingLastPathComponent().path
        let destination = Self.joinPath(parent.isEmpty ? "/" : parent, trimmed)
        do {
            try await provider.moveItem(from: item.path, to: destination)
            await loadCurrentDirectory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Deletes every currently selected item (files and directories).
    func deleteSelectedItems() async {
        guard let provider else { return }
        let targets = selectedItems
        guard !targets.isEmpty else { return }

        do {
            for item in targets {
                try await provider.deleteItem(at: item.path)
            }
            await loadCurrentDirectory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Creates a new directory inside the current directory.
    func createFolder(named name: String) async {
        guard let provider else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        do {
            try await provider.createDirectory(named: trimmed, at: currentPath)
            await loadCurrentDirectory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    nonisolated private static func joinPath(_ directory: String, _ name: String) -> String {
        let dir = directory.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        let leaf = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return dir.isEmpty ? "/\(leaf)" : "/\(dir)/\(leaf)"
    }
}
