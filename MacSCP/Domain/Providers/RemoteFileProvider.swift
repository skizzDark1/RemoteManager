import Foundation

protocol RemoteFileProvider: Sendable {
    /// What this provider can actually do. Read synchronously, so the UI can use it
    /// to enable or disable actions without awaiting.
    var capabilities: ProviderCapabilities { get }

    func connect() async throws
    func disconnect() async
    func listDirectory(at path: String) async throws -> [RemoteFileItem]

    /// Uploads `localURL` into `remoteDirectory`, reporting progress as it goes.
    ///
    /// - Parameter resuming: A checkpoint from a previous interrupted run, or `nil`
    ///   to start from the beginning. A provider is free to ignore it — and must
    ///   ignore it if reality disagrees, e.g. the remote file is shorter than the
    ///   checkpoint claims.
    /// - Returns: `nil` when the file was transferred in full. A checkpoint when the
    ///   task was cancelled part-way, describing where to pick up later.
    ///
    /// Cancellation is not an error here: a paused transfer returns a checkpoint
    /// rather than throwing, so "the user pressed Pause" and "the connection died"
    /// stay distinguishable at the call site.
    @discardableResult
    func upload(
        localURL: URL,
        to remoteDirectory: String,
        resuming: TransferCheckpoint?,
        progress: @escaping TransferProgressHandler
    ) async throws -> TransferCheckpoint?

    /// Downloads `remotePath` into `localDirectory`. Same contract as `upload`.
    @discardableResult
    func download(
        remotePath: String,
        to localDirectory: URL,
        resuming: TransferCheckpoint?,
        progress: @escaping TransferProgressHandler
    ) async throws -> TransferCheckpoint?

    func moveItem(from sourcePath: String, to destinationPath: String) async throws
    func deleteItem(at path: String) async throws
    func createDirectory(named name: String, at parentPath: String) async throws
}

enum RemoteProviderError: LocalizedError {
    case unsupportedProtocol(RemoteProtocolKind)
    case notConnected
    case notImplemented(String)
    case invalidPath(String)
    case connectionFailed(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedProtocol(let kind):
            "\(kind.displayName) is not supported yet."
        case .notConnected:
            "The remote connection is not active."
        case .notImplemented(let feature):
            "\(feature) is not implemented yet."
        case .invalidPath(let path):
            "Invalid path: \(path)"
        case .connectionFailed(let message):
            "Connection failed: \(message)"
        case .commandFailed(let message):
            message
        }
    }
}
