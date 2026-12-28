import Foundation

/// The on-device notes model as files on disk: whether it is there, how much
/// room it takes, and taking it away.
///
/// Someone who has moved their notes to an external AI is carrying about
/// 4 GB they no longer use. Removing it is theirs to choose, never automatic:
/// it is also what a failed external request falls back to, and Seal fetches
/// it again by itself the first time a job runs on the Mac.
///
/// Only the notes models' own folders are ever touched. The speech models
/// live beside them, under the same parent, and are not this type's business.
enum OnDeviceModelStorage {
    /// The notes models Seal may have downloaded. Which one is chosen by the
    /// Mac's memory, so normally only one is there; a library carried over
    /// from another Mac can hold both.
    static let modelIDs = [MLXEngine.model7B, MLXEngine.model3B]

    /// The folders of the notes models that are actually on disk.
    static func folders(in base: URL = MLXEngine.downloadBase) -> [URL] {
        modelIDs
            .map { MLXEngine.localFolder(for: $0, in: base) }
            .filter { MLXEngine.hasWeights(at: $0) }
    }

    static var isOnDisk: Bool { !folders().isEmpty }

    /// How much disk the notes models occupy.
    static func bytesOnDisk(in base: URL = MLXEngine.downloadBase) -> Int64 {
        folders(in: base).reduce(0) { $0 + size(of: $1) }
    }

    /// Deletes the notes models' weights and returns how much that freed.
    @discardableResult
    static func remove(in base: URL = MLXEngine.downloadBase) throws -> Int64 {
        var freed: Int64 = 0
        for folder in folders(in: base) {
            let bytes = size(of: folder)
            try FileManager.default.removeItem(at: folder)
            freed += bytes
        }
        return freed
    }

    /// "4.3 GB", "870 MB".
    static func formatted(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1_000_000_000
        if gigabytes >= 1 { return String(format: "%.1f GB", gigabytes) }
        return String(format: "%.0f MB", max(1, Double(bytes) / 1_000_000))
    }

    private static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}
