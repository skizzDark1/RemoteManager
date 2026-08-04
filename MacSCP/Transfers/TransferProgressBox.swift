import Dispatch
import Foundation

/// Live counters for one in-flight transfer.
///
/// The provider writes here on every chunk — two integer stores behind a lock, cheap
/// enough to do thousands of times a second. The UI *reads* it on its own timer.
///
/// This replaces a design that spawned a `Task { @MainActor in … }` per progress
/// callback. Pushing work at the main actor from inside a tight transfer loop meant
/// those tasks queued up behind the transfer itself and only got drained when
/// something else forced a main-actor turn — pressing Pause, for instance, which is
/// exactly the symptom that showed up: a bar that moved only when you touched it.
///
/// Letting the main actor pull on its own schedule decouples the two completely. A
/// busy UI can no longer slow the transfer down, and a fast transfer can no longer
/// flood the UI.
final class TransferProgressBox: @unchecked Sendable {
    struct Snapshot {
        var bytesTransferred: Int64
        var totalBytes: Int64?
        var bytesPerSecond: Double?
        var requestsInFlight: Int
    }

    /// How much history the speed figure averages over. Long enough to be steady,
    /// short enough to react when the connection changes pace.
    private static let windowNanoseconds: UInt64 = 1_000_000_000

    private let lock = NSLock()
    private var bytesTransferred: Int64 = 0
    private var totalBytes: Int64?
    private var bytesPerSecond: Double?
    private var requestsInFlight = 0
    private var windowStartedAt: UInt64 = 0
    private var windowStartBytes: Int64 = 0
    private var hasWindow = false

    func record(bytesTransferred bytes: Int64, totalBytes total: Int64?, requestsInFlight requests: Int) {
        lock.lock()
        defer { lock.unlock() }

        bytesTransferred = bytes
        totalBytes = total
        requestsInFlight = requests

        let now = DispatchTime.now().uptimeNanoseconds

        guard hasWindow else {
            hasWindow = true
            windowStartedAt = now
            windowStartBytes = bytes
            return
        }

        let elapsed = now &- windowStartedAt
        guard elapsed >= Self.windowNanoseconds else { return }

        // Measuring the delta across the window, rather than everything since the job
        // began, is what keeps the figure honest after a resume — where `bytes`
        // already includes every byte a previous attempt moved.
        let moved = bytes - windowStartBytes
        bytesPerSecond = Double(moved) / (Double(elapsed) / 1_000_000_000)
        windowStartedAt = now
        windowStartBytes = bytes
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            bytesTransferred: bytesTransferred,
            totalBytes: totalBytes,
            bytesPerSecond: bytesPerSecond,
            requestsInFlight: requestsInFlight
        )
    }
}
