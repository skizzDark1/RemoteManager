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
}
