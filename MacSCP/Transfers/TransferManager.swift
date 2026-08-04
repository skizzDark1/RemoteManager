import Combine
import Foundation

@MainActor
final class TransferManager: ObservableObject {
    @Published private(set) var jobs: [TransferJob] = []

    private let queue = TransferQueueActor()
    private var runningTasks: [UUID: Task<Void, Never>] = [:]

    /// Live counters for the transfers currently in flight, written by the providers
    /// and read by `ticker`.
    private var progressBoxes: [UUID: TransferProgressBox] = [:]

    /// Drives progress updates on the main actor's own schedule. Runs only while
    /// something is actually transferring.
    private var ticker: Task<Void, Never>?

    /// ~7 refreshes a second. Smooth to the eye and nowhere near enough work to
    /// matter, regardless of how fast the transfer itself is going.
    private static let tickInterval: UInt64 = 150_000_000

    // MARK: - Enqueueing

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

    // MARK: - User actions

    /// Asks the running transfer to stop. The job's final status and checkpoint are
    /// recorded by the running task itself, once the provider has reported where it
    /// actually stopped — setting `.paused` here would be guessing at the offset.
    func pause(_ job: TransferJob) {
        guard let task = runningTasks[job.id] else {
            // Nothing in flight — it was queued but never started.
            Task {
                let jobs = await queue.update(job.id) { item in
                    guard item.status == .queued else { return }
                    item.status = .paused
                    item.logs.append(TransferLogEntry(message: "Paused by user."))
                }
                syncJobs(jobs)
            }
            return
        }

        Task {
            let jobs = await queue.update(job.id) { item in
                item.logs.append(TransferLogEntry(message: "Pausing…"))
            }
            syncJobs(jobs)
        }
        task.cancel()
    }

    func cancel(_ job: TransferJob) {
        runningTasks[job.id]?.cancel()
        Task {
            let jobs = await queue.update(job.id) { item in
                item.status = .cancelled
                item.finishedAt = Date()
                item.bytesPerSecond = nil
                // A cancelled transfer is not meant to be picked up again.
                item.checkpoint = nil
                item.logs.append(TransferLogEntry(message: "Cancelled by user."))
            }
            syncJobs(jobs)
        }
    }

    /// True when there is anything for "Clear Finished" to do.
    var hasFinishedJobs: Bool {
        jobs.contains { $0.isFinished }
    }

    /// True while something is still moving or waiting to move.
    var hasActiveJobs: Bool {
        jobs.contains { $0.status == .running || $0.status == .queued }
    }

    /// Pauses everything in flight and waits for the providers to actually let go.
    ///
    /// Tearing the SSH connection down while writes are outstanding would surface as
    /// a pile of channel errors, and the user would lose their resume points to what
    /// looks like a crash. Pausing first records a checkpoint for each job; waiting
    /// means the connection closes only once nothing is using it.
    func pauseAllAndWait() async {
        let active = jobs.filter { $0.status == .running || $0.status == .queued }
        guard !active.isEmpty else { return }

        let unwinding = active.compactMap { runningTasks[$0.id] }
        for job in active {
            pause(job)
        }
        for task in unwinding {
            await task.value
        }
    }

    /// Takes one job out of the queue. If it is still active it is cancelled first,
    /// because leaving a transfer running with no row to control it is worse than
    /// stopping it.
    func remove(_ job: TransferJob) {
        let unwinding = runningTasks[job.id]
        unwinding?.cancel()
        runningTasks[job.id] = nil
        progressBoxes[job.id] = nil

        Task {
            // Drop the row straight away so the click feels immediate — a cancelled
            // window can take a moment to drain.
            let jobs = await queue.remove(job.id)
            syncJobs(jobs)

            // Only touch the file once the provider has actually let go of it.
            await unwinding?.value
            discardPartialFile(for: job)
        }
    }

    /// Clears every job that has stopped for good, leaving anything still running or
    /// paused alone.
    func clearFinished() {
        let removed = jobs.filter(\.isFinished)
        guard !removed.isEmpty else { return }

        Task {
            let jobs = await queue.removeFinished()
            syncJobs(jobs)
            for job in removed {
                discardPartialFile(for: job)
            }
        }
    }

    /// Removes the sidecar of a download that will never be resumed now that its job
    /// is gone. Without this, every abandoned download leaves a `.part` file in the
    /// user's Downloads folder with nothing left that knows how to finish it.
    private func discardPartialFile(for job: TransferJob) {
        guard job.direction == .download, job.status != .completed else { return }
        let partURL = PartialDownloadFile.url(forRemotePath: job.remotePath, in: job.localURL)
        try? FileManager.default.removeItem(at: partURL)
    }

    func resume(_ job: TransferJob, provider: any RemoteFileProvider) {
        // The paused task publishes `.paused` to the UI just before it releases its
        // slot in `runningTasks`, so a fast click can arrive while the old task is
        // still unwinding. Wait it out instead of letting `startJobIfPossible`
        // silently reject the request and leave the job stuck in `.queued`.
        let unwinding = runningTasks[job.id]

        Task {
            await unwinding?.value

            let jobs = await queue.update(job.id) { item in
                let continuing = item.checkpoint != nil
                item.status = .queued
                item.errorMessage = nil
                item.logs.append(
                    TransferLogEntry(message: continuing ? "Queued to resume." : "Queued to restart.")
                )
                if !continuing {
                    item.bytesTransferred = 0
                }
            }
            syncJobs(jobs)
            startJobIfPossible(job.id, provider: provider)
        }
    }

    // MARK: - Execution

    private func startJobIfPossible(_ id: UUID, provider: any RemoteFileProvider) {
        guard runningTasks[id] == nil else { return }

        let box = TransferProgressBox()
        progressBoxes[id] = box
        startTicker()

        let task = Task { [weak self] in
            guard let self else { return }

            // Every exit path below has to release both slots. Without this, an early
            // return leaves a dead entry in `runningTasks` and the guard above then
            // rejects every future resume for this id — silently, forever.
            defer {
                self.runningTasks[id] = nil
                self.progressBoxes[id] = nil
            }

            // Only a job that is still queued may be started. `pause` or `cancel` can
            // land while the enqueueing task is suspended, and forcing `.running` here
            // would transfer a file the user already told us to stop.
            let runningJobs = await self.queue.update(id) { job in
                guard job.status == .queued else { return }
                job.status = .running
                job.startedAt = Date()
                job.logs.append(
                    TransferLogEntry(message: job.checkpoint != nil ? "Resuming transfer." : "Transfer started.")
                )
            }
            self.syncJobs(runningJobs)

            guard let job = await self.queue.job(with: id), job.status == .running else { return }

            // Just two integer stores per chunk. No Task, no actor hop, nothing that
            // can queue up behind the transfer — see TransferProgressBox for why that
            // matters.
            let onProgress: TransferProgressHandler = { bytes, total, requests in
                box.record(bytesTransferred: bytes, totalBytes: total, requestsInFlight: requests)
            }

            do {
                let checkpoint: TransferCheckpoint?
                switch job.direction {
                case .upload:
                    checkpoint = try await provider.upload(
                        localURL: job.localURL,
                        to: job.remotePath,
                        resuming: job.checkpoint,
                        progress: onProgress
                    )
                case .download:
                    checkpoint = try await provider.download(
                        remotePath: job.remotePath,
                        to: job.localURL,
                        resuming: job.checkpoint,
                        progress: onProgress
                    )
                }

                if let checkpoint {
                    // Interrupted rather than finished: the provider handed back the
                    // point to continue from.
                    await self.finishInterrupted(id, checkpoint: checkpoint)
                } else {
                    await self.finishCompleted(id)
                }
            } catch {
                await self.finishFailed(id, error: error, canResume: provider.capabilities.canResume(job.direction))
            }
        }

        runningTasks[id] = task
    }

    // MARK: - Progress ticker

    private func startTicker() {
        guard ticker == nil else { return }

        ticker = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: TransferManager.tickInterval)
                guard let self, !self.progressBoxes.isEmpty else { break }
                await self.publishLiveProgress()
            }
            self?.ticker = nil
        }
    }

    /// Copies the providers' live counters into the published job list. The only
    /// place running transfers move the progress numbers.
    private func publishLiveProgress() async {
        var latest: [TransferJob]?

        for (id, box) in progressBoxes {
            let snapshot = box.snapshot()
            latest = await queue.update(id) { job in
                // A job that has reached a terminal state owns its own final numbers.
                guard job.status == .running else { return }
                job.bytesTransferred = snapshot.bytesTransferred
                job.totalBytes = snapshot.totalBytes
                job.bytesPerSecond = snapshot.bytesPerSecond
                job.requestsInFlight = snapshot.requestsInFlight
            }
        }

        if let latest {
            syncJobs(latest)
        }
    }

    // MARK: - Terminal states

    private func finishCompleted(_ id: UUID) async {
        let jobs = await queue.update(id) { job in
            // A cancel that landed in the transfer's final moments still wins.
            // Otherwise the user sees a job they cancelled reported as successful.
            guard job.status != .cancelled else { return }
            job.status = .completed
            job.finishedAt = Date()
            job.checkpoint = nil
            job.bytesPerSecond = nil
            if let total = job.totalBytes { job.bytesTransferred = total }
            job.logs.append(TransferLogEntry(message: "Transfer completed."))
        }
        syncJobs(jobs)
    }

    private func finishInterrupted(_ id: UUID, checkpoint: TransferCheckpoint) async {
        let jobs = await queue.update(id) { job in
            // A cancel that landed while the provider was winding down wins: the user
            // asked for the job to go away, not to be resumable.
            guard job.status != .cancelled else { return }
            job.status = .paused
            job.checkpoint = checkpoint
            job.bytesPerSecond = nil
            if case .byteOffset(let offset) = checkpoint {
                job.bytesTransferred = offset
            }
            job.logs.append(TransferLogEntry(message: "Paused — \(job.byteSummary) transferred."))
        }
        syncJobs(jobs)
        await cleanUpIfCancelled(id)
    }

    private func finishFailed(_ id: UUID, error: Error, canResume: Bool) async {
        let jobs = await queue.update(id) { job in
            guard job.status != .cancelled else { return }
            job.status = .failed
            job.finishedAt = Date()
            job.errorMessage = error.localizedDescription
            job.bytesPerSecond = nil
            // Keep a resume point where the protocol supports one, so a dropped
            // connection doesn't cost the bytes already moved.
            if canResume, job.bytesTransferred > 0 {
                job.checkpoint = .byteOffset(job.bytesTransferred)
            }
            job.logs.append(TransferLogEntry(message: "Failed: \(error.localizedDescription)"))
        }
        syncJobs(jobs)
        await cleanUpIfCancelled(id)
    }

    /// Removes the sidecar file left behind by a cancelled download. Runs only after
    /// the provider's task has finished, so nothing still holds the handle.
    private func cleanUpIfCancelled(_ id: UUID) async {
        guard let job = await queue.job(with: id), job.status == .cancelled, job.direction == .download else {
            return
        }
        let partURL = PartialDownloadFile.url(forRemotePath: job.remotePath, in: job.localURL)
        try? FileManager.default.removeItem(at: partURL)
    }

    private func syncJobs(_ jobs: [TransferJob]) {
        self.jobs = jobs.sorted { $0.createdAt < $1.createdAt }
    }
}
