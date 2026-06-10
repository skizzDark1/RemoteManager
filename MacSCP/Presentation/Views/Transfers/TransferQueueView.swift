import SwiftUI

struct TransferQueueView: View {
    @ObservedObject var transferManager: TransferManager
    let provider: (any RemoteFileProvider)?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Transfer Queue")
                    .font(.headline)
                Spacer()
                Text("\(transferManager.jobs.count) jobs")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if transferManager.jobs.isEmpty {
                ContentUnavailableView("No Transfers", systemImage: "tray", description: Text("Drag local files into the remote browser to upload."))
            } else {
                List {
                    ForEach(transferManager.jobs) { job in
                        TransferRow(job: job) {
                            transferManager.pause(job)
                        } onCancel: {
                            transferManager.cancel(job)
                        } onResume: {
                            if let provider {
                                transferManager.resume(job, provider: provider)
                            }
                        }
                    }
                }
            }
        }
    }
}
