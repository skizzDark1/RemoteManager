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
            badge

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    Text(job.displayName)
                        .font(Typography.rowStrong)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    statusPill
                }

                progressBar

                Text(detailParts.joined(separator: "   ·   "))
                    .font(Typography.numeric)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                pillButton("Pause", action: onPause, enabled: canPause)
                pillButton(resumeTitle, action: onResume, enabled: canResume)
                pillButton("✕", action: onRemove, enabled: true, help: removeHelp)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 4)
    }

    // MARK: - Pieces

    /// Direction as a glyph first, colour second — the arrow is what carries the
    /// meaning for anyone who can't separate the two hues.
    private var badge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(tint.opacity(0.13))
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
            Image(systemName: badgeSymbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
        }
        .frame(width: 26, height: 26)
    }

    private var statusPill: some View {
        Text(job.status.rawValue.uppercased())
            .font(Typography.label)
            .tracking(0.4)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }

    /// An unknown total means we genuinely don't know how far along we are — show an
    /// indeterminate bar rather than a percentage we made up, and no bar at all once
    /// the job has stopped.
    @ViewBuilder
    private var progressBar: some View {
        if job.totalBytes == nil {
            if job.status == .running {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(tint)
                    .frame(height: 4)
            }
        } else {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.surfaceHigh)
                    Capsule()
                        .fill(tint)
                        .frame(width: max(0, geo.size.width * job.progress))
                }
            }
            .frame(height: 4)
        }
    }

    private func pillButton(
        _ title: String,
        action: @escaping () -> Void,
        enabled: Bool,
        help: String? = nil
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typography.control)
                .padding(.horizontal, 9)
                .frame(height: 24)
        }
        .buttonStyle(ChromeButtonStyle())
        .disabled(!enabled)
        .help(help ?? "")
    }

    // MARK: - Derived

    private var tint: Color {
        switch job.status {
        case .completed: Theme.good
        case .failed:    Theme.bad
        case .cancelled: Theme.textMuted
        default:         Theme.tint(for: job.direction)
        }
    }

    private var badgeSymbol: String {
        switch job.status {
        case .completed: "checkmark"
        case .failed:    "exclamationmark.triangle"
        case .cancelled: "xmark"
        default:         job.direction == .upload ? "arrow.up" : "arrow.down"
        }
    }

    private var canPause: Bool {
        job.status == .running || job.status == .queued
    }

    /// Gates on *connected*, not on resumability — restarting from scratch is always
    /// possible, it just isn't a resume.
    private var canResume: Bool {
        (job.status == .paused || job.status == .failed) && isConnected
    }

    /// "Resume" only when it is honest: there has to be a checkpoint *and* a provider
    /// able to act on it.
    private var resumeTitle: String {
        job.isResumable && providerCanResume ? "Resume" : "Restart"
    }

    private var removeHelp: String {
        job.isFinished ? "Remove from queue" : "Stop and remove from queue"
    }

    /// Numbers first, prose last. While a transfer is moving the figures say
    /// everything; the log line only earns its space once it has stopped.
    private var detailParts: [String] {
        var parts: [String] = []

        if job.bytesTransferred > 0 { parts.append(job.byteSummary) }
        if let speed = job.speedSummary { parts.append(speed) }
        if let eta = job.etaSummary { parts.append(eta) }
        if let window = job.windowSummary { parts.append(window) }
        if job.status != .running || parts.isEmpty { parts.append(lastLogMessage) }

        return parts
    }

    private var lastLogMessage: String {
        job.logs.last?.message ?? "\(job.direction.rawValue.capitalized) queued for \(job.remotePath)"
    }
}
