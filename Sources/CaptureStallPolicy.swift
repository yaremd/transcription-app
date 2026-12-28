import Foundation

/// Decides whether the path that carries a call's audio has died, and what
/// to do about it.
///
/// The obvious rule — "no audio for a few seconds means dead" — is wrong for
/// the system-audio tap, and measurably so (2026-11-10, on the real tap): it
/// delivers nothing at all until the first sound is played on the Mac, so a
/// recording started a minute before the call would be "dead" from its first
/// second. What a tap cannot do while it is alive is stay silent *while
/// sound is being played*. So that is the rule: sound playing somewhere on
/// the Mac, for several seconds running, and none of it arriving.
///
/// The remedy is to rebuild the path. That usually works; when it doesn't,
/// trying forever only hides the failure, so after a few rebuilds in a row
/// the answer becomes "give up, and say so".
///
/// Kept apart from Core Audio so the rule itself can be tested: every input
/// is a time or a fact, every output a verdict.
struct CaptureStallPolicy {
    /// Sound playing this long with none of it arriving means the path has
    /// stopped. Generous: a route change (headphones connecting) can pause
    /// delivery for a second or two, and that is not a failure.
    var stallAfter: TimeInterval = 8
    /// Rebuilds worth spending on one stall before giving up.
    var maxConsecutiveRestarts = 3
    /// Audio arriving, and this long gone by since a rebuild, means the
    /// rebuild worked and the count starts over — a long meeting with the odd
    /// hiccup must not run out of rebuilds because of stalls it recovered
    /// from. Time alone is not enough: a quiet half-minute proves nothing.
    var healthyAfter: TimeInterval = 30

    private(set) var restarts = 0
    private(set) var gaveUp = false
    private var lastRestartAt: Date?
    /// Since when sound has been playing without a break.
    private var playingSince: Date?

    enum Verdict: Equatable {
        case healthy
        /// Rebuild the path; `attempt` counts from 1.
        case restart(attempt: Int)
        /// Rebuilding hasn't helped. Reported once; after it, every verdict is
        /// `healthy` so the caller is not asked to report again.
        case giveUp
    }

    /// - Parameters:
    ///   - lastBufferAt: when the path last delivered anything, nil if never.
    ///   - somethingIsPlaying: whether any process is playing sound on the
    ///     Mac right now.
    mutating func judge(lastBufferAt: Date?, somethingIsPlaying: Bool, now: Date) -> Verdict {
        guard !gaveUp else { return .healthy }
        if restarts > 0, let rebuilt = lastRestartAt, let heard = lastBufferAt, heard > rebuilt,
           now.timeIntervalSince(rebuilt) >= healthyAfter {
            restarts = 0
            lastRestartAt = nil
        }
        // Nothing is being played: there is nothing for the path to carry,
        // and its silence says nothing about it.
        guard somethingIsPlaying else {
            playingSince = nil
            return .healthy
        }
        let since = playingSince ?? now
        playingSince = since
        // The clock runs from the latest sign that all was well: audio
        // arriving, the moment sound began, or the last rebuild.
        let lastSign = [lastBufferAt, since, lastRestartAt].compactMap { $0 }.max() ?? now
        guard now.timeIntervalSince(lastSign) >= stallAfter else { return .healthy }
        guard restarts < maxConsecutiveRestarts else {
            gaveUp = true
            return .giveUp
        }
        restarts += 1
        lastRestartAt = now
        return .restart(attempt: restarts)
    }

    /// A new session: nothing is held against it.
    mutating func reset() {
        restarts = 0
        gaveUp = false
        lastRestartAt = nil
        playingSince = nil
    }
}
