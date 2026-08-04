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
///
/// Transfers stream in fixed-size chunks rather than loading the whole file into
/// memory. That is what makes real progress and resume possible at all: the loop
/// always knows how many bytes are confirmed, so an interrupted transfer can say
/// exactly where it stopped.
actor SFTPProvider: RemoteFileProvider {
    private let profile: ServerProfile
    private let password: String?
    private var client: SSHClient?
    private var sftp: SFTPClient?

    /// Shared across connections so all profiles consult the same known-hosts file.
    private static let knownHosts = KnownHostsStore()

    /// 32,000 bytes — deliberately not 32 KiB. Citadel re-slices writes at 32,000,
    /// so a 32,768-byte chunk becomes two SFTP requests (32,000 + 768) and doubles
    /// the round trips for nothing.
    private static let chunkSize = 32_000

    // How many of those chunks are kept in flight at once is the single biggest
    // factor in throughput, and it is why a naive client feels so much slower than
    // WinSCP or FileZilla. SFTP is request/response, so a loop that awaits each
    // 32 KB write before sending the next is capped at `chunk ÷ round-trip` —
    // roughly 1 MB/s on a 30 ms link, however much bandwidth is available. Latency
    // alone decides it; bandwidth never enters into it.
    //
    // Citadel awaits each slice inside a single `write` call, so the pipelining has
    // to happen here. Its `SFTPClient` is built for it: requests carry IDs and
    // pending responses live in a lock-protected map, so many can be outstanding.
    //
    // The size itself is not a constant — see `AdaptiveTransferWindow`, which finds
    // it per transfer by growing until throughput stops improving.

    /// SFTP seeks freely, so both directions resume.
    let capabilities = ProviderCapabilities.all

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

    // MARK: - Transfers

    @discardableResult
    func upload(
        localURL: URL,
        to remoteDirectory: String,
        resuming: TransferCheckpoint?,
        progress: @escaping TransferProgressHandler
    ) async throws -> TransferCheckpoint? {
        let sftp = try ensureConnected()
        let remotePath = Self.join(remoteDirectory, localURL.lastPathComponent)
        let totalBytes = Self.fileSize(at: localURL)

        // A checkpoint only says "a resume was intended". The number of bytes the
        // server actually holds is the truth — trusting the stored offset blindly
        // would punch a hole in the file if the previous run's last write never
        // landed. So re-stat and take the smaller of the two.
        var offset: Int64 = 0
        if case .byteOffset(let checkpointOffset)? = resuming, checkpointOffset > 0 {
            var remoteSize: Int64 = 0
            if let attributes = try? await sftp.getAttributes(at: remotePath),
               let size = attributes.size {
                remoteSize = Int64(size)
            }

            if let totalBytes, remoteSize > totalBytes {
                // The server holds more than the local file now has, so the local file
                // changed between attempts. Resuming would leave the old tail sitting
                // past the new end of file — a silently corrupt upload. Start over.
                offset = 0
            } else {
                // The checkpoint may lag slightly behind reality, because progress
                // updates are throttled. Re-sending a little is harmless; writing past
                // a gap would not be, so take whichever is smaller.
                offset = min(checkpointOffset, remoteSize)
            }
        }

        // Truncate only on a fresh upload. Truncating a resume would delete exactly
        // the bytes we are trying to keep.
        let flags: SFTPOpenFileFlags = offset > 0 ? [.write, .create] : [.write, .create, .truncate]

        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }
        if offset > 0 {
            try handle.seek(toOffset: UInt64(offset))
        }

        let file = try await sftp.openFile(filePath: remotePath, flags: flags)
        var window = AdaptiveTransferWindow()

        do {
            progress(offset, totalBytes, window.size)

            // A *sliding* window, not a batch of windows.
            //
            // Draining the whole window before sending the next one leaves the pipe
            // empty for a full round trip every cycle. Throughput then works out at
            // `W·chunk / (W·chunk/bandwidth + RTT)` — with a window near the
            // bandwidth-delay product that is barely half the available bandwidth, and
            // reaching 95% would need a window roughly twenty times the BDP. Refilling
            // a slot the moment one completes keeps requests on the wire continuously
            // and needs only about one BDP in flight.
            var issueOffset = offset
            var nextIndexToIssue = 0
            var nextIndexToCommit = 0
            var endOfSlice: [Int: Int64] = [:]
            var completed: Set<Int> = []
            var inFlight = 0
            var reachedEndOfFile = false

            try await withThrowingTaskGroup(of: Int.self) { group in
                while true {
                    // Top up to the current window size. `window.size` is re-read every
                    // pass, so adaptive growth takes effect without draining anything.
                    // Reading the local file here, on the actor, keeps the FileHandle
                    // single-threaded — only the network writes run concurrently.
                    while inFlight < window.size, !reachedEndOfFile, !Task.isCancelled {
                        guard let data = try handle.read(upToCount: Self.chunkSize), !data.isEmpty else {
                            reachedEndOfFile = true
                            break
                        }

                        var scratch = ByteBufferAllocator().buffer(capacity: data.count)
                        scratch.writeBytes(data)
                        // Handed to the child as a `let`: capturing a mutable local in
                        // a concurrently-executing closure is an error, not a warning.
                        let buffer = scratch

                        let index = nextIndexToIssue
                        let sliceOffset = issueOffset
                        // The actual byte count, never the requested one: a short read
                        // then shifts every later slice by the same amount instead of
                        // leaving a hole.
                        issueOffset += Int64(data.count)
                        endOfSlice[index] = issueOffset
                        nextIndexToIssue += 1
                        inFlight += 1

                        group.addTask {
                            try await file.write(buffer, at: UInt64(sliceOffset))
                            return index
                        }
                    }

                    guard inFlight > 0, let finished = try await group.next() else { break }

                    inFlight -= 1
                    completed.insert(finished)

                    // Advance the confirmed offset across the contiguous prefix only.
                    // Slices finish out of order, and a checkpoint has to name a point
                    // the server holds with nothing missing behind it.
                    while completed.contains(nextIndexToCommit), let end = endOfSlice[nextIndexToCommit] {
                        let committed = end - offset
                        offset = end

                        completed.remove(nextIndexToCommit)
                        endOfSlice.removeValue(forKey: nextIndexToCommit)
                        nextIndexToCommit += 1

                        window.record(bytes: committed)
                        progress(offset, totalBytes, window.size)
                    }
                }
            }

            // Cancellation that lands after the last slice committed is not a pause —
            // the whole file is already on the server.
            if Task.isCancelled, offset < (totalBytes ?? .max) {
                try? await file.close()
                return .byteOffset(offset)
            }

            // A loop that ends before the whole file was sent is not a success. Without
            // this, a local file truncated mid-transfer — or a read error surfacing as
            // a short read — would be published as a completed upload.
            if let totalBytes, offset < totalBytes {
                throw RemoteProviderError.commandFailed(
                    "Upload ended early: sent \(offset) of \(totalBytes) bytes."
                )
            }

            try await file.close()
            return nil
        } catch {
            try? await file.close()

            // Decide on task state, not on error type. Citadel awaits an NIO promise
            // and is not cancellation-aware, so pausing rarely produces a
            // `CancellationError` — what escapes is usually a channel error from the
            // teardown. Keying off the error type alone would report every pause as a
            // permanent failure.
            if Task.isCancelled || error is CancellationError {
                return .byteOffset(offset)
            }

            if let providerError = error as? RemoteProviderError {
                throw providerError
            }
            throw RemoteProviderError.commandFailed("Upload failed: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func download(
        remotePath: String,
        to localDirectory: URL,
        resuming: TransferCheckpoint?,
        progress: @escaping TransferProgressHandler
    ) async throws -> TransferCheckpoint? {
        let sftp = try ensureConnected()

        let filename = URL(fileURLWithPath: remotePath).lastPathComponent
        let finalURL = localDirectory.appendingPathComponent(filename)
        // Partial data goes to a sidecar file. Without this, a half-finished
        // download sits in ~/Downloads under its real name looking complete, and
        // silently truncated files are far worse than an obviously unfinished one.
        let partURL = PartialDownloadFile.url(forRemotePath: remotePath, in: localDirectory)

        var totalBytes: Int64?
        if let attributes = try? await sftp.getAttributes(at: remotePath), let size = attributes.size {
            totalBytes = Int64(size)
        }

        // As with upload, the filesystem is the authority on how much we really have.
        var offset: Int64 = 0
        if case .byteOffset? = resuming, let partialSize = Self.fileSize(at: partURL) {
            offset = partialSize
        } else {
            // Starting over: drop any stale partial so we never append to it.
            try? FileManager.default.removeItem(at: partURL)
        }

        // A partial larger than the remote file means the sidecar is stale — the
        // remote file was replaced by a smaller one. Left alone, the loop below would
        // exit immediately and publish those stale bytes as a finished download.
        if let totalBytes, offset > totalBytes {
            try? FileManager.default.removeItem(at: partURL)
            offset = 0
        }

        if !FileManager.default.fileExists(atPath: partURL.path) {
            FileManager.default.createFile(atPath: partURL.path, contents: nil)
        }

        let handle = try FileHandle(forWritingTo: partURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))

        let file = try await sftp.openFile(filePath: remotePath, flags: .read)
        var window = AdaptiveTransferWindow()

        do {
            // Downloads still use a drained batch rather than a sliding window. Out of
            // order completions would have to be written at explicit offsets, which
            // breaks the invariant the resume path depends on — that the `.part` file's
            // size *is* the number of valid bytes. Worth doing, but not worth doing at
            // the same time as the upload change.
            progress(offset, totalBytes, window.size)

            while true {
                if Task.isCancelled {
                    try? handle.synchronize()
                    try? await file.close()
                    return .byteOffset(offset)
                }

                // Prefer stopping because we reached the known size over probing past
                // the end: a read at EOF is allowed to throw rather than return empty.
                if let totalBytes, offset >= totalBytes { break }

                // Plan a window of contiguous reads, clamped to the known size so we
                // never request past the end of the file.
                var plan: [(offset: Int64, length: Int)] = []
                var planned = offset

                // With no known size the window cannot be clamped to the end of the
                // file, so a full window would fire reads past EOF. Citadel returns an
                // empty buffer there, but a server that reports EOF as a status error
                // would fail an otherwise complete download. Go one at a time instead.
                let batchSize = totalBytes == nil ? 1 : window.size

                for _ in 0 ..< batchSize {
                    var length = Self.chunkSize
                    if let totalBytes {
                        let remaining = totalBytes - planned
                        if remaining <= 0 { break }
                        length = Int(min(Int64(length), remaining))
                    }
                    plan.append((planned, length))
                    planned += Int64(length)
                }

                if plan.isEmpty { break }

                // Issue the whole window at once, then put the pieces back in order.
                let results = try await withThrowingTaskGroup(
                    of: (Int, ByteBuffer).self
                ) { group -> [(Int, ByteBuffer)] in
                    for (index, item) in plan.enumerated() {
                        group.addTask {
                            let buffer = try await file.read(
                                from: UInt64(item.offset),
                                length: UInt32(item.length)
                            )
                            return (index, buffer)
                        }
                    }

                    var collected: [(Int, ByteBuffer)] = []
                    for try await result in group {
                        collected.append(result)
                    }
                    return collected.sorted { $0.0 < $1.0 }
                }

                var advanced: Int64 = 0
                var reachedEnd = false

                for (index, buffer) in results {
                    let count = buffer.readableBytes
                    if count == 0 {
                        reachedEnd = true
                        break
                    }

                    try handle.write(contentsOf: Data(buffer.readableBytesView))
                    advanced += Int64(count)
                    progress(offset + advanced, totalBytes, batchSize)

                    // SFTP may legally return fewer bytes than asked for. Everything
                    // after a short read would land at the wrong place and leave a hole
                    // in the file, so drop the rest of the window and re-request those
                    // offsets on the next pass.
                    if count < plan[index].length { break }
                }

                offset += advanced
                window.record(bytes: advanced)
                if reachedEnd || advanced == 0 { break }
            }

            try handle.synchronize()
            try await file.close()

            // Publishing a short file under the real name is precisely the corruption
            // the sidecar exists to prevent, so a download that ended early stays a
            // `.part` and is reported as a failure a resume can pick up.
            if let totalBytes, offset < totalBytes {
                throw RemoteProviderError.commandFailed(
                    "Download ended early: got \(offset) of \(totalBytes) bytes."
                )
            }

            // Only now does the file take its real name.
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.moveItem(at: partURL, to: finalURL)
            return nil
        } catch {
            // Leave the .part file in place — it is what a later resume builds on.
            try? handle.synchronize()
            try? await file.close()

            if Task.isCancelled || error is CancellationError {
                return .byteOffset(offset)
            }

            if let providerError = error as? RemoteProviderError {
                throw providerError
            }
            throw RemoteProviderError.commandFailed("Download failed: \(error.localizedDescription)")
        }
    }

    // MARK: - File operations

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

    /// Size of a local file, or `nil` if it does not exist or cannot be read.
    nonisolated private static func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return (attributes[.size] as? NSNumber)?.int64Value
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
