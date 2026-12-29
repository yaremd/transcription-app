import Foundation

/// What macOS has made of the speech model for this Mac.
///
/// The first time a model is loaded, Core ML turns it into something this
/// Mac's Neural Engine can run. That takes a minute and a half, and the result
/// is kept among the app's caches, so that every load after that takes a
/// second. When the disk is nearly full, macOS clears such caches away. It
/// tells nobody, and the next load takes a minute and a half again: the slow
/// starts of recordings came from that.
///
/// So Seal remembers which files there were when the model was last ready, and
/// looks now and then whether they are still there. See
/// `AudioMonitor.prepareModelAgain`.
///
/// The Neural Engine keeps the larger part in a place of its own, which no app
/// can look into. macOS has cleared both together whenever it was watched
/// doing it. Should that part ever go alone, the next recording finds out, and
/// its words come late.
struct PreparedModel {
    /// Where Core ML keeps them. All of the app's models are in there, and
    /// nothing says which file belongs to which. One of the others missing
    /// costs a second's load for nothing, and that is all.
    static let folder: URL? = Bundle.main.bundleIdentifier.flatMap { id in
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent("com.apple.e5rt.e5bundlecache", isDirectory: true)
    }

    private let files: [URL]

    /// The files as they are now.
    init(in folder: URL? = Self.folder) {
        let found = folder.flatMap {
            FileManager.default.enumerator(at: $0, includingPropertiesForKeys: [.isRegularFileKey])
        }
        files = (found?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
    }

    /// Something that was there isn't any more. (macOS doesn't always take
    /// everything, and one missing file is enough for Core ML to start over.)
    var isGone: Bool { files.contains { !FileManager.default.fileExists(atPath: $0.path) } }

    /// What preparing a model writes, with a little to spare: about as much
    /// as the model itself.
    static let spaceNeeded: Int64 = 2_000_000_000

    /// Whether the disk has the space for it. macOS says how much an app may
    /// write before caches have to go, and preparing the model with less than
    /// that would only have it cleared away again.
    static var hasSpace: Bool {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let values = try? caches?.resourceValues(forKeys: [.volumeAvailableCapacityForOpportunisticUsageKey])
        return (values?.volumeAvailableCapacityForOpportunisticUsage ?? 0) >= spaceNeeded
    }
}
