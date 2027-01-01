import Foundation

/// An isolated container for marketing screenshots and manual QA.
///
/// Set `SEAL_DEMO_CONTAINER` to an absolute directory and a **Debug** build
/// keeps its meetings and its entitlement state there instead of in
/// `~/Library/Application Support/Seal`. The real library is neither read nor
/// written, so a demo run cannot rename, migrate, or overwrite a single real
/// meeting.
///
/// The entitlement redirect is the important half. Running the app against a
/// throwaway state file while it still holds the *real* Keychain MAC key is
/// exactly the shape of the 2026-08-12 incident that destroyed the founder's
/// own license: a fresh key made a valid license look tampered, and an eager
/// persist wrote a clean free state over it. So demo mode does what the test
/// host does — an ephemeral key, and a state file somewhere harmless. The
/// Keychain is never touched.
///
/// Release builds compile this to a constant `nil`; there is no way to reach
/// it from a shipped app.
///
/// The one other build with a container is a copy for somebody to try, made
/// with `SEAL_TRIAL`, a name and a bundle id of its own (scripts/trial.sh). Its
/// library is a folder of its own too, called what the copy is called, so
/// nothing done in it can reach the real one or that of another copy, and
/// everything else in it is real: the microphone, the calendar, the clipboard,
/// the model that writes the notes.
enum DemoMode {

    #if SEAL_TRIAL
    static let isTrial = true
    #else
    static let isTrial = false
    #endif

    /// Nobody is at the keys: a run for pictures and checks. Whatever would
    /// ask macOS for something, listen, load a model or reach the clipboard
    /// is played instead.
    static var isStaged: Bool { isActive && !isTrial }

    /// The folder a copy to try keeps its library in: the copy's own name.
    /// Only a name like "Seal Import" will do. "Seal" is the real library, and
    /// any other name could be another app's folder.
    static func trialFolder(named name: String?) -> String {
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.hasPrefix("Seal ") && !name.contains("/") ? name : "Seal Simple"
    }

    /// The isolated container, or nil for a normal run.
    static let container: URL? = {
        #if SEAL_TRIAL
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let name = Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String
        let url = base.appendingPathComponent(trialFolder(named: name), isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // For the same reason as below: the key is new every time.
        try? FileManager.default.removeItem(at: url.appendingPathComponent("entitlement.json"))
        return url
        #elseif DEBUG
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["SEAL_DEMO_CONTAINER"]?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty
        else { return nil }
        let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath,
                      isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Each demo run signs with a fresh ephemeral key, so an entitlement
        // file left by the previous run can never verify against it. That
        // failure path leaves the app running with no window at all, which
        // looks like a hang. Start every run from a blank state file instead.
        try? FileManager.default.removeItem(at: url.appendingPathComponent("entitlement.json"))
        NSLog("DemoMode: isolated container at \(url.path) — the real library is untouched")
        return url
        #else
        return nil
        #endif
    }()

    static var isActive: Bool { container != nil }

    /// The run's pictures are drawn by the app itself, which can't see into a
    /// web view: the seal stands still for them.
    static var isDrawn: Bool { isStaged && ProcessInfo.processInfo.environment["SEAL_DEMO_DRAW"] != nil }

    /// The run's own copy of the models, when it was given one. It then
    /// leaves the real folder of them alone as well.
    static var models: URL? {
        guard let copy = container?.appendingPathComponent("models", isDirectory: true),
              FileManager.default.fileExists(atPath: copy.path) else { return nil }
        return copy
    }

    /// A child of the container, created on demand.
    static func directory(_ name: String) -> URL? {
        guard let container else { return nil }
        let url = container.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

