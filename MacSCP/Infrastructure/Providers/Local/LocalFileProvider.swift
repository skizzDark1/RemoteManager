import Foundation

/// This Mac, behind the same protocol the remote providers implement — so a pane is
/// just "a provider and a path" and neither side of the split view has to know
/// which kind it is holding.
///
/// `upload` and `download` are *local copies* here. A transfer between this Mac and
/// a server is still driven by the server's provider, which is the only one that can
/// move bytes over the wire; this type never touches a network.
actor LocalFileProvider: RemoteFileProvider {
    /// A local copy either happens or it doesn't — there is nothing to resume, and
    /// claiming otherwise would put a Resume button on a job that can only restart.
    let capabilities = ProviderCapabilities.none

    private let fileManager = FileManager.default

    func connect() async throws {}
    func disconnect() async {}

    // MARK: - Browsing

    func listDirectory(at path: String) async throws -> [RemoteFileItem] {
        let directory = URL(fileURLWithPath: path.isEmpty ? NSHomeDirectory() : path)

        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey,
            .fileSizeKey, .contentModificationDateKey
        ]

        let contents: [URL]
        do {
            contents = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: []
            )
        } catch {
            // Inside the sandbox this is usually not a missing folder but a missing
            // grant, and "No such file or directory" sends people hunting for the
            // wrong problem.
            throw RemoteProviderError.commandFailed(
                "Cannot read \(directory.path). If it is outside your granted folders, add it first. (\(error.localizedDescription))"
            )
        }

        return contents
            .map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDirectory = values?.isDirectory ?? false
                let isLink = values?.isSymbolicLink ?? false

                return RemoteFileItem(
                    name: url.lastPathComponent,
                    path: url.path,
                    kind: isLink ? .symbolicLink : (isDirectory ? .directory : .file),
                    size: isDirectory ? nil : values?.fileSize.map(Int64.init),
                    modifiedAt: values?.contentModificationDate,
                    permissions: Self.permissionString(for: url, isDirectory: isDirectory),
                    isHidden: values?.isHidden ?? url.lastPathComponent.hasPrefix(".")
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Transfers (local copies)

    /// Copies `localURL` into `remoteDirectory`, both of which are on this Mac.
    ///
    /// Uses `copyItem` rather than a chunked loop on purpose: on APFS that is a
    /// copy-on-write clone, so a 3 GB file is duplicated instantly. Streaming it by
    /// hand to draw a moving progress bar would trade seconds of real time for a
    /// nicer-looking animation.
    @discardableResult
    func upload(
        localURL: URL,
        to remoteDirectory: String,
        resuming: TransferCheckpoint?,
        progress: @escaping TransferProgressHandler
    ) async throws -> TransferCheckpoint? {
        let destination = URL(fileURLWithPath: remoteDirectory)
            .appendingPathComponent(localURL.lastPathComponent)
        try copy(from: localURL, to: destination, progress: progress)
        return nil
    }

    @discardableResult
    func download(
        remotePath: String,
        to localDirectory: URL,
        resuming: TransferCheckpoint?,
        progress: @escaping TransferProgressHandler
    ) async throws -> TransferCheckpoint? {
        let source = URL(fileURLWithPath: remotePath)
        let destination = localDirectory.appendingPathComponent(source.lastPathComponent)
        try copy(from: source, to: destination, progress: progress)
        return nil
    }

    private func copy(
        from source: URL,
        to destination: URL,
        progress: @escaping TransferProgressHandler
    ) throws {
        guard source.standardizedFileURL != destination.standardizedFileURL else {
            throw RemoteProviderError.commandFailed("Source and destination are the same file.")
        }

        let total = Self.fileSize(at: source)
        progress(0, total, 1)

        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)

        progress(total ?? 0, total, 1)
    }

    // MARK: - File operations

    func moveItem(from sourcePath: String, to destinationPath: String) async throws {
        try fileManager.moveItem(
            at: URL(fileURLWithPath: sourcePath),
            to: URL(fileURLWithPath: destinationPath)
        )
    }

    func deleteItem(at path: String) async throws {
        // Trash rather than unlink: this is the user's own disk, and an SFTP client
        // deleting local files outright is a surprise nobody wants twice.
        try fileManager.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
    }

    func createDirectory(named name: String, at parentPath: String) async throws {
        try fileManager.createDirectory(
            at: URL(fileURLWithPath: parentPath).appendingPathComponent(name),
            withIntermediateDirectories: false
        )
    }

    // MARK: - Helpers

    nonisolated private static func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    /// Renders POSIX mode bits as `drwxr-xr-x`, so the local pane's detail column
    /// lines up with the remote one instead of looking like a different app.
    nonisolated private static func permissionString(for url: URL, isDirectory: Bool) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let posix = (attributes[.posixPermissions] as? NSNumber)?.uint16Value
        else { return nil }

        var out = isDirectory ? "d" : "-"
        for shift in [6, 3, 0] as [UInt16] {
            let bits = (posix >> shift) & 0b111
            out += (bits & 0b100) != 0 ? "r" : "-"
            out += (bits & 0b010) != 0 ? "w" : "-"
            out += (bits & 0b001) != 0 ? "x" : "-"
        }
        return out
    }
}
