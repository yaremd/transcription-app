import Foundation

/// One turn of an Ask conversation.
struct AskMessage: Identifiable, Equatable {
    enum Role { case user, assistant }
    let id = UUID()
    let role: Role
    var text: String
    /// The files that went with the question.
    var attachments: [AskAttachment] = []
    /// Still arriving — the reply grows as the model writes it.
    var streaming = false
}

/// Ask threads live here rather than in a page's view state, so a
/// conversation begun during the meeting is still there on its saved page
/// after Stop. In memory only: nothing about a question is ever written to
/// disk.
final class AskStore: ObservableObject {
    static let shared = AskStore()
    @Published var threads: [UUID: [AskMessage]] = [:]
    @Published var busy: Set<UUID> = []
    /// Meetings whose answer is up above their bar.
    @Published var showing: Set<UUID> = []
    private var drafts: [UUID: AskDraft] = [:]

    /// The question being written for a meeting.
    func draft(for meetingID: UUID) -> AskDraft {
        if let draft = drafts[meetingID] { return draft }
        let draft = AskDraft()
        drafts[meetingID] = draft
        return draft
    }
}

/// A question being written, and the files going with it. It belongs to the
/// meeting, not to a box, so a half-typed question is still there when the
/// recording becomes the saved page.
final class AskDraft: ObservableObject {
    @Published var text = ""
    @Published var attachments: [AskAttachment] = []
}

/// What a question is asked against. The closures read the transcript at
/// send time, so a question asked mid-meeting sees everything said up to
/// that second.
struct AskContext {
    let meetingID: UUID
    let languageHint: String
    let backend: NotesBackend
    /// The transcript as the on-device conversation reads it.
    let lines: () -> [AskTranscriptFeed.Line]
    /// The transcript as one block — the cloud backend, and language detection.
    let transcriptText: () -> String
    /// "PARTICIPANTS: You = Dmytro; S1 = Daniel", when names are known.
    let participants: () -> String?
    /// What to say as long as there is no transcript to answer from.
    let withoutLines: () -> String
}
