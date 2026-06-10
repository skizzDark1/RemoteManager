import Foundation

enum TransferDirection: String, Codable {
    case upload
    case download
}

enum TransferStatus: String, Codable {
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
    var progress: Double = 0
    var createdAt: Date = Date()
    var startedAt: Date?
    var finishedAt: Date?
    var errorMessage: String?
    var logs: [TransferLogEntry] = []

    var displayName: String {
        switch direction {
        case .upload:
            localURL.lastPathComponent
        case .download:
            URL(fileURLWithPath: remotePath).lastPathComponent
        }
    }
}
