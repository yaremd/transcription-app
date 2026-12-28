import AppKit

/// What Seal does when it is told to quit.
///
/// A SwiftUI app has no delegate unless it asks for one, and until 2026-11
/// this one didn't: ⌘Q in the middle of a meeting ended the process on the
/// spot, and the recording — held in memory until Stop — went with it. Now a
/// quit during a recording asks first, stops the recording properly, and
/// waits for it to be on disk before letting the app go.
final class SealAppDelegate: NSObject, NSApplicationDelegate {
    /// The app's recorder and library, set by `LocalScribeApp` at launch.
    /// AppKit creates the delegate itself, so there is no initializer to hand
    /// them to. Both live as long as the app does.
    static var monitor: AudioMonitor?
    static var store: MeetingStore?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let monitor = Self.monitor else { return .terminateNow }

        if monitor.isRunning {
            let alert = NSAlert()
            alert.messageText = "Seal is recording"
            alert.informativeText = "Quitting stops the recording. The meeting is saved to your library first."
            alert.addButton(withTitle: "Stop and Quit")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        } else if monitor.settling == nil {
            // Nothing was recorded this run; only an earlier failed save
            // could still be at stake.
            return Self.unsavedMeetingsAllowQuit() ? .terminateNow : .terminateCancel
        }

        // Stop here and now: capture ends and the meeting is saved as it
        // stands before this returns. What is still in flight afterwards —
        // the audio being closed into its final file, the last sentence
        // being transcribed — is waited for, briefly, before the app goes.
        if monitor.isRunning { monitor.stop() }
        guard Self.missingWordsAllowQuit(monitor) else { return .terminateCancel }
        monitor.stopWaitingForWords()
        Self.replyOnceSettled(monitor)
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // By now nothing should be recording. If the app is ending by a road
        // that skipped the question above, put the session on disk as it
        // stands; the next launch picks it up.
        Self.monitor?.checkpoint(synchronously: true)
    }

    /// Answers AppKit's "may I terminate?" once the session that just ended
    /// has settled, or after a few seconds, whichever comes first.
    ///
    /// The waiting is done off the main thread and the answer is delivered
    /// through the run loop, not the main dispatch queue — deliberately. While
    /// AppKit waits for the answer it spins the run loop, which normally
    /// serves the main queue too; but if Quit was itself sent from a block on
    /// the main queue, that queue is stuck behind the block for as long as
    /// the wait lasts, and an answer queued there would never arrive: the app
    /// would hang instead of quitting. (Found by exactly that: a quit sent
    /// from a `Task` on the main actor.) So nothing here depends on the main
    /// queue, and when it is stuck, the half of settling that needs it — the
    /// last sentence reaching the transcript — is skipped rather than waited
    /// out. The audio and the meeting as of Stop are safe either way.
    private static func replyOnceSettled(_ monitor: AudioMonitor) {
        let audio = monitor.audioSettling
        let everything = monitor.settling
        let store = Self.store
        let mainQueueServed = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { mainQueueServed.signal() }

        DispatchQueue.global(qos: .userInitiated).async {
            let audioDone = DispatchSemaphore(value: 0)
            Task {
                await audio?.value
                audioDone.signal()
            }
            _ = audioDone.wait(timeout: .now() + 10)

            if mainQueueServed.wait(timeout: .now() + 0.5) == .success {
                let allDone = DispatchSemaphore(value: 0)
                Task {
                    await everything?.value
                    allDone.signal()
                }
                _ = allDone.wait(timeout: .now() + 8)
            }
            store?.flushCheckpoints()

            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                NSApp.reply(toApplicationShouldTerminate: unsavedMeetingsAllowQuit())
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    /// Words that still wait for the speech model are written down at the next
    /// launch, from the saved sound. Without it they are only in memory, and
    /// quitting is the user's call.
    private static func missingWordsAllowQuit(_ monitor: AudioMonitor) -> Bool {
        guard monitor.hasWordsOnlyInMemory else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Seal is still writing down what was said"
        alert.informativeText = "It should be done in a few minutes. This meeting’s audio isn’t kept, so if you quit now, the words that are still missing will be lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// A meeting the disk refused earlier exists only in memory. One more
    /// try; if it still can't be written, quitting is the user's call.
    private static func unsavedMeetingsAllowQuit() -> Bool {
        guard let store, store.hasUnsavedMeetings, !store.retryUnsaved() else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "A meeting isn’t saved yet"
        alert.informativeText = "Seal couldn’t write it to your disk, usually because the disk is full. If you quit now, it will be lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }
}
