import SwiftUI

struct TransferRow: View {
    let job: TransferJob
    let onPause: () -> Void
    let onCancel: () -> Void
    let onResume: () -> Void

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

                ProgressView(value: job.progress)

                Text(lastLogMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Pause", action: onPause)
                .disabled(job.status != .running && job.status != .queued)
            Button("Resume", action: onResume)
                .disabled(job.status != .paused && job.status != .failed)
            Button("Cancel", role: .destructive, action: onCancel)
                .disabled(job.status == .completed || job.status == .cancelled)
        }
        .padding(.vertical, 4)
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
