import Foundation

/// The sign that a session is recording right now: a file beside the library
/// that exists, and is locked, for exactly as long as the session runs.
///
/// The lock is the point. The system drops it the instant the process ends,
/// however it ends, so at the next launch a marker nobody holds means a
/// session that never reached Stop — while a marker that *is* held means a
/// second copy of Seal is recording at this moment, and its files are not to
/// be touched (`SessionRecovery`). A timestamp would need a guess at how
/// stale is stale; the lock needs none.
final class SessionMarker {
    private let url: URL
    private var descriptor: Int32

    /// Creates the marker and takes its lock. Nil if that can't be done; the
    /// session records regardless, it just isn't protected from a second copy
    /// of the app recovering it mid-flight.
    init?(url: URL) {
        let fd = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        self.url = url
        descriptor = fd
    }

    /// The session has ended: drops the lock and removes the marker.
    func release() {
        guard descriptor >= 0 else { return }
        unlink(url.path)
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    deinit { release() }

    /// Whether some running session — in this process or another — holds the
    /// marker at `url`. False when there is no marker, or nobody has it.
    static func isHeld(at url: URL) -> Bool {
        let fd = open(url.path, O_RDWR)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }
}
