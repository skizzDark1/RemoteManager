import Foundation

protocol RemoteFileProvider: Sendable {
    func connect() async throws
    func disconnect() async
    func listDirectory(at path: String) async throws -> [RemoteFileItem]
    func upload(localURL: URL, to remoteDirectory: String) async throws
    func download(remotePath: String, to localDirectory: URL) async throws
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
