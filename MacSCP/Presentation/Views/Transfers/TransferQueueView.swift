import SwiftUI

struct TransferQueueView: View {
    @ObservedObject var transferManager: TransferManager
    let provider: (any RemoteFileProvider)?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.borderSoft)

            if transferManager.jobs.isEmpty {
                ContentUnavailableView {
                    Label("No Transfers", systemImage: "tray")
                        .foregroundStyle(Theme.textSecondary)
                } description: {
                    Text("Drag local files into the remote browser to upload.")
                        .foregroundStyle(Theme.textMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(transferManager.jobs) { job in
                            TransferRow(
                                job: job,
                                isConnected: provider != nil,
                                providerCanResume: canResume(job)
                            ) {
                                transferManager.pause(job)
                            } onCancel: {
                                transferManager.cancel(job)
                            } onResume: {
                                if let provider {
                                    transferManager.resume(job, provider: provider)
                                }
                            } onRemove: {
                                transferManager.remove(job)
                            }
                            .padding(.horizontal, 10)

                            Divider().overlay(Theme.borderSoft)
                        }
                    }
                }
            }
        }
        .background(Color.black.opacity(0.24))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Transfers")
                .font(Typography.heading)
                .foregroundStyle(Theme.textPrimary)

            Text(summary)
                .font(Typography.numeric)
                .foregroundStyle(Theme.textMuted)

            Spacer()

            Button {
                transferManager.clearFinished()
            } label: {
                Text("Clear Finished")
                    .font(Typography.control)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
            }
            .buttonStyle(ChromeButtonStyle())
            .disabled(!transferManager.hasFinishedJobs)
            .help("Remove completed, failed and cancelled transfers from the list")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var summary: String {
        let active = transferManager.jobs.filter { $0.status == .running || $0.status == .queued }.count
        let done = transferManager.jobs.filter(\.isFinished).count
        return "\(active) active · \(done) finished"
    }

    /// Resuming needs a live connection, so a disconnected queue reports no resume
    /// support rather than offering a button that would do nothing.
    private func canResume(_ job: TransferJob) -> Bool {
        provider?.capabilities.canResume(job.direction) ?? false
    }
}
