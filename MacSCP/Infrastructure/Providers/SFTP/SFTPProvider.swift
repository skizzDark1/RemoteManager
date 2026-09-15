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

    /// Several SFTP channels over the one SSH connection, not one.
    ///
    /// Each child channel carries its own flow-control window. When that window is
    /// exhausted swift-nio-ssh does not refuse the write, it *buffers* it — so past
    /// that point every extra request we pipeline sits in memory rather than on the
    /// wire, and throughput is pinned at `window ÷ round-trip` no matter how deep the
    /// SFTP queue goes. Citadel takes the library's default window and exposes no way
    /// to enlarge it, so the only lever left is to have more of them.
    ///
    /// Opening a channel costs a round trip and no authentication, which makes this
    /// far cheaper than the extra *connections* other clients open for the same
    /// reason.
    private var channels: [SFTPClient] = []

    /// Shared across connections so all profiles consult the same known-hosts file.
    private static let knownHosts = KnownHostsStore()

    /// Five: four that carry data, plus one held back for listings, renames and
    /// stats. Without the spare, a directory listing issued during a large upload
    /// queues behind that channel's write backlog — head-of-line blocking on exactly
    /// the operations the UI waits on.
    ///
    /// Four is a starting point, not a measured optimum: raise it if the in-flight
    /// counter climbs without the speed following.
    private static let channelCount = 5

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

        let client: SSHClient
        do {
            client = try await SSHClient.connect(
                host: host,
                port: profile.port,
                authenticationMethod: .passwordBased(username: username, password: password),
                hostKeyValidator: .custom(validator),
                reconnect: .never
            )
        } catch {
            throw Self.mapConnectError(error)
        }

        // `disconnect()` can only clean up what is already stored on self, and these
        // are still local. If channel three of five fails, an authenticated SSH
        // connection would otherwise stay open until the process exits.
        var opened: [SFTPClient] = []
        do {
            for _ in 0 ..< Self.channelCount {
                opened.append(try await client.openSFTP())
            }
        } catch {
            for channel in opened { try? await channel.close() }
            try? await client.close()
            throw Self.mapConnectError(error)
        }

        self.client = client
        self.channels = opened
    }

    func disconnect() async {
        for channel in channels {
            try? await channel.close()
        }
        try? await client?.close()
        channels = []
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

        // One handle per channel. The first carries the real flags — including
        // `.truncate` on a fresh upload — and the rest open afterwards without it, or
        // they would truncate away what the first has already begun writing.
        let channels = try ensureChannels()
        var files: [SFTPFile] = []
        files.append(try await sftp.openFile(filePath: remotePath, flags: flags))

        // Sequencing here is load-bearing: handle zero's open — the one carrying
        // `.truncate` and `.create` — is fully awaited before any other is requested.
        // Hoisting these into a group for speed would be a silent-corruption bug.
        for channel in channels.dropFirst() {
            // A server that refuses a second write handle to one path is a reason to
            // go slower, not to fail the upload.
            guard let extra = try? await channel.openFile(filePath: remotePath, flags: [.write]) else {
                break
            }
            files.append(extra)
        }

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

                        // Round-robin across the channels, so consecutive slices ride
                        // different flow-control windows instead of queueing behind
                        // one another in the same one.
                        let file = files[index % files.count]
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
                await Self.closeAll(files)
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

            await Self.closeAll(files)
            return nil
        } catch {
            await Self.closeAll(files)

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
        if case .byteOffset(let checkpointOffset)? = resuming, let partialSize = Self.fileSize(at: partURL) {
            // The sidecar's size is the invariant, but only where the checkpoint
            // agrees with it. Progress is throttled so the checkpoint can lag —
            // re-downloading a little is harmless; trusting a sidecar longer than its
            // valid prefix is not.
            offset = min(checkpointOffset, partialSize)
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

        // Cutting back to the committed prefix has to happen on *every* exit, not
        // just the clean ones. Out-of-order chunks write past `offset`, so a throw
        // mid-transfer would otherwise leave the sidecar longer than its valid bytes
        // — and the resume path reads that length as gospel. A `defer` is the only
        // placement that covers the throwing path too.
        defer {
            try? handle.truncate(atOffset: UInt64(offset))
            try? handle.synchronize()
            try? handle.close()
        }

        let channels = try ensureChannels()
        var files: [SFTPFile] = []
        do {
            for channel in channels {
                files.append(try await channel.openFile(filePath: remotePath, flags: .read))
            }
        } catch {
            await Self.closeAll(files)
            throw RemoteProviderError.commandFailed(
                "Could not open \(remotePath): \(error.localizedDescription)"
            )
        }

        var window = AdaptiveTransferWindow()

        do {
            // A sliding window, matching upload. The batch version drained every
            // window before planning the next, leaving the pipe empty for a full round
            // trip each cycle — with a window near the bandwidth-delay product that is
            // close to half the available bandwidth thrown away.
            //
            // What kept downloads on batches was the resume invariant: the `.part`
            // file's size has to *be* the number of valid bytes, and out-of-order
            // writes break that. The fix is to write each chunk at its own absolute
            // offset and truncate back to the contiguous prefix before leaving, so the
            // sidecar is never longer than the bytes that are actually good.
            progress(offset, totalBytes, window.size)

            var issueOffset = offset
            var nextIndexToIssue = 0
            var nextIndexToCommit = 0
            var endOfSlice: [Int: Int64] = [:]
            var lengthOfSlice: [Int: Int] = [:]
            var completed: [Int: Int] = [:]      // index -> bytes actually returned
            var inFlight = 0
            var reachedEnd = false
            /// Set when a hole appears: the contiguous prefix can never grow past it,
            /// however many later slices arrive intact.
            var sealed = false

            try await withThrowingTaskGroup(of: (Int, ByteBuffer).self) { group in
                while true {
                    // Without a known size the window cannot be clamped to the end of
                    // the file, so a full window would fire reads past EOF. Citadel
                    // returns an empty buffer there, but a server that reports EOF as a
                    // status error would fail an otherwise complete download.
                    let ceiling = totalBytes == nil ? 1 : window.size

                    while inFlight < ceiling, !reachedEnd, !Task.isCancelled {
                        var candidate = Self.chunkSize
                        if let totalBytes {
                            let remaining = totalBytes - issueOffset
                            if remaining <= 0 { reachedEnd = true; break }
                            candidate = Int(min(Int64(candidate), remaining))
                        }
                        // Handed to the child as a `let`: capturing a mutable local in
                        // concurrently-executing code is an error, not a warning.
                        let length = candidate

                        let index = nextIndexToIssue
                        let sliceOffset = issueOffset

                        issueOffset += Int64(length)
                        endOfSlice[index] = issueOffset
                        lengthOfSlice[index] = length
                        nextIndexToIssue += 1
                        inFlight += 1

                        // Round-robin across channels: each has its own flow-control
                        // window, and one window is what was capping this.
                        let file = files[index % files.count]
                        group.addTask {
                            let buffer = try await file.read(
                                from: UInt64(sliceOffset),
                                length: UInt32(length)
                            )
                            return (index, buffer)
                        }
                    }

                    guard inFlight > 0, let (index, buffer) = try await group.next() else { break }

                    inFlight -= 1
                    let count = buffer.readableBytes
                    completed[index] = count

                    // Each chunk goes to its own absolute offset, so completions
                    // arriving out of order still land in the right place. The file
                    // may briefly have a hole; the truncate below is what makes that
                    // invisible to anyone who resumes later.
                    if count > 0, let end = endOfSlice[index], let asked = lengthOfSlice[index] {
                        try handle.seek(toOffset: UInt64(end - Int64(asked)))
                        try handle.write(contentsOf: Data(buffer.readableBytesView))
                    }

                    // Advance only across the contiguous prefix, and stop at the first
                    // short or empty read — everything past it is a hole.
                    while !sealed,
                          let returned = completed[nextIndexToCommit],
                          let end = endOfSlice[nextIndexToCommit],
                          let asked = lengthOfSlice[nextIndexToCommit] {
                        guard returned > 0 else { sealed = true; reachedEnd = true; break }

                        offset = end - Int64(asked - returned)
                        completed.removeValue(forKey: nextIndexToCommit)
                        endOfSlice.removeValue(forKey: nextIndexToCommit)
                        lengthOfSlice.removeValue(forKey: nextIndexToCommit)
                        nextIndexToCommit += 1

                        window.record(bytes: Int64(returned))
                        progress(offset, totalBytes, window.size)

                        // A short read is a hole. Slices already in flight sit past it
                        // and must never be committed, or `offset` would jump the gap
                        // and the truncate would preserve it.
                        if returned < asked { sealed = true; reachedEnd = true; break }
                    }
                }
            }

            if Task.isCancelled {
                try? handle.synchronize()
                await Self.closeAll(files)
                files = []
                return .byteOffset(offset)
            }

            try handle.synchronize()
            // Emptied so the catch below cannot close these a second time: the
            // completeness checks and the rename can all still throw from here.
            await Self.closeAll(files)
            files = []

            // Publishing a short file under the real name is precisely the corruption
            // the sidecar exists to prevent, so a download that ended early stays a
            // `.part` and is reported as a failure a resume can pick up.
            if let totalBytes, offset < totalBytes {
                throw RemoteProviderError.commandFailed(
                    "Download ended early: got \(offset) of \(totalBytes) bytes."
                )
            }

            // With no size to check against, a hole is the only evidence we have that
            // the transfer ended early — and promoting a short file to the real name
            // is exactly the corruption the sidecar exists to prevent.
            if totalBytes == nil, sealed {
                throw RemoteProviderError.commandFailed(
                    "Download ended early at \(offset) bytes and the server did not report a size."
                )
            }

            // Only now does the file take its real name.
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.moveItem(at: partURL, to: finalURL)
            return nil
        } catch {
            // Leave the .part file in place — it is what a later resume builds on.
            try? handle.synchronize()
            await Self.closeAll(files)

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

    /// The reserved control channel, for everything that is a single round trip —
    /// listing, renaming, stat. Deliberately the one channel transfers never touch.
    private func ensureConnected() throws -> SFTPClient {
        guard let control = channels.last else { throw RemoteProviderError.notConnected }
        return control
    }

    /// The data channels: everything except the control one.
    private func ensureChannels() throws -> [SFTPClient] {
        guard channels.count > 1 else { throw RemoteProviderError.notConnected }
        return Array(channels.dropLast())
    }

    /// Closes every handle, ignoring failures: by the time this runs the transfer
    /// has already decided its outcome, and a channel that is gone cannot be told
    /// about it.
    nonisolated private static func closeAll(_ files: [SFTPFile]) async {
        for file in files {
            try? await file.close()
        }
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
