import Dispatch
import Foundation

/// Decides how many requests a transfer should keep in flight, by watching what
/// actually happens rather than by being told.
///
/// The ideal window is the bandwidth-delay product — how much data fits "inside the
/// wire" during one round trip. Neither term is knowable up front. Latency could be
/// probed cheaply at connection time, but bandwidth cannot: measuring it means
/// moving several megabytes, which would mean writing a probe file to the user's
/// server on every single login.
///
/// So this measures neither. The transfer *is* the measurement: start small, grow
/// while throughput keeps improving, stop when it stops. That is the same idea as
/// TCP slow start, and it converges on the right window without ever needing to know
/// either factor. It also follows conditions a one-off probe never could — a server
/// that gets busy, Wi-Fi that degrades halfway through a large file.
struct AdaptiveTransferWindow {
    /// Conservative opening bid: about one round trip's worth on a fast local link.
    /// Small enough that a short file doesn't pay for a window it will never fill.
    static let initialSize = 8

    /// Ceiling. Every extra slot costs memory, delays how quickly a pause can be
    /// honoured (the window has to drain first), and adds to what gets re-sent when
    /// a connection drops.
    static let maximumSize = 128

    /// How much better a doubled window has to be before the gain counts as real.
    /// Below this we would be reading noise and growing for nothing.
    private static let meaningfulGain = 1.10

    /// How long a given size is observed before judging it. Too short and ordinary
    /// jitter looks like a trend.
    private static let evaluationNanoseconds: UInt64 = 750_000_000

    /// The size the next batch should use.
    private(set) var size = AdaptiveTransferWindow.initialSize

    private var bestThroughput: Double = 0
    private var sizeOfBestThroughput = AdaptiveTransferWindow.initialSize
    private var hasSettled = false

    private var sampleBytes: Int64 = 0
    private var sampleStartedAt = DispatchTime.now().uptimeNanoseconds

    /// Feed in the size of each completed batch. Read `size` for the next one.
    mutating func record(bytes: Int64) {
        guard !hasSettled, bytes > 0 else { return }

        sampleBytes += bytes

        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = now &- sampleStartedAt
        guard elapsed >= Self.evaluationNanoseconds else { return }

        let throughput = Double(sampleBytes) / (Double(elapsed) / 1_000_000_000)
        sampleBytes = 0
        sampleStartedAt = now

        guard throughput > bestThroughput * Self.meaningfulGain else {
            // Doubling bought nothing worth having: the bottleneck is bandwidth, not
            // latency, and more requests in flight will not move it. Keep whichever
            // size actually measured best and stop probing.
            if throughput < bestThroughput {
                size = sizeOfBestThroughput
            }
            hasSettled = true
            return
        }

        bestThroughput = throughput
        sizeOfBestThroughput = size

        let grown = min(size * 2, Self.maximumSize)
        if grown == size {
            // Already at the ceiling — nothing left to probe.
            hasSettled = true
        }
        size = grown
    }
}
