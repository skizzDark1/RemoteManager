import SwiftUI

struct TransferRow: View {
    let job: TransferJob
    /// Whether a provider is available to act on this job at all.
    let isConnected: Bool
    /// Whether that provider can *continue* this job rather than start it over.
    /// Not every protocol can: WebDAV has no standard resumable upload.
    let providerCanResume: Bool
    let onPause: () -> Void
    let onCancel: () -> Void
    let onResume: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.direction == .upload ? "arrow.up.circle" : "arrow.down.circle")
                .foregroundStyle(job.direction == .upload ? .green : .blue)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(job.displayName)
                        .font(.callout.weight(.medium))
                    Text(job.status.rawValue.capitalized)
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(statusColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(statusColor)
                }

                progressBar

                Text(detailParts.joined(separator: "  ·  "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }

            Spacer()

            Button("Pause", action: onPause)
                .disabled(!canPause)
            Button(resumeTitle, action: onResume)
                .disabled(!canResume)
            Button("Cancel", role: .destructive, action: onCancel)
                .disabled(job.status == .completed || job.status == .cancelled)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(removeHelp)
        }
        .padding(.vertical, 4)
    }

    /// An unknown total means we genuinely don't know how far along we are — show an
    /// indeterminate bar rather than a percentage we made up, and no bar at all once
    /// the job has stopped (a fixed empty bar would read as "nothing happened", which
    /// is wrong after megabytes have moved).
    @ViewBuilder
    private var progressBar: some View {
        if job.totalBytes == nil {
            if job.status == .running {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        } else {
            ProgressView(value: job.progress)
        }
    }

    private var canPause: Bool {
        job.status == .running || job.status == .queued
    }

    /// Needs a live connection as well as a stopped job: without a provider the
    /// action is a no-op, and a button that does nothing is worse than a disabled
    /// one. Note this gates on *connected*, not on resumability — restarting from
    /// scratch is always possible, it just isn't a resume.
    private var canResume: Bool {
        (job.status == .paused || job.status == .failed) && isConnected
    }

    /// "Resume" only when it is honest: there has to be a checkpoint *and* a provider
    /// able to act on it. Otherwise the button restarts, and says so.
    private var resumeTitle: String {
        job.isResumable && providerCanResume ? "Resume" : "Restart"
    }

    /// Numbers first, prose last. While a transfer is moving, "7,2 MB of 2,71 GB ·
    /// 12,4 MB/s · 3m 42s left" tells the user everything; the log line only earns
    /// its space once the transfer has stopped and the reason matters.
    private var detailParts: [String] {
        var parts: [String] = []

        if job.bytesTransferred > 0 {
            parts.append(job.byteSummary)
        }
        if let speed = job.speedSummary {
            parts.append(speed)
        }
        if let eta = job.etaSummary {
            parts.append(eta)
        }
        if let window = job.windowSummary {
            parts.append(window)
        }
        if job.status != .running || parts.isEmpty {
            parts.append(lastLogMessage)
        }

        return parts
    }

    /// Says plainly that removing an active transfer stops it, so the X is never a
    /// surprise.
    private var removeHelp: String {
        job.isFinished ? "Remove from queue" : "Stop and remove from queue"
    }

    private var lastLogMessage: String {
        job.logs.last?.message ?? "\(job.direction.rawValue.capitalized) queued for \(job.remotePath)"
    }

    private var statusColor: Color {
        switch job.status {
        case .queued:
            .secondary
        case .running:
            .accentColor
        case .paused:
            .orange
        case .completed:
            .green
        case .failed:
            .red
        case .cancelled:
            .gray
        }
    }
}
