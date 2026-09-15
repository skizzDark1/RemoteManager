import AppKit
import Combine
import Darwin
import Foundation

/// Remembers which local folders this sandboxed app is allowed to touch.
///
/// Inside the sandbox, choosing a folder in an open panel grants access only for as
/// long as the process lives. To still have it after a relaunch the grant must be
/// stored as a *security-scoped bookmark* and re-resolved on launch — and every read
/// or write has to happen while the URL is inside a matching
/// `startAccessingSecurityScopedResource()` / `stop…` pair, or it fails with a
/// permission error that looks exactly like the file not existing.
///
/// Two entitlements make this work, both added to MacSCP.entitlements:
///
/// - `files.bookmarks.app-scope` — without it, creating the bookmark simply throws.
/// - `files.downloads.read-write` — grants `~/Downloads` outright. That folder needs
///   no panel and no bookmark, which is why it is seeded for free below.
@MainActor
final class LocalFolderAccess: ObservableObject {
    struct Folder: Identifiable, Hashable {
        var url: URL
        /// False for folders reachable through a plain entitlement (`~/Downloads`),
        /// which must not be released — there is no scope to release.
        var isSecurityScoped: Bool
        /// False for a standard folder we list but cannot yet read: Desktop,
        /// Documents and the home folder have no entitlement, so they sit there
        /// locked until the user grants them once through an open panel.
        var isAccessible: Bool = true

        var id: String { url.path }
        var name: String { url.lastPathComponent }
    }

    /// The folders Finder shows, in Finder's order. Listed whether or not we can read
    /// them yet: a sidebar that hides Documents until you have performed a ritual is
    /// more confusing than one that shows it with a lock.
    private static let standardFolders: [(subdirectory: String, entitled: Bool)] = [
        ("Desktop",   false),
        ("Documents", false),
        ("Downloads", true),
        ("Movies",    true),
        ("Music",     true),
        ("Pictures",  true),
    ]

    @Published private(set) var folders: [Folder] = []

    /// Mounted volumes, for file-manager mode. Refreshed on demand rather than
    /// watched: disks appear and vanish rarely, and a mount notification observer is
    /// a lot of machinery for a list nobody is staring at when it changes.
    @Published private(set) var volumes: [Folder] = []

    @Published var errorMessage: String?

    private static let defaultsKey = "com.macscp.localFolderBookmarks"

    /// Held open for the lifetime of the app. Balancing start/stop around every
    /// individual file operation buys nothing here and is easy to get wrong; one
    /// long-lived scope per granted folder is the shape Apple's own samples use.
    private var scopedURLs: [URL] = []

    init() {
        restore()
        refreshVolumes()
    }

    /// Everything currently mounted, boot volume included.
    ///
    /// Listing them is allowed inside the sandbox; *reading* them is not, so they
    /// arrive locked exactly like Desktop and Documents and are granted the same way.
    func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsBrowsableKey]
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        volumes = mounted.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.volumeIsBrowsable ?? true else { return nil }
            let granted = scopedURLs.contains(url)
            return Folder(url: url, isSecurityScoped: granted, isAccessible: granted)
        }
    }

    deinit {
        // `scopedURLs` is MainActor-isolated; capture it before hopping off.
        let urls = scopedURLs
        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }
    }

    // MARK: - Granting

    /// Asks the user for a folder. The open panel *is* the grant: whatever comes
    /// back is accessible, and the bookmark makes it survive a relaunch.
    ///
    /// Pass a URL to open the panel already pointed at it, so granting Documents
    /// costs one click rather than a navigation.
    func grantFolder(startingAt startURL: URL? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Grant Access"
        panel.message = "Choose a folder MacSCP may read and write."
        panel.directoryURL = startURL

        guard panel.runModal() == .OK, let url = panel.url else { return }
        add(url)
    }

    func forget(_ folder: Folder) {
        if folder.isSecurityScoped {
            folder.url.stopAccessingSecurityScopedResource()
            scopedURLs.removeAll { $0 == folder.url }
        }
        folders.removeAll { $0.id == folder.id }
        persist()
    }

    // MARK: - Internals

    private func add(_ url: URL) {
        // A standard folder that was sitting locked is upgraded in place rather than
        // duplicated — otherwise granting Documents would leave two of it.
        if let index = folders.firstIndex(where: { $0.url == url }) {
            guard !folders[index].isAccessible else { return }
            if let data = try? Self.bookmark(for: url), url.startAccessingSecurityScopedResource() {
                scopedURLs.append(url)
                folders[index].isSecurityScoped = true
                folders[index].isAccessible = true
                UserDefaults.standard.set(
                    (UserDefaults.standard.array(forKey: Self.defaultsKey) as? [Data] ?? []) + [data],
                    forKey: Self.defaultsKey
                )
            }
            return
        }

        do {
            _ = try Self.bookmark(for: url)          // fail loudly here, not on relaunch
            _ = url.startAccessingSecurityScopedResource()
            scopedURLs.append(url)
            folders.append(Folder(url: url, isSecurityScoped: true))
            persist()
        } catch {
            errorMessage = "Could not remember that folder: \(error.localizedDescription)"
        }
    }

    private func restore() {
        // The standard folders first, in Finder's order. The entitled ones work
        // immediately; the others appear locked until granted.
        if let home = Self.realHomeURL {
            for entry in Self.standardFolders {
                let url = home.appendingPathComponent(entry.subdirectory, isDirectory: true)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                folders.append(
                    Folder(url: url, isSecurityScoped: false, isAccessible: entry.entitled)
                )
            }
        }

        guard let stored = UserDefaults.standard.array(forKey: Self.defaultsKey) as? [Data] else {
            return
        }

        var surviving: [Data] = []

        for data in stored {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                continue    // the folder is gone, or the grant was revoked
            }

            guard url.startAccessingSecurityScopedResource() else { continue }

            scopedURLs.append(url)

            // A previously granted standard folder is unlocked in place, keeping
            // Finder's order — appending would list Documents twice.
            if let index = folders.firstIndex(where: { $0.url == url }) {
                folders[index].isSecurityScoped = true
                folders[index].isAccessible = true
            } else {
                folders.append(Folder(url: url, isSecurityScoped: true))
            }

            // A stale bookmark still resolves, but only this once. Rebuilding it now
            // is the difference between the grant surviving the next launch and
            // silently disappearing.
            if isStale, let refreshed = try? Self.bookmark(for: url) {
                surviving.append(refreshed)
            } else {
                surviving.append(data)
            }
        }

        if surviving.count != stored.count {
            UserDefaults.standard.set(surviving, forKey: Self.defaultsKey)
        }
    }

    private func persist() {
        let data = folders
            .filter(\.isSecurityScoped)
            .compactMap { try? Self.bookmark(for: $0.url) }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    /// The user's real home, not the sandbox container's copy of it.
    ///
    /// Inside a sandbox both `NSHomeDirectory()` and `FileManager.urls(for:in:)` are
    /// container-relative, so they point at `~/Library/Containers/<bundle-id>/Data`
    /// — folders that exist, are readable, and are always empty. That failure is
    /// nasty because nothing errors: the pane simply shows no files, and the obvious
    /// conclusion is that the entitlement didn't work.
    ///
    /// The passwd entry is not container-relative, so it names the real home even
    /// from inside the sandbox. Entitlements are what make those folders readable
    /// once we are pointed at them.
    private nonisolated static var realHomeURL: URL? {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory))
        }
        return nil
    }

    private nonisolated static func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }
}
