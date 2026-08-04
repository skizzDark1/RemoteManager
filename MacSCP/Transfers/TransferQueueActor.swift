import Foundation

actor TransferQueueActor {
    private var jobs: [TransferJob] = []

    func enqueue(_ job: TransferJob) -> [TransferJob] {
        jobs.append(job)
        return jobs
    }

    func allJobs() -> [TransferJob] {
        jobs
    }

    func job(with id: UUID) -> TransferJob? {
        jobs.first { $0.id == id }
    }

    func nextQueuedJobID() -> UUID? {
        jobs.first { $0.status == .queued }?.id
    }

    func update(_ id: UUID, mutate: (inout TransferJob) -> Void) -> [TransferJob] {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else {
            return jobs
        }
        mutate(&jobs[index])
        return jobs
    }

    /// Drops one job. A no-op if it is already gone, which keeps a removal racing a
    /// transfer's own terminal update harmless.
    func remove(_ id: UUID) -> [TransferJob] {
        jobs.removeAll { $0.id == id }
        return jobs
    }

    /// Drops every job that has stopped for good. The predicate lives on
    /// `TransferJob` rather than being passed in, so "finished" means the same thing
    /// here as it does to the button that enables the action.
    func removeFinished() -> [TransferJob] {
        jobs.removeAll(where: \.isFinished)
        return jobs
    }
}
