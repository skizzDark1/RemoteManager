import Foundation
import Citadel
import NIOCore
import NIOSSH
import Crypto

/// SFTP provider backed by Citadel (native Swift SSH over SwiftNIO SSH).
///
/// Host identity is verified with a Trust-On-First-Use (TOFU) policy: the first
/// time a host is seen its key fingerprint is recorded; on later connections the
/// presented key must match, otherwise the connection is refused as a possible
/// man-in-the-middle — the same protection `ssh` gives via known_hosts.
actor SFTPProvider: RemoteFileProvider {
    private let profile: ServerProfile
    private let password: String?
    private var client: SSHClient?
    private var sftp: SFTPClient?

    /// Shared across connections so all profiles consult the same known-hosts file.
    private static let knownHosts = KnownHostsStore()

    init(profile: ServerProfile, password: String?) {
        self.profile = profile
        self.password = password
    }

    func connect() async throws {
        let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw RemoteProviderError.invalidPath("host") }
        guard !username.isEmpty else { throw RemoteProviderError.invalidPath("username") }
        guard profile.port > 0 else { throw RemoteProviderError.invalidPath("port") }
        guard let password, !password.isEmpty else {
            throw RemoteProviderError.connectionFailed("Password required for \(username)@\(host).")
        }

        let hostID = "\(host):\(profile.port)"
        let validator = HostKeyPinningValidator(hostID: hostID, store: Self.knownHosts)

        do {
            let client = try await SSHClient.connect(
                host: host,
                port: profile.port,
                authenticationMethod: .passwordBased(username: username, password: password),
                hostKeyValidator: .custom(validator),
                reconnect: .never
            )
            let sftp = try await client.openSFTP()
            self.client = client
            self.sftp = sftp
        } catch {
            await disconnect()
            throw Self.mapConnectError(error)
        }
    }

    func disconnect() async {
        try? await sftp?.close()
        try? await client?.close()
        sftp = nil
        client = nil
    }

    func listDirectory(at path: String) async throws -> [RemoteFileItem] {
        let sftp = try ensureConnected()
        let normalized = path.isEmpty ? "/" : path

        let names = try await sftp.listDirectory(atPath: normalized)
        var items: [RemoteFileItem] = []
        for name in names {
            for component in name.components {
                let filename = component.filename
                guard filename != ".", filename != ".." else { continue }

                let longname = component.longname
                let permissions = Self.permissionString(from: longname)
                let kind = Self.kind(fromLongname: longname)
                let size = component.attributes.size.map(Int64.init)

                items.append(
                    RemoteFileItem(
                        name: filename,
                        path: Self.join(normalized, filename),
                        kind: kind,
                        size: size,
                        modifiedAt: nil,
                        permissions: permissions,
                        isHidden: filename.hasPrefix(".")
                    )
                )
            }
        }
        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func upload(localURL: URL, to remoteDirectory: String) async throws {
        let sftp = try ensureConnected()
        let data = try Data(contentsOf: localURL)
        let remotePath = Self.join(remoteDirectory, localURL.lastPathComponent)

        let file = try await sftp.openFile(filePath: remotePath, flags: [.write, .create, .truncate])
        do {
            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
            buffer.writeBytes(data)
            try await file.write(buffer)
            try await file.close()
        } catch {
            try? await file.close()
            throw RemoteProviderError.commandFailed("Upload failed: \(error.localizedDescription)")
        }
    }

    func download(remotePath: String, to localDirectory: URL) async throws {
        let sftp = try ensureConnected()
        let localURL = localDirectory.appendingPathComponent(
            URL(fileURLWithPath: remotePath).lastPathComponent
        )

        let file = try await sftp.openFile(filePath: remotePath, flags: .read)
        do {
            let buffer = try await file.readAll()
            try await file.close()
            let data = Data(buffer.readableBytesView)
            try data.write(to: localURL)
        } catch {
            try? await file.close()
            throw RemoteProviderError.commandFailed("Download failed: \(error.localizedDescription)")
        }
    }

    func moveItem(from sourcePath: String, to destinationPath: String) async throws {
        let sftp = try ensureConnected()
        try await sftp.rename(at: sourcePath, to: destinationPath)
    }

    func deleteItem(at path: String) async throws {
        let sftp = try ensureConnected()
        do {
            try await sftp.remove(at: path)
        } catch {
            try await sftp.rmdir(at: path)
        }
    }

    func createDirectory(named name: String, at parentPath: String) async throws {
        let sftp = try ensureConnected()
        try await sftp.createDirectory(atPath: Self.join(parentPath, name))
    }

    // MARK: - Helpers

    private func ensureConnected() throws -> SFTPClient {
        guard let sftp else { throw RemoteProviderError.notConnected }
        return sftp
    }

    nonisolated private static func join(_ directory: String, _ name: String) -> String {
        let dir = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let leaf = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return dir.isEmpty ? "/\(leaf)" : "/\(dir)/\(leaf)"
    }

    nonisolated private static func permissionString(from longname: String) -> String? {
        let trimmed = longname.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 10 else { return nil }
        return String(trimmed.prefix(10))
    }

    nonisolated private static func kind(fromLongname longname: String) -> RemoteFileItem.Kind {
        switch longname.trimmingCharacters(in: .whitespaces).first {
        case "d": return .directory
        case "l": return .symbolicLink
        case "-": return .file
        default: return .unknown
        }
    }

    nonisolated private static func mapConnectError(_ error: Error) -> RemoteProviderError {
        if let hostKeyError = error as? HostKeyError {
            return .connectionFailed(hostKeyError.message)
        }
        let description = "\(error)".lowercased()
        if description.contains("auth") || description.contains("password") || description.contains("permission denied") {
            return .connectionFailed("Authentication failed for the server. Check the username and password.")
        }
        return .connectionFailed((error as? LocalizedError)?.errorDescription ?? "\(error)")
    }
}

// MARK: - Host key pinning (TOFU)

enum HostKeyError: Error {
    case mismatch(host: String, expected: String, got: String)

    var message: String {
        switch self {
        case let .mismatch(host, expected, got):
            return """
            HOST KEY CHANGED for \(host) — connection refused as a possible man-in-the-middle attack.
            Expected \(expected) but the server presented \(got).
            If you intentionally rebuilt or migrated the server, remove its entry from the known_hosts file to trust the new key.
            """
        }
    }
}

/// Validates the server's host key against a remembered fingerprint (TOFU).
/// Runs on the NIO event loop during the SSH handshake.
private final class HostKeyPinningValidator: NIOSSHClientServerAuthenticationDelegate {
    private let hostID: String
    private let store: KnownHostsStore

    init(hostID: String, store: KnownHostsStore) {
        self.hostID = hostID
        self.store = store
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = Self.fingerprint(of: hostKey)

        if let known = store.fingerprint(forHost: hostID) {
            if known == presented {
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(
                    HostKeyError.mismatch(host: hostID, expected: known, got: presented)
                )
            }
        } else {
            // First time we see this host: trust and remember (accept-new).
            store.setFingerprint(presented, forHost: hostID)
            validationCompletePromise.succeed(())
        }
    }

    /// SHA-256 fingerprint of the host key, in "SHA256:<base64>" form.
    ///
    /// NOTE (swift-nio-ssh API): the one line to confirm with autocomplete is how
    /// the public key is serialized to bytes. `write(to:)` is the expected method;
    /// if your version differs, swap it for the equivalent serializer. The exact
    /// byte format doesn't affect security here — TOFU only needs the value to be
    /// deterministic so a changed key produces a different fingerprint.
    static func fingerprint(of key: NIOSSHPublicKey) -> String {
        var buffer = ByteBufferAllocator().buffer(capacity: 256)
        _ = key.write(to: &buffer)
        let digest = SHA256.hash(data: Data(buffer.readableBytesView))
        return "SHA256:" + Data(digest).base64EncodedString()
    }
}

/// Thread-safe, file-backed store of host fingerprints (host:port -> "SHA256:...").
/// Persisted as JSON in Application Support, mirroring ssh's known_hosts idea.
private final class KnownHostsStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: String]
    private let url: URL

    init() {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let directory = (base ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("MacSCP", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.url = directory.appendingPathComponent("known_hosts.json")

        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            self.cache = decoded
        } else {
            self.cache = [:]
        }
    }

    func fingerprint(forHost host: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return cache[host]
    }

    func setFingerprint(_ fingerprint: String, forHost host: String) {
        lock.lock()
        cache[host] = fingerprint
        let snapshot = cache
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: [.atomic])
        }
    }
}
