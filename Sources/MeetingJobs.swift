import Foundation
import Combine

/// What the model is doing for each meeting, and how it went. It lives beside
/// the library rather than in a page, so leaving a page neither stops the
/// work nor starts it over, and a result always lands in the meeting it was
/// for, on top of whatever has been changed there meanwhile.
@MainActor
final class MeetingJobs: ObservableObject {
    enum Job: Hashable { case words, notes, rewrite, steps, followUp, transcript, speakers }

    @Published private(set) var running: [UUID: Set<Job>] = [:]
    @Published private(set) var problems: [UUID: [Job: String]] = [:]
    /// The notes so far, while they are being written.
    @Published private(set) var writing: [UUID: String] = [:]
    /// A follow-up to copy out. In memory only: it is a draft, and nothing
    /// is ever sent from here.
    @Published private(set) var followUps: [UUID: String] = [:]
    /// Who the far side was, by the names said in the transcript, waiting
    /// for your yes.
    @Published private(set) var heardNames: [UUID: [String]] = [:]
    /// The notes as they were before the last rewrite.
    @Published private(set) var before: [UUID: Written] = [:]

    struct Written: Equatable {
        let notes: String
        let generated: String?
        let templateID: String?
    }

    private let store: MeetingStore
    private let settings: AppSettings
    private let vocabulary: VocabularyStore
    private let entitlements: EntitlementService
    private let generator = NotesGenerator()
    /// The speech model, for words that have to be written down afterwards. One
    /// of its own, so that a recording doesn't have to wait for them.
    private let makeSpeechModel: () -> any SpeechModel
    /// Meetings opened while they still lacked words. The notes come after.
    private var opened: Set<UUID> = []
    private var missingWords: Task<Void, Never>?
    /// Meetings already looked at for a title and for names since launch.
    private var askedForTitle: Set<UUID> = []
    private var askedForNames: Set<UUID> = []

    /// The last two are for tests, which bring a model of their own.
    init(store: MeetingStore, settings: AppSettings, vocabulary: VocabularyStore, entitlements: EntitlementService,
         staged: Bool = DemoMode.isStaged && ProcessInfo.processInfo.environment["SEAL_DEMO_MODEL"] != "1",
         speechModel: @escaping () -> any SpeechModel = { Transcriber() }) {
        self.staged = staged
        makeSpeechModel = speechModel
        self.store = store
        self.settings = settings
        self.vocabulary = vocabulary
        self.entitlements = entitlements
    }

    func isRunning(_ job: Job, for id: UUID) -> Bool { running[id]?.contains(job) == true }
    func problem(_ job: Job, for id: UUID) -> String? { problems[id]?[job] }
    /// The notes are being written or rewritten, so nothing else may change them.
    func isWriting(_ id: UUID) -> Bool { isRunning(.notes, for: id) || isRunning(.rewrite, for: id) }

    /// A demo run shows made-up meetings and loads no model, unless it was
    /// started to try one.
    private let staged: Bool

    // MARK: - Opening a meeting

    /// A saved meeting's page opened. Notes that were never written are
    /// written now; notes that were cleared stay clear until asked for. A
    /// meeting that was only just stopped may still be waiting for its last
    /// words, and the notes wait with it.
    func attend(to id: UUID, after lastWords: Task<Void, Never>? = nil) {
        guard !staged, let meeting = meeting(id) else { return }
        if meeting.unwritten == true {
            opened.insert(id)
            Task { await getWords(of: id, after: lastWords) }
        } else if meeting.hasNotes || meeting.generatedNotes != nil {
            if !meeting.lines.isEmpty, !isWriting(id) { catchUp(id) }
        } else if !meeting.lines.isEmpty {
            write(id, after: lastWords)
        } else if let lastWords {
            Task {
                await lastWords.value
                write(id)
            }
        }
    }

    /// The page closed: what was only of use on it goes.
    func leave(_ id: UUID) {
        before[id] = nil
        problems[id] = nil
    }

    /// The two small things a meeting can still lack once it has its notes.
    private func catchUp(_ id: UUID) {
        suggestTitle(id)
        suggestNames(id)
    }

    /// The launch: meetings whose words were left to their sound, because Seal
    /// quit or was cut off before the speech model was ready for them. One at a
    /// time, and only while the recorder has no use for the model itself.
    func getMissingWords(whenever recorderIsIdle: @escaping @MainActor () -> Bool) {
        guard !staged, missingWords == nil else { return }
        missingWords = Task {
            for id in store.meetings.filter({ $0.unwritten == true }).map(\.id) {
                while !recorderIsIdle() { try? await Task.sleep(nanoseconds: 5_000_000_000) }
                await getWords(of: id)
            }
            missingWords = nil
        }
    }

    /// A meeting that lacks words, because the speech model wasn't ready for
    /// them. The recorder may still be waiting for it. If nobody is, they are
    /// written down from the sound.
    private func getWords(of id: UUID, after lastWords: Task<Void, Never>? = nil) async {
        guard !isRunning(.words, for: id), meeting(id)?.unwritten == true else { return }
        begin(.words, id)
        await lastWords?.value
        let problem = await writeDown(id)
        end(.words, id, problem: problem)
        if problem == nil, opened.remove(id) != nil { attend(to: id) }
    }

    /// Writes a meeting's words down from its saved sound, with the model its
    /// recording would have used. What went wrong, if anything did.
    private func writeDown(_ id: UUID) async -> String? {
        guard let meeting = meeting(id), meeting.unwritten == true else { return nil }
        let audio = store.existingAudioURLs(for: id)
        if !store.hasAudio(for: id), store.hasUnfinishedAudio(for: id) {
            return "The sound of this recording couldn’t be finished, probably because the disk is full. Free up some space, then open Seal again."
        }
        do {
            var lines: [StoredLine] = []
            if store.hasAudio(for: id) {
                let log = DiagnosticsLog(url: store.diagnosticsURL(for: id), continuing: true)
                defer { log.close() }
                lines = try await LateWords.write(meeting, from: audio, names: vocabulary.terms,
                                                  candidates: TranscriptionSpeed.saved.modelCandidates,
                                                  model: makeSpeechModel(), log: log)
            }
            store.update(id) {
                if !lines.isEmpty { $0.lines = lines }
                $0.unwritten = nil
            }
            if !lines.isEmpty, entitlements.allows(.speakerSplit) {
                Task { _ = await SpeakerLabeler.identify(meetingID: id, store: store) }
            }
            return nil
        } catch {
            return "The speech model couldn’t be loaded, so this recording has no text yet. Its sound is saved. "
                + error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
        }
    }

    // MARK: - Notes

    /// Writes the meeting's notes from its transcript and your own lines, in
    /// the shape of a template. They appear on the page as they are written.
    /// The first time, the next steps are looked for right after.
    func write(_ id: UUID, as templateID: String? = nil, after lastWords: Task<Void, Never>? = nil) {
        guard !staged, let meeting = meeting(id), !meeting.lines.isEmpty, !isWriting(id) else { return }
        begin(.notes, id)
        writing[id] = ""
        Task {
            await lastWords?.value
            let meeting = self.meeting(id) ?? meeting
            let firstTime = meeting.generatedNotes == nil && !meeting.hasNotes
            let chosen = templateID ?? meeting.templateID ?? NotesTemplate.general.id
            let transcript = meeting.aiTranscript(userName: settings.userName)
            let yours = meeting.notesForAI, hint = hint(for: meeting), backend = settings.notesBackend
            do {
                let text = try await generator.generate(
                    transcript: transcript, userNotes: yours, template: NotesTemplate.byID(chosen),
                    languageHint: hint, backend: backend,
                    onPartial: { partial in
                        Task { @MainActor in
                            if self.isRunning(.notes, for: id) { self.writing[id] = partial }
                        }
                    })
                keepForUndo(id)
                store.update(id) {
                    $0.notes = text
                    $0.generatedNotes = text
                    $0.templateID = chosen
                }
                end(.notes, id)
                if firstTime { findSteps(id) }
                catchUp(id)
            } catch {
                end(.notes, id, problem: error.localizedDescription)
            }
            writing[id] = nil
        }
    }

    /// Rewrites the notes the way the instruction says: shorter, more detail.
    func rewrite(_ id: UUID, _ instruction: String) {
        guard entitlements.allows(.reshapeSummary) else { return entitlements.requestUpgrade(for: .reshapeSummary) }
        guard !staged, let meeting = meeting(id), meeting.hasNotes, !isWriting(id) else { return }
        begin(.rewrite, id)
        let transcript = meeting.aiTranscript(userName: settings.userName)
        let hint = hint(for: meeting), backend = settings.notesBackend
        Task {
            do {
                let text = try await generator.reshape(currentNotes: meeting.notes, transcript: transcript,
                                                       instruction: instruction, languageHint: hint, backend: backend)
                keepForUndo(id)
                store.update(id) {
                    $0.notes = text
                    $0.generatedNotes = text
                }
                end(.rewrite, id)
            } catch {
                end(.rewrite, id, problem: error.localizedDescription)
            }
        }
    }

    private func keepForUndo(_ id: UUID) {
        guard let now = meeting(id), now.hasNotes else { return }
        before[id] = Written(notes: now.notes, generated: now.generatedNotes, templateID: now.templateID)
    }

    /// The rewrite is good: the notes before it can go.
    func keepRewrite(_ id: UUID) { before[id] = nil }

    /// A problem that has been read.
    func forget(_ job: Job, for id: UUID) { problems[id]?[job] = nil }

    /// Puts back the notes the last rewrite replaced.
    func undoRewrite(_ id: UUID) {
        guard let was = before.removeValue(forKey: id) else { return }
        store.update(id) {
            $0.notes = was.notes
            $0.generatedNotes = was.generated
            $0.templateID = was.templateID
        }
    }

    // MARK: - What follows from a meeting

    /// Looks for what was agreed to be done, and adds what isn't listed yet.
    func findSteps(_ id: UUID) {
        guard entitlements.allows(.actionTracking) else { return }
        guard !staged, let meeting = meeting(id), !meeting.lines.isEmpty, !isRunning(.steps, for: id) else { return }
        begin(.steps, id)
        let transcript = meeting.namedTranscript
        let hint = hint(for: meeting), backend = settings.notesBackend
        Task {
            do {
                let found = try await generator.extractActionItems(transcript: transcript, notes: meeting.notes,
                                                                   languageHint: hint, backend: backend)
                store.update(id) { $0.addSteps(found, userName: self.settings.userName) }
                end(.steps, id)
            } catch {
                end(.steps, id, problem: error.localizedDescription)
            }
        }
    }

    func draftFollowUp(_ id: UUID) {
        guard entitlements.allows(.followUpDraft) else { return entitlements.requestUpgrade(for: .followUpDraft) }
        guard !staged, let meeting = meeting(id), !meeting.lines.isEmpty, !isRunning(.followUp, for: id) else { return }
        begin(.followUp, id)
        let transcript = meeting.namedTranscript
        let sender = meeting.speakerNames?["You"] ?? settings.userName
        let names = HomeList.people(in: meeting, userName: settings.userName)
        let hint = hint(for: meeting), backend = settings.notesBackend
        Task {
            do {
                followUps[id] = try await generator.draftFollowUp(transcript: transcript, notes: meeting.notes, sender: sender,
                                                                  names: names, languageHint: hint, backend: backend)
                end(.followUp, id)
            } catch {
                end(.followUp, id, problem: error.localizedDescription)
            }
        }
    }

    func closeFollowUp(_ id: UUID) {
        followUps[id] = nil
        problems[id]?[.followUp] = nil
    }

    // MARK: - The transcript

    /// Listens to the saved audio again with the accurate model and replaces
    /// the lines. Notes, tags and steps stay.
    func improveTranscript(_ id: UUID) {
        guard entitlements.allows(.polishPass) else { return entitlements.requestUpgrade(for: .polishPass) }
        guard !staged, let meeting = meeting(id), !isRunning(.transcript, for: id) else { return }
        begin(.transcript, id)
        let audio = store.existingAudioURLs(for: id), terms = vocabulary.terms
        Task {
            do {
                let lines = try await TranscriptPolisher().polish(meeting: meeting, micURL: audio.mic,
                                                                  systemURL: audio.system, vocabulary: terms)
                guard !lines.isEmpty else {
                    end(.transcript, id, problem: "Nothing could be made out this time, so the transcript is as it was.")
                    return
                }
                store.update(id) { $0.lines = lines }
                end(.transcript, id)
                // The new lines have no voices yet.
                _ = await SpeakerLabeler.identify(meetingID: id, store: store)
            } catch {
                end(.transcript, id, problem: error.localizedDescription)
            }
        }
    }

    /// Whether the far side's voices can be told apart: their sound was kept,
    /// and somebody there spoke.
    func canTellVoicesApart(_ meeting: Meeting) -> Bool {
        store.existingAudioURLs(for: meeting.id).system != nil && meeting.lines.contains { $0.speaker == "Others" }
    }

    func tellVoicesApart(_ id: UUID) {
        guard entitlements.allows(.speakerSplit) else { return entitlements.requestUpgrade(for: .speakerSplit) }
        guard !staged, !store.identifyingSpeakers.contains(id) else { return }
        problems[id]?[.speakers] = nil
        Task {
            if let problem = await SpeakerLabeler.identify(meetingID: id, store: store) {
                problems[id, default: [:]][.speakers] = problem
            }
        }
    }

    // MARK: - Names

    /// Asks the model who was talking, from how people introduce themselves
    /// and address each other. It proposes and never applies.
    private func suggestNames(_ id: UUID) {
        guard let meeting = meeting(id), meeting.speakerNames == nil, !askedForNames.contains(id) else { return }
        let transcript = meeting.transcriptText
        guard transcript.count >= 80 else { return }
        askedForNames.insert(id)
        let backend = settings.notesBackend
        Task {
            guard let names = try? await generator.suggestSpeakerNames(transcript: transcript, userName: settings.userName,
                                                                      backend: backend),
                  !names.isEmpty, self.meeting(id)?.speakerNames == nil else { return }
            heardNames[id] = names
        }
    }

    func useNames(_ id: UUID) {
        guard let names = heardNames.removeValue(forKey: id) else { return }
        store.update(id) { $0.speakerNames = ["Others": names.joined(separator: ", ")] }
    }

    /// Remembered as asked and declined, so it isn't asked again.
    func declineNames(_ id: UUID) {
        heardNames[id] = nil
        store.update(id) { if $0.speakerNames == nil { $0.speakerNames = [:] } }
    }

    /// A meeting Stop couldn't name, for one because the model wasn't there
    /// yet. Only ever replaces the placeholder.
    private func suggestTitle(_ id: UUID) {
        guard let meeting = meeting(id), meeting.isUnnamed, !askedForTitle.contains(id) else { return }
        let transcript = meeting.aiTranscript(userName: settings.userName)
        guard transcript.count >= 80 else { return }
        askedForTitle.insert(id)
        let hint = hint(for: meeting), backend = settings.notesBackend
        Task {
            guard let title = try? await generator.suggestTitle(transcript: transcript, languageHint: hint,
                                                                backend: backend) else { return }
            store.update(id) { if $0.isUnnamed { $0.title = title } }
        }
    }

    // MARK: - Shared

    private func meeting(_ id: UUID) -> Meeting? { store.meetings.first { $0.id == id } }

    private func hint(for meeting: Meeting) -> String {
        TranscriptLanguage(rawValue: meeting.language)?.notesHint ?? "the same language as the transcript"
    }

    private func begin(_ job: Job, _ id: UUID) {
        problems[id]?[job] = nil
        running[id, default: []].insert(job)
    }

    private func end(_ job: Job, _ id: UUID, problem: String? = nil) {
        running[id]?.remove(job)
        if let problem { problems[id, default: [:]][job] = problem }
    }

    #if DEBUG
    /// Puts a page into one of its states without a model, for a photograph.
    func stage(_ state: String, for meeting: Meeting) {
        let id = meeting.id
        switch state {
        case "writing":
            begin(.notes, id)
            writing[id] = meeting.notes.components(separatedBy: "\n").prefix(6).joined(separator: "\n")
        case "rewritten":
            before[id] = Written(notes: meeting.notes, generated: meeting.generatedNotes, templateID: meeting.templateID)
        case "followup":
            followUps[id] = """
                Hi Dana,

                Thanks for walking me through the pilot today. We keep the rollout to support for now, and come back to \
                sales once the follow-up is quick enough for their calls.

                I'll send the one-page summary for legal by Thursday.

                Best,
                Alex
                """
        case "problem":
            end(.rewrite, id, problem: "The notes writer isn't on this Mac yet. Connect to the internet once, then try again.")
        case "who":
            heardNames[id] = ["Dana"]
        default: break
        }
    }
    #endif
}

extension AppSettings {
    /// Where everything the model writes comes from: this Mac, or the cloud
    /// model you gave a key for.
    var notesBackend: NotesBackend {
        usingCloudNotes
            ? .cloudOpenAICompatible(baseURL: cloudBaseURL, apiKey: cloudAPIKey, model: cloudModel)
            : .localEmbedded(model: embeddedModelID)
    }
}

extension Meeting {
    /// Adds the steps that aren't there yet. The same step in other words
    /// can't be told from a new one, but the same words with and without
    /// "You:" in front can.
    mutating func addSteps(_ found: [String], userName: String = "") {
        var items = actionItems ?? []
        func bare(_ item: ActionItem) -> String {
            HomeList.step(item, userName: userName).text.lowercased()
                .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        }
        var known = Set(items.map(bare))
        for text in found {
            let item = ActionItem(text: text)
            if known.insert(bare(item)).inserted { items.append(item) }
        }
        actionItems = items.isEmpty ? nil : items
    }

    /// Takes a step out, along with the "[ ]" line of yours it came from,
    /// which would otherwise bring it back.
    mutating func removeStep(_ id: UUID) {
        guard let item = actionItems?.first(where: { $0.id == id }) else { return }
        actionItems?.removeAll { $0.id == id }
        if actionItems?.isEmpty == true { actionItems = nil }
        setYourLines((noteBlocks ?? []).filter { block in
            guard case .task(_, let body) = NoteMark.parse(block.text) else { return true }
            return body.caseInsensitiveCompare(item.text) != .orderedSame
        })
    }

    /// Your own lines, and with them the plain copy the notes writer reads
    /// and the steps they tick or add.
    mutating func setYourLines(_ blocks: [NoteBlock]) {
        guard blocks != (noteBlocks ?? []) else { return }
        noteBlocks = blocks.isEmpty ? nil : blocks
        let joined = blocks.map(\.text).joined(separator: "\n")
        userNotes = joined.isEmpty ? nil : joined
        syncActionItems(fromNoteBlocks: blocks)
    }
}
