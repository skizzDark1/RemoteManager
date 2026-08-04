import Foundation

/// Naming for the sidecar file an unfinished download is written into.
///
/// The name has to be derived from the *remote path*, not just the filename.
/// Downloading `/etc/app/config.json` and `/opt/app/config.json` into the same
/// folder would otherwise share one sidecar: run them together and they interleave
/// writes into the same file; run them in sequence and a leftover partial from the
/// first gets resumed into the second, silently producing a file that is half one
/// and half the other.
///
/// `TransferManager` rebuilds the same name to clean up after a cancelled download,
/// so the two sides have to agree — keep this the only place that constructs it.
enum PartialDownloadFile {
    static func url(forRemotePath remotePath: String, in directory: URL) -> URL {
        let filename = URL(fileURLWithPath: remotePath).lastPathComponent
        return directory.appendingPathComponent("\(filename).\(tag(for: remotePath)).part")
    }

    /// Short, stable, filesystem-safe digest of the remote path (FNV-1a, 32-bit).
    /// Not a security boundary — it only has to be deterministic and collision-shy
    /// across the handful of paths one user downloads into one folder.
    private static func tag(for remotePath: String) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in remotePath.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return String(format: "%08x", hash)
    }
}
