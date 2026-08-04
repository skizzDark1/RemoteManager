import Foundation

enum TransferDirection: String, Codable, Sendable {
    case upload
    case download
}

enum TransferStatus: String, Codable, Sendable {
    case queued
    case running
    case paused
    case completed
    case failed
    case cancelled
}

struct TransferLogEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var date: Date = Date()
    var message: String
}

struct TransferJob: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var profileID: UUID
    var direction: TransferDirection
    var localURL: URL
    var remotePath: String
    var status: TransferStatus = .queued
    var createdAt: Date = Date()
    var startedAt: Date?
    var finishedAt: Date?
    var errorMessage: String?
    var logs: [TransferLogEntry] = []

    /// Bytes confirmed written so far. Survives a pause, and is what the resume
    /// point is derived from when the provider has no better idea.
    var bytesTransferred: Int64 = 0

    /// Total size, when the protocol can tell us up front. `nil` means unknown,
    /// which the UI shows as an indeterminate bar rather than a wrong percentage.
    var totalBytes: Int64?

    /// Where to pick up from. Set when a transfer is paused or fails part-way;
    /// `nil` means the next attempt starts from zero.
    var checkpoint: TransferCheckpoint?

    /// Throughput of the attempt currently running, averaged over the last second.
    /// Cleared whenever the job stops, so a paused job never shows a stale speed.
    var bytesPerSecond: Double?

    /// How many requests the provider is keeping on the wire.
    ///
    /// Shown in the UI on purpose. On a high-latency link this is the number that
    /// decides throughput, and having to infer it from the outside is how an
    /// afternoon disappears into guessing.
    var requestsInFlight: Int = 0

    /// Real progress, derived from bytes rather than guessed.
    ///
    /// This used to be a stored property that jumped from 0.05 to 1.0, which meant
    /// the bar told the user nothing between "started" and "done".
    var progress: Double {
        guard let totalBytes, totalBytes > 0 else {
            return status == .completed ? 1 : 0
        }
        return min(1, max(0, Double(bytesTransferred) / Double(totalBytes)))
    }

    /// True when the next attempt would continue rather than start over.
    var isResumable: Bool { checkpoint != nil }

    /// True once the job has stopped for good and nothing further will happen to it
    /// on its own.
    ///
    /// `paused` is deliberately not included: a paused job is waiting for the user,
    /// not done with, and sweeping it away with "Clear Finished" would silently throw
    /// away a resume point.
    var isFinished: Bool {
        switch status {
        case .completed, .failed, .cancelled: true
        case .queued, .running, .paused: false
        }
    }

    var displayName: String {
        switch direction {
        case .upload:
            localURL.lastPathComponent
        case .download:
            URL(fileURLWithPath: remotePath).lastPathComponent
        }
    }

    /// e.g. "4,2 MB of 18,1 MB" — or just the amount moved when the total is unknown.
    var byteSummary: String {
        let done = ByteCountFormatter.string(fromByteCount: bytesTransferred, countStyle: .file)
        guard let totalBytes, totalBytes > 0 else { return done }
        let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        return "\(done) of \(total)"
    }

    /// e.g. "12,4 MB/s". `nil` unless a transfer is actually moving.
    var speedSummary: String? {
        guard status == .running, let bytesPerSecond, bytesPerSecond > 0 else { return nil }
        let rate = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file)
        return "\(rate)/s"
    }

    /// e.g. "16 in flight" — how deep the request pipeline currently is.
    var windowSummary: String? {
        guard status == .running, requestsInFlight > 0 else { return nil }
        return "\(requestsInFlight) in flight"
    }

    /// e.g. "3m 42s left". Needs a known total and a live rate, so it stays absent
    /// rather than showing a wild guess in the first second of a transfer.
    var etaSummary: String? {
        guard status == .running,
              let totalBytes,
              let bytesPerSecond, bytesPerSecond > 0
        else { return nil }

        let remaining = totalBytes - bytesTransferred
        guard remaining > 0 else { return nil }

        let seconds = Double(remaining) / bytesPerSecond
        // A rate that has momentarily collapsed can produce an absurd estimate;
        // showing nothing beats showing "14h left" for a two-minute upload.
        guard seconds.isFinite, seconds < 24 * 60 * 60 else { return nil }

        let total = Int(seconds)
        switch total {
        case ..<60:
            return "\(total)s left"
        case ..<3600:
            return "\(total / 60)m \(total % 60)s left"
        default:
            return "\(total / 3600)h \((total % 3600) / 60)m left"
        }
    }
}
