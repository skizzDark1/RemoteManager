import Combine
import Foundation

@MainActor
final class TransferManager: ObservableObject {
    @Published private(set) var jobs: [TransferJob] = []

    private let queue = TransferQueueActor()
    private var runningTasks: [UUID: Task<Void, Never>] = [:]

    func enqueueUpload(localURL: URL, remoteDirectory: String, profileID: UUID, provider: any RemoteFileProvider) {
        let job = TransferJob(
            profileID: profileID,
            direction: .upload,
            localURL: localURL,
            remotePath: remoteDirectory
        )
        Task {
            let jobs = await queue.enqueue(job)
            syncJobs(jobs)
            startJobIfPossible(job.id, provider: provider)
        }
    }

    func enqueueDownload(remotePath: String, localDirectory: URL, profileID: UUID, provider: any RemoteFileProvider) {
        let job = TransferJob(
            profileID: profileID,
            direction: .download,
            localURL: localDirectory,
            remotePath: remotePath
        )
        Task {
            let jobs = await queue.enqueue(job)
            syncJobs(jobs)
            startJobIfPossible(job.id, provider: provider)
        }
    }

    func pause(_ job: TransferJob) {
        runningTasks[job.id]?.cancel()
        runningTasks[job.id] = nil
        Task {
            let jobs = await queue.update(job.id) { item in
                item.status = .paused
                item.logs.append(TransferLogEntry(message: "Paused by user."))
            }
            syncJobs(jobs)
        }
    }

    func cancel(_ job: TransferJob) {
        runningTasks[job.id]?.cancel()
        runningTasks[job.id] = nil
        Task {
            let jobs = await queue.update(job.id) { item in
                item.status = .cancelled
                item.finishedAt = Date()
                item.logs.append(TransferLogEntry(message: "Cancelled by user."))
            }
            syncJobs(jobs)
        }
    }

    func resume(_ job: TransferJob, provider: any RemoteFileProvider) {
        Task {
            let jobs = await queue.update(job.id) { item in
                item.status = .queued
                item.logs.append(TransferLogEntry(message: "Queued for resume."))
            }
            syncJobs(jobs)
            startJobIfPossible(job.id, provider: provider)
        }
    }

    private func startJobIfPossible(_ id: UUID, provider: any RemoteFileProvider) {
        guard runningTasks[id] == nil else {
            return
        }

        let task = Task { [queue] in
            await MainActor.run {
                self.objectWillChange.send()
            }

            let runningJobs = await queue.update(id) { job in
                job.status = .running
                job.startedAt = Date()
                job.progress = max(job.progress, 0.05)
                job.logs.append(TransferLogEntry(message: "Transfer started."))
            }
            syncJobs(runningJobs)

            do {
                guard let job = await queue.job(with: id) else { return }

                switch job.direction {
                case .upload:
                    try await provider.upload(localURL: job.localURL, to: job.remotePath)
                case .download:
                    try await provider.download(remotePath: job.remotePath, to: job.localURL)
                }

                try Task.checkCancellation()

                let completedJobs = await queue.update(id) { job in
                    job.status = .completed
                    job.progress = 1
                    job.finishedAt = Date()
                    job.logs.append(TransferLogEntry(message: "Transfer completed."))
                }
                syncJobs(completedJobs)
            } catch is CancellationError {
                let pausedJobs = await queue.update(id) { job in
                    if job.status != .cancelled {
                        job.status = .paused
                        job.logs.append(TransferLogEntry(message: "Transfer interrupted."))
                    }
                }
                syncJobs(pausedJobs)
            } catch {
                let failedJobs = await queue.update(id) { job in
                    job.status = .failed
                    job.finishedAt = Date()
                    job.errorMessage = error.localizedDescription
                    job.logs.append(TransferLogEntry(message: "Failed: \(error.localizedDescription)"))
                }
                syncJobs(failedJobs)
            }

            await MainActor.run {
                self.runningTasks[id] = nil
            }
        }

        runningTasks[id] = task
    }

    private func syncJobs(_ jobs: [TransferJob]) {
        self.jobs = jobs.sorted { $0.createdAt < $1.createdAt }
    }
}
