import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Brings a recording made somewhere else (Voice Memos on a phone or a watch,
/// a dictaphone, a saved call) into the library as a meeting. This part only
/// reads the file and says what it knows about it; `MeetingJobs` makes the
/// meeting and has it listened to.
enum AudioImport {
    enum Failure: LocalizedError, Equatable {
        case noSound, unreadable, tooShort

        var errorDescription: String? {
            switch self {
            case .noSound: "There is no sound in this file."
            case .unreadable: "Seal can't read this file. It may be damaged, protected, or not fully downloaded yet."
            case .tooShort: "This recording is too short to make out any words."
            }
        }
    }

    /// Sound, and video for the sound in it: newer Voice Memos are saved in a
    /// QuickTime container, and so are recorded calls.
    static let types: [UTType] = [.audiovisualContent]

    static func isRecording(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .audiovisualContent) == true
    }

    // MARK: - Reading it

    struct Copy: Equatable {
        let recordedAt: Date
        let duration: TimeInterval
    }

    /// Copies the sound of `source` to `destination` in the shape Seal keeps
    /// its own recordings in: 16 kHz mono, about 22 MB an hour. The original
    /// is only read. It goes through in small pieces, so a three-hour file
    /// takes no more memory than a short one, and it is written beside the
    /// library first, so a file at `destination` is always a complete one.
    static func copySound(of source: URL, to destination: URL) async throws -> Copy {
        let asset = AVURLAsset(url: source)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch { throw Failure.unreadable }
        guard !tracks.isEmpty else { throw Failure.noSound }
        // Everything that would be heard when it is played, mixed into one: a
        // saved call can have each side on a track of its own. Alternatives of
        // the same sound sit side by side too, and of those only one is enabled.
        var heard: [AVAssetTrack] = []
        for track in tracks where (try? await track.load(.isEnabled)) == true { heard.append(track) }
        if heard.isEmpty { heard = [tracks[0]] }

        let working = FileManager.default.temporaryDirectory
            .appendingPathComponent("SealImport-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: working) }
        let frames = try write(heard, of: asset, to: working)
        let duration = Double(frames) / sampleRate
        guard duration >= 0.5 else { throw Failure.tooShort }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: working, to: destination)
        return Copy(recordedAt: await recordedAt(asset, file: source), duration: duration)
    }

    private static let sampleRate = 16_000.0

    /// Returns how many samples were written. The file is closed on return.
    private static func write(_ tracks: [AVAssetTrack], of asset: AVAsset, to url: URL) throws -> Int {
        guard let reader = try? AVAssetReader(asset: asset),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: 1, interleaved: false) else { throw Failure.unreadable }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw Failure.unreadable }

        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            // As much as AAC takes at this rate, and twice what calls are kept
            // in. It is the only copy the words are made from, and a phone
            // lying across the room leaves little to spare: with half of this
            // 70% of the words came out right instead of 77%.
            AVEncoderBitRateKey: 48_000,
        ])
        var written = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let count = bytes / MemoryLayout<Float>.size
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            else { continue }
            buffer.frameLength = AVAudioFrameCount(count)
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                             destination: buffer.floatChannelData![0]) == kCMBlockBufferNoErr
            else { throw Failure.unreadable }
            try file.write(from: buffer)
            written += count
        }
        guard reader.status == .completed else { throw Failure.unreadable }
        return written
    }

    /// When it was recorded: what the recording says itself, which survives
    /// being copied from one device to another, else the file's own date.
    private static func recordedAt(_ asset: AVAsset, file: URL) async -> Date {
        if let item = try? await asset.load(.creationDate), let date = try? await item.load(.dateValue),
           isPlausible(date) { return date }
        if let date = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate, isPlausible(date) { return date }
        return Date()
    }

    /// A container with no date says 1904 or 1970.
    static func isPlausible(_ date: Date, now: Date = Date()) -> Bool {
        date > Date(timeIntervalSince1970: 946_684_800) && date <= now.addingTimeInterval(60)
    }

    // MARK: - What to call it

    /// The name somebody gave the recording, or nil when the recorder only
    /// numbered or dated it: then Seal names it after what was said.
    static func givenName(_ url: URL) -> String? {
        let name = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let words = name.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        return words.allSatisfy(recorderWords.contains) ? nil : name
    }

    private static let recorderWords: Set<String> = [
        "new", "recording", "record", "rec", "audio", "voice", "memo", "note", "sound", "file", "copy", "untitled",
        "track", "aud", "wa", "ptt", "at", "am", "pm", "t", "z",
        "новий", "нова", "запис", "записи", "аудіо", "аудіозапис", "голосовий", "голосова", "нотатка", "диктофон", "копія",
    ]

    // MARK: - Getting hold of it

    @MainActor
    static func choose(_ onFiles: @escaping @MainActor ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = types
        panel.prompt = "Import"
        panel.message = "Recordings to make meetings of. They are read on this Mac and go nowhere else."
        panel.begin { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            let files = panel.urls
            Task { @MainActor in onFiles(files) }
        }
    }

    /// Sound can be handed over without its name, and the system then calls
    /// the copy after its kind ("Apple MPEG-4 audio.m4a"). Nobody gave it that
    /// name, so it gets one that `givenName` doesn't take for a title either.
    private static func nameToKeep(_ file: URL, type: String) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        guard name == UTType(type)?.localizedDescription || name == type else { return file.lastPathComponent }
        return URL(fileURLWithPath: "Recording").appendingPathExtension(file.pathExtension).lastPathComponent
    }

    static let droppable: [UTType] = [.fileURL, .audiovisualContent]

    /// A file from Finder is read where it is. An app that has no file to
    /// point at (Voice Memos) hands over a copy, which is only there while it
    /// is being handed over, so that one is put aside first.
    static func drop(_ providers: [NSItemProvider], onFile: @escaping @MainActor (_ file: URL, _ temporary: Bool) -> Void) -> Bool {
        var taken = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                taken = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? item as? URL
                    guard let url else { return }
                    Task { @MainActor in onFile(url, false) }
                }
            } else if let type = provider.registeredTypeIdentifiers.first(where: {
                UTType($0)?.conforms(to: .audiovisualContent) == true
            }) {
                taken = true
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    guard let url else { return }
                    let folder = FileManager.default.temporaryDirectory
                        .appendingPathComponent("SealDrop-\(UUID().uuidString)", isDirectory: true)
                    let kept = folder.appendingPathComponent(nameToKeep(url, type: type))
                    do {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: url, to: kept)
                    } catch { return }
                    Task { @MainActor in onFile(kept, true) }
                }
            }
        }
        return taken
    }
}

extension Meeting {
    /// Joins what one voice said in a row. A recording of a room is one
    /// stream with everybody in it, so it is transcribed sentence by sentence
    /// for the voices to be told apart, and put back into turns after that.
    /// What was heard badly stays a line of its own, so that it can be left
    /// out (`heardClearly`) without the rest.
    static func joiningTurns(_ lines: [StoredLine], gap: TimeInterval = 2, longest: Int = 500) -> [StoredLine] {
        var out: [StoredLine] = []
        for line in lines {
            if var last = out.last, last.speaker == line.speaker, last.voice == line.voice, last.isClear == line.isClear,
               let end = last.end, let start = line.start, start - end <= gap,
               last.text.count + line.text.count < longest {
                if let before = last.clarity, let added = line.clarity {
                    last.clarity = before + (added - before) * Double(line.text.count) / Double(last.text.count + line.text.count)
                }
                last.text += " " + line.text
                last.end = line.end
                out[out.count - 1] = last
            } else {
                out.append(line)
            }
        }
        return out
    }
}
