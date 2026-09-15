import Combine
import Foundation

@MainActor
final class RemoteBrowserViewModel: ObservableObject {
    @Published private(set) var items: [RemoteFileItem] = []
    @Published private(set) var currentPath = "/"
    @Published var filterText = ""
    @Published var showsHiddenFiles = false
    @Published var sortField: FileSortField = .name
    @Published var sortAscending = true
    @Published var selectedItemIDs: Set<RemoteFileItem.ID> = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    /// What this pane is showing. `nil` means nothing is attached yet.
    @Published private(set) var source: PaneSource?

    private var provider: (any RemoteFileProvider)?

    /// Identifies this pane's provider on the jobs it enqueues. A server profile's id
    /// when there is one, a fresh id for a local folder — nothing downstream needs it
    /// to be a *profile*, only to be stable for the life of the attachment.
    private var sourceID = UUID()

    /// True once there is something to browse. The shell uses this to decide between
    /// showing the browser and showing the connection screen.
    var isAttached: Bool { provider != nil }

    /// The live provider, so the shell can route a transfer to the right side.
    var activeProvider: (any RemoteFileProvider)? { provider }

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
            .sorted(by: isOrderedBefore)
    }

    private func isOrderedBefore(_ lhs: RemoteFileItem, _ rhs: RemoteFileItem) -> Bool {
        // Folders stay on top whatever the sort, as they do in the Finder. Sorting a
        // directory listing by size and having folders scatter through it is correct
        // and useless.
        if lhs.isDirectory != rhs.isDirectory {
            return lhs.isDirectory
        }

        switch sortField {
        case .name:
            return ordered(lhs.name.localizedStandardCompare(rhs.name))

        case .size:
            let left = lhs.size ?? -1
            let right = rhs.size ?? -1
            // Ties fall back to name, so equal-sized files keep a stable, meaningful
            // order instead of shuffling on every reload.
            guard left != right else { return byName(lhs, rhs) }
            return sortAscending ? left < right : left > right

        case .dateModified:
            let left = lhs.modifiedAt ?? .distantPast
            let right = rhs.modifiedAt ?? .distantPast
            guard left != right else { return byName(lhs, rhs) }
            return sortAscending ? left < right : left > right
        }
    }

    private func ordered(_ result: ComparisonResult) -> Bool {
        sortAscending ? result == .orderedAscending : result == .orderedDescending
    }

    /// `localizedStandardCompare` is the Finder's own comparison: it reads embedded
    /// numbers as numbers, so `ep2` sorts before `ep10`.
    private func byName(_ lhs: RemoteFileItem, _ rhs: RemoteFileItem) -> Bool {
        lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    func attach(profile: ServerProfile, provider: any RemoteFileProvider) async {
        await attach(source: .server(profile), provider: provider, id: profile.id)
    }

    /// Points the pane at a folder on this Mac. No connection, no credentials — the
    /// provider is just `FileManager` behind the same protocol.
    func attachLocal(folder: URL, provider: any RemoteFileProvider) async {
        await attach(source: .local(folder), provider: provider, id: UUID())
    }

    private func attach(source: PaneSource, provider: any RemoteFileProvider, id: UUID) async {
        self.source = source
        self.provider = provider
        self.sourceID = id
        currentPath = source.startPath
        selectedItemIDs = []
        errorMessage = nil
        await loadCurrentDirectory()
    }

    func detach() {
        source = nil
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

    /// Jumps straight to a directory. Used by the breadcrumb, where clicking a
    /// component three levels up should be one hop rather than three.
    func navigate(to path: String) async {
        let target = path.isEmpty ? "/" : path
        guard target != currentPath else { return }
        currentPath = target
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
        guard let provider else { return }

        let downloadsURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser

        for item in selectedItems where !item.isDirectory {
            transferManager.enqueueDownload(
                remotePath: item.path,
                localDirectory: downloadsURL,
                profileID: sourceID,
                provider: provider
            )
        }
    }

    func enqueueUpload(localURL: URL, using transferManager: TransferManager) {
        guard let provider else { return }

        transferManager.enqueueUpload(
            localURL: localURL,
            remoteDirectory: currentPath,
            profileID: sourceID,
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
