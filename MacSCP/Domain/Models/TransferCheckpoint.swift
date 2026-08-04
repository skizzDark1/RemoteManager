import Foundation

/// Where an interrupted transfer stopped, expressed in whatever form the provider
/// that produced it knows how to resume from.
///
/// Deliberately an enum rather than a bare `Int64`. A byte offset fits SFTP and any
/// provider that resumes over an HTTP `Range` header, but it does *not* fit S3:
/// a multipart upload resumes by re-sending the missing *parts*, identified by an
/// upload ID and the ETags of the parts that already landed — state that is a list,
/// not a number. Keeping the shape open here means adding S3 later is a new case in
/// this file, not a new signature for every provider that already exists.
///
/// The value is opaque to `TransferManager`: it stores it and hands it back. Only
/// the provider that issued a checkpoint interprets it.
enum TransferCheckpoint: Codable, Equatable, Sendable {
    /// Resume by continuing from this byte offset. Used by SFTP, and by anything
    /// else that can seek.
    case byteOffset(Int64)

    // Reserved for S3, whose resume state is a set of completed parts rather than
    // an offset. Left commented out rather than implemented so the shape of the
    // enum is already right when the time comes:
    //
    // case multipart(uploadID: String, completedParts: [PartReference])
}

/// What a provider is actually able to do, so the UI never offers an action the
/// underlying protocol cannot perform.
///
/// This is not hypothetical: WebDAV has no standard way to resume an upload
/// (`PUT` with `Content-Range` is specified to be rejected), and plenty of FTP
/// servers refuse `REST`. Without this flag the Resume button would lie.
struct ProviderCapabilities: Sendable, Equatable {
    var canResumeUpload: Bool
    var canResumeDownload: Bool

    static let none = ProviderCapabilities(canResumeUpload: false, canResumeDownload: false)
    static let all = ProviderCapabilities(canResumeUpload: true, canResumeDownload: true)

    func canResume(_ direction: TransferDirection) -> Bool {
        switch direction {
        case .upload: canResumeUpload
        case .download: canResumeDownload
        }
    }
}

/// Reports transfer progress from inside a provider's chunk loop.
///
/// `totalBytes` is optional because not every protocol can tell you the size up
/// front. `requestsInFlight` is how many requests the provider is currently keeping
/// on the wire — surfaced because it is the number that decides throughput on a
/// high-latency link, and guessing at it from the outside is how an afternoon gets
/// lost. Called from whatever executor the provider is running on, so it must be
/// safe to invoke off the main actor — hop yourself if you need to touch the UI.
typealias TransferProgressHandler = @Sendable (
    _ bytesTransferred: Int64,
    _ totalBytes: Int64?,
    _ requestsInFlight: Int
) -> Void
