import Foundation

/// Holds both sides of a recording to one clock.
///
/// When a line was said, and where it sits in the saved audio, are both
/// counted in samples — exact for as long as samples keep coming. When
/// capture dies and is rebuilt, or moves to another microphone, they stop for
/// a while, the count stops with them, and everything that side says from
/// then on is dated too early by the length of the gap. In a staged call on
/// 2026-12-28 the other side came back 8.4 s after its audio was cut, and
/// from there to the end its answers stood above the questions.
///
/// So each side's sound is counted against the time that has really gone by,
/// and a side that has fallen behind is owed silence: the saved track gets
/// it, and the transcript's clock moves on by it (`AudioMonitor.keepPlace`).
/// What caused the gap doesn't matter. Time spent paused, or with the Mac
/// asleep, is owed to nobody: neither side is recorded then.
final class CaptureTimeline: @unchecked Sendable {
    enum Side { case microphone, call }

    /// How far behind a side may be before its sound counts as lost rather
    /// than on its way. Generous: in ordinary recordings the two sides stay
    /// within a second of each other for hours, and silence put in front of
    /// sound that was only late would push that side out of step for good.
    static let tolerance: TimeInterval = 2

    private struct Track {
        /// The session's time when this side's first sound began. A call that
        /// starts ten minutes into the recording has lost nothing.
        let began: TimeInterval
        /// Seconds accounted for since: sound, and the silence owed so far.
        var counted: TimeInterval
    }

    private let uptime: () -> TimeInterval
    private let lock = NSLock()
    private var tracks: [Side: Track] = [:]
    private var pausedAt: TimeInterval?
    private var pausedFor: TimeInterval = 0

    /// `uptime` stands still while the Mac sleeps, which is what is wanted
    /// here. A parameter so tests can turn the clock by hand.
    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    func pause() {
        lock.lock(); defer { lock.unlock() }
        if pausedAt == nil { pausedAt = uptime() }
    }

    func resume() {
        lock.lock(); defer { lock.unlock() }
        guard let since = pausedAt else { return }
        pausedFor += uptime() - since
        pausedAt = nil
    }

    /// The silence that belongs in front of `seconds` of sound that has just
    /// arrived: 0 almost always, and the length of the gap once, when sound
    /// returns after one.
    func silenceDue(_ side: Side, before seconds: TimeInterval) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        let now = (pausedAt ?? uptime()) - pausedFor
        guard var track = tracks[side] else {
            tracks[side] = Track(began: now - seconds, counted: seconds)
            return 0
        }
        let behind = now - track.began - track.counted - seconds
        let due = behind >= Self.tolerance ? behind : 0
        track.counted += due + seconds
        tracks[side] = track
        return due
    }
}
