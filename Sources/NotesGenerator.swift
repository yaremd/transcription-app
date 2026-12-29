import Foundation
import NaturalLanguage

/// Where notes are generated. On-device by default (a local MLX model, fully
/// offline); cloud only when the user opts in with their own key.
enum NotesBackend {
    /// On-device MLX model (the shipping default). `model` is a Hugging Face repo id.
    case localEmbedded(model: String)
    case cloudOpenAICompatible(baseURL: String, apiKey: String, model: String)
}

/// Turns a transcript (and the user's rough notes) into structured meeting
/// notes. Builds one prompt and sends it to whichever backend is selected —
/// the on-device MLX model by default, or a cloud model if the user opts in.
final class NotesGenerator {
    struct GenerationError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// With `onPartial`, the notes stream in as they are written (on device;
    /// the cloud backend answers in one piece) — the callback gets the whole
    /// text so far each time it grows.
    func generate(transcript: String,
                  userNotes: String,
                  template: NotesTemplate,
                  languageHint: String,
                  hardToHear: Bool = false,
                  backend: NotesBackend,
                  onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let language = Self.writeLanguage(hint: languageHint, transcript: transcript)
        let prompt = buildPrompt(transcript: transcript, userNotes: userNotes,
                                 template: template, language: language, hardToHear: hardToHear)
        let result = try await dispatch(system: prompt.system, user: prompt.user, backend: backend, onPartial: onPartial)
        // The small on-device model can occasionally leak a run of another
        // language's script into long notes; if that happens, regenerate once.
        if hasForeignScriptLeak(result, language: language) {
            return try await dispatch(system: prompt.system, user: prompt.user, backend: backend, onPartial: onPartial)
        }
        return result
    }

    /// Proposes a short, specific title saying what the conversation was about.
    func suggestTitle(transcript: String, languageHint: String, backend: NotesBackend) async throws -> String {
        let language = Self.writeLanguage(hint: languageHint, transcript: transcript)
        let system = """
        You name conversations. Given a meeting transcript, reply with ONLY a short title \
        (3–6 words) saying concretely what was discussed — specific topics, names, decisions. \
        Never generic ("Meeting", "Discussion", "Conversation"), no quotes, no trailing period, \
        no explanation — just the title. Write the title in \(language) — use \(language) only.
        """
        let raw = try await dispatch(system: system, user: clippedForTitle(transcript), backend: backend)
        let title = Self.cleanedTitle(raw)
        guard !title.isEmpty else {
            throw GenerationError(message: "The model returned no usable title.")
        }
        return title
    }

    /// A title needs the gist, not the whole meeting: keep the opening (topic
    /// setup) and the ending (conclusions) of long transcripts.
    private func clippedForTitle(_ transcript: String) -> String {
        let maxHead = 2500, maxTail = 1500
        guard transcript.count > maxHead + maxTail else { return transcript }
        return transcript.prefix(maxHead) + "\n…\n" + transcript.suffix(maxTail)
    }

    /// Longest title we keep. The model is asked for 3–6 words and usually
    /// obliges; this is the backstop for when it does not.
    static let titleLimit = 60

    /// First non-empty line of the reply, stripped of quotes/markdown/period.
    static func cleanedTitle(_ raw: String) -> String {
        var line = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        line = line.replacingOccurrences(of: "**", with: "")
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”«»#–- "))
        while line.hasSuffix(".") { line.removeLast() }
        line = line.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return Self.clipped(line, to: titleLimit)
    }

    /// Cuts an over-long title back to its last whole word, so it reads as a
    /// short title rather than a sentence that ran out of room. A 62-character
    /// title used to arrive as "Discussion on Fainemisto Festival and Legal
    /// Services Compari".
    ///
    /// Trailing conjunctions and prepositions go too: "… Festival and" dangles
    /// exactly as badly as "… Compari", it just does it in real words. If the
    /// first word alone is somehow longer than the limit there is no word
    /// boundary to cut on, so the hard cut stands — a very long title beats an
    /// empty one.
    static func clipped(_ title: String, to limit: Int) -> String {
        guard title.count > limit else { return title }
        var words = String(title.prefix(limit)).split(separator: " ").map(String.init)
        if words.count > 1 { words.removeLast() }          // the word the cut landed inside
        while let last = words.last, words.count > 1,
              danglingTitleWords.contains(last.lowercased()) {
            words.removeLast()
        }
        let clipped = words.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ",;:–- "))
        return clipped.isEmpty ? String(title.prefix(limit)).trimmingCharacters(in: .whitespaces) : clipped
    }

    /// Words a title must not end on once it has been cut short.
    private static let danglingTitleWords: Set<String> = [
        "and", "or", "but", "the", "a", "an", "of", "for", "to", "in", "on",
        "at", "with", "from", "by", "about", "as", "into", "over", "vs",
        "і", "та", "й", "з", "до", "для", "про", "на", "у", "в", "the",
    ]

    /// Reads the transcript for the names of the people on the far side, from
    /// how they introduce themselves and address each other. Empty when it
    /// doesn't give them away.
    func suggestSpeakerNames(transcript: String, userName: String, heardWell: Bool = true, backend: NotesBackend) async throws -> [String] {
        let system = """
        Identify the real names of the conversation participants from the transcript. \
        Lines labeled "You" are the app's user; lines labeled "Others" — or by voice as "S1", "S2", … — are everyone else on the call. \
        Use only self-introductions and how people address each other — never invent a name. \
        Reply with EXACTLY two lines and nothing else:
        You: <name or UNKNOWN>
        Others: <name(s), comma-separated, or UNKNOWN>
        Keep names spelled exactly as in the transcript.
        """
        let raw = try await dispatch(system: system, user: clippedForTitle(transcript), backend: backend)
        return Self.farSideNames(in: raw, transcript: transcript, userName: userName, heardWell: heardWell)
    }

    /// The far side's names out of the model's answer: only those somebody
    /// said, and not your own. A small model that is asked for names would
    /// rather make one up than say it doesn't know ("Sarah", in a meeting
    /// where nobody was called anything). Where the words themselves are in
    /// doubt, one that looks like a name may be any word that was misheard
    /// ("Дов'ячи" for "До речі"), so there a name has to be said twice.
    static func farSideNames(in answer: String, transcript: String, userName: String, heardWell: Bool = true) -> [String] {
        let prefix = "others:"
        guard let line = answer.components(separatedBy: .newlines)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { $0.lowercased().hasPrefix(prefix) }) else { return [] }
        let said = transcript.components(separatedBy: .newlines).flatMap { line in
            // What was said, without who said it.
            words(in: line.firstIndex(of: ":").map { String(line[line.index(after: $0)...]) } ?? line)
                .filter { $0.first?.isUppercase == true }
        }
        let enough = heardWell ? 1 : 2
        let names = String(line.dropFirst(prefix.count))
            .replacingOccurrences(of: " and ", with: ",")
            .components(separatedBy: CharacterSet(charactersIn: ",;&"))
            .map { name in
                words(in: name).filter { word in
                    word.first?.isUppercase == true && word != "UNKNOWN" && said.filter { isCalled(word, $0) }.count >= enough
                }.joined(separator: " ")
            }
            .filter { !$0.isEmpty && $0.count <= 40 }
        return HomeList.tidy(names, without: userName)
    }

    private static func words(in text: String) -> [String] {
        text.split { !$0.isLetter && !"'’-".contains($0) }.map(String.init)
    }

    /// Whether a word somebody said is this name. In some languages a name
    /// ends differently when its owner is spoken to: Дана is called Дано,
    /// Тарас is called Тарасе.
    private static func isCalled(_ name: String, _ word: String) -> Bool {
        let name = name.lowercased(), word = word.lowercased()
        if name == word { return true }
        let vowels = "aeiouyаеєиіїоуюяёэы"
        guard name.count >= 3, let ending = word.last, vowels.contains(ending) else { return false }
        if word.dropLast() == name { return true }
        return name.last.map(vowels.contains) == true && word.dropLast() == name.dropLast()
    }

    /// Answers a question about the meeting, streaming the reply as it is
    /// written. On device the conversation remembers the transcript it has
    /// already read (see `MLXEngine.ask`), so asking during a meeting only
    /// pays for what was said since the last question; the cloud backend is
    /// sent the whole transcript each time and answers in one piece. Files
    /// put beside the question (`documents`) go in front of it, under their
    /// names, in both cases.
    func ask(question: String,
             meetingID: UUID,
             lines: [AskTranscriptFeed.Line],
             transcriptText: String,
             participants: String?,
             languageHint: String,
             backend: NotesBackend,
             documents: [AskDocument] = []) async throws -> AsyncThrowingStream<String, Error> {
        let language = Self.writeLanguage(hint: languageHint, transcript: transcriptText)
        var system = """
        You answer questions about a meeting using ONLY its transcript and the files the asker attaches. The transcript reaches you in pieces as the meeting goes on — later messages add what was said since. \
        Each line reads "[time] Speaker: words". Lines labeled "You" were spoken by the person asking you — address them as "you", never as "the user". \
        "Others" and voice labels ("S1", "S2", …) are the other participants — each voice label is one distinct person. \
        Lines labeled "On screen" are text read from the asker's screen at that moment — a shared slide or document; context, not speech. \
        A block labeled ATTACHED is a file the asker put beside their question — a document they brought, not something anyone said; use it when the question is about it, and say so when it and the transcript disagree. \
        If neither the transcript nor an attached file holds the answer, say you don't see it in the meeting so far. \
        Be concise and factual. \(languageRule(language))
        """
        if let participants, !participants.isEmpty {
            system += "\n\(participants)"
        }
        let attached = AskDocument.promptBlock(documents)
        switch backend {
        case let .localEmbedded(model):
            do {
                return try await MLXEngine.shared.ask(meetingID: meetingID, instructions: system,
                                                      lines: lines, question: question,
                                                      attachments: attached.isEmpty ? nil : attached, modelID: model)
            } catch let error as MLXEngine.EngineError {
                throw GenerationError(message: error.message)
            }
        case let .cloudOpenAICompatible(baseURL, apiKey, model):
            var user = "TRANSCRIPT:\n\(transcriptText)\n\n"
            if !attached.isEmpty { user += attached + "\n\n" }
            user += "QUESTION: \(question)"
            let reply = try await sendOpenAICompatible(baseURL: baseURL, apiKey: apiKey, model: model,
                                                       system: system, user: user)
            return AsyncThrowingStream { continuation in
                continuation.yield(reply)
                continuation.finish()
            }
        }
    }

    /// Rewrites existing notes per an instruction, staying faithful to the transcript.
    func reshape(currentNotes: String, transcript: String, instruction: String,
                 languageHint: String, backend: NotesBackend) async throws -> String {
        let language = Self.writeLanguage(hint: languageHint, transcript: transcript)
        let system = """
        You rewrite meeting notes according to an instruction, staying faithful to the transcript \
        and inventing nothing. Keep clear Markdown formatting. \(languageRule(language))
        """
        let user = "TRANSCRIPT:\n\(transcript)\n\nCURRENT NOTES:\n\(currentNotes)\n\nINSTRUCTION: \(instruction)"
        return try await dispatch(system: system, user: user, backend: backend)
    }

    /// Drafts a ready-to-send follow-up message from the meeting. `names` are
    /// the others, as far as the app knows them.
    func draftFollowUp(transcript: String, notes: String, sender: String, names: [String], languageHint: String,
                       backend: NotesBackend) async throws -> String {
        let language = Self.writeLanguage(hint: languageHint, transcript: transcript)
        let system = followUpPrompt(sender: sender, names: names, language: language)
        var user = "TRANSCRIPT:\n\(transcript)"
        if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            user += "\n\nNOTES:\n\(notes)"
        }
        return Self.withoutBlanks(try await dispatch(system: system, user: user, backend: backend))
    }

    /// Nothing in it reads like a line of an email: a small model hands an
    /// example back as if somebody had said it. The same goes for names. Told
    /// to greet people by name it makes the names up, so it is told which.
    func followUpPrompt(sender: String, names: [String], language: String) -> String {
        let sender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let greeting = names.isEmpty ? "a greeting that names nobody, because the others' names aren't known"
            : "a greeting to \(HomeList.spoken(names))"
        return """
        Write the short, friendly follow-up email that the app's user sends to the others after this \
        meeting, based only on the transcript (and notes if given). \
        The user's lines are labeled "You". Write as them, in the first person: what they took on is \
        "I'll", never their own name followed by "will". \
        Give it a subject line, \(greeting), what was decided, who does what next, \
        and a sign-off \(sender.isEmpty ? "without a name, because the user's isn't known" : "as \(sender)"). \
        Leave out anything nobody said or took on, and never make up a name. It must be ready to send, \
        so never write a placeholder in brackets. \
        Plain text: short paragraphs, "- " before the items of a list, no Markdown, no headings, no bold. \
        \(languageRule(language))
        """
    }

    /// Without the lines that are nothing but a blank to fill in ("[Your
    /// Name]"), which a small model leaves however firmly it is told not to.
    static func withoutBlanks(_ email: String) -> String {
        email.components(separatedBy: "\n")
            .filter { $0.range(of: #"^\s*\[[^\[\]]+\][.,]?\s*$"#, options: .regularExpression) == nil }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts concrete action items from the meeting as a list of strings.
    func extractActionItems(transcript: String, notes: String, languageHint: String, hardToHear: Bool = false,
                            backend: NotesBackend) async throws -> [String] {
        let language = Self.writeLanguage(hint: languageHint, transcript: transcript)
        let youSpeak = transcript.hasPrefix("You: ") || transcript.contains("\nYou: ")
        let system = stepsPrompt(language: language, youSpeak: youSpeak, hardToHear: hardToHear)
        var user = "TRANSCRIPT:\n\(transcript)"
        if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            user += "\n\nNOTES:\n\(notes)"
        }
        return steps(in: try await dispatch(system: system, user: user, backend: backend))
    }

    /// In words only, like `followUpPrompt`: an example of a step came back
    /// as a step, in meetings where nobody had said anything of the kind.
    /// Where no line is the user's, as in a recording made elsewhere, it says
    /// nothing of "You" either: somebody else's task came back as theirs.
    func stepsPrompt(language: String, youSpeak: Bool = true, hardToHear: Bool = false) -> String {
        let you = "Write \"You\" for the app's user, whose lines are labeled \"You\", even when their name is known. For anyone else use"
        return """
        List the tasks that are left to do after this meeting: what somebody in the transcript said they \
        will do, or was asked to do. A decision, an opinion, or something already done is not a task. \
        When somebody is asked and says yes, the task belongs to the one who said yes. \
        Output ONLY the tasks, each one once, one per line, with no numbering, bullets, or extra commentary. \
        Begin each line with who will do it, then a colon, then the task in a few words of your own, \
        starting with a verb. \
        \(youSpeak ? you : "Use") the name the transcript has for them. \
        If nobody took the task on, write it without a name. If there are no tasks, output exactly: NONE. \
        \(hardToHear ? "The recording was hard to hear, so many words of the transcript are wrong. List a task only where the lines around it make plain what it is. " : "")\
        \(languageRule(language))
        """
    }

    /// The answer's lines as steps. "NONE", for the whole meeting or for one
    /// person in it, is no step.
    func steps(in answer: String) -> [String] {
        answer.components(separatedBy: .newlines).map(stripBullet).filter { line in
            let task = line.firstIndex(of: ":").map { line[line.index(after: $0)...] } ?? line[...]
            let word = task.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
            return !word.isEmpty && word.uppercased() != "NONE"
        }
    }

    private func stripBullet(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        while let first = s.first, "-*•".contains(first) {
            s.removeFirst()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        if let r = s.range(of: "^[0-9]+[.)]\\s*", options: .regularExpression) {
            s.removeSubrange(r)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private func dispatch(system: String, user: String, backend: NotesBackend,
                          onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let answer = switch backend {
        case let .localEmbedded(model):
            try await sendEmbedded(model: model, system: system, user: user, onPartial: onPartial)
        case let .cloudOpenAICompatible(baseURL, apiKey, model):
            try await sendOpenAICompatible(baseURL: baseURL, apiKey: apiKey, model: model, system: system, user: user)
        }
        return Self.withPageLabels(answer, asked: user)
    }

    /// In Ukrainian notes "Speaker 1" comes back as "Спикер 1" now and then:
    /// the Russian word, and not what the page calls that voice. Or as
    /// "Сторінка 1", which is a page of a book. That is only taken for a voice
    /// where the meeting itself (`asked`) never mentions a page.
    static func withPageLabels(_ answer: String, asked: String) -> String {
        let aboutPages = asked.range(of: #"сторін(к|ц|ок)"#, options: [.regularExpression, .caseInsensitive]) != nil
        let words = aboutPages ? "п[иі]кер" : "(?:п[иі]кер|торінк|торінц)"
        return answer.replacingOccurrences(of: #"\b[Сс]\#(words)\p{L}* (?=\d)"#, with: "Speaker ", options: .regularExpression)
    }

    // MARK: - Language

    /// Languages the notes may be written in — the same ones the transcriber is
    /// allowed to produce (see `TranscriptLanguage.allowedCodes`).
    ///
    /// Russian was one of them until 2026-12-29, for the Ukrainian that Whisper
    /// writes down in Russian when it hears badly. That is what it did: the
    /// title, the notes and the next steps of a Ukrainian talk all came out in
    /// Russian. Seal offers Ukrainian and English, so Cyrillic is Ukrainian.
    ///
    /// Constraining this is the whole point. Left free, `NLLanguageRecognizer`
    /// chooses from every language it knows, and on 2026-08-03 it read a
    /// 46-minute English meeting as **Swedish** — sv 0.32, nb 0.28, da 0.19,
    /// with English fourth at 0.19. Technical English full of proper nouns
    /// ("Stellar Edge", "Vasu", "ALVCA") and clipped, fragmentary speech is
    /// apparently very Scandinavian. The notes, the key points, the decisions
    /// and the meeting's title all came out in Swedish, a language nobody on
    /// the call speaks. Restricted to the languages the app can actually
    /// hear, the same transcript resolves to English at 1.00.
    static let notesLanguages: Set<NLLanguage> = [.ukrainian, .english]

    /// The concrete language to write in. An explicit user choice (Ukrainian /
    /// English) is trusted as-is; the vague auto hint ("the same language as the
    /// transcript") is resolved to the transcript's detected language, so the
    /// on-device model gets a firm target instead of drifting to English.
    static func writeLanguage(hint: String, transcript: String) -> String {
        guard hint.range(of: "same language", options: .caseInsensitive) != nil else { return hint }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = Array(notesLanguages)
        recognizer.processString(transcript)
        switch recognizer.dominantLanguage {
        case .ukrainian: return "Ukrainian"
        case .english: return "English"
        // Unreachable while the constraint holds, and if it ever stops holding
        // the right answer is "match the transcript", not a language picked out
        // of fifty that the meeting was never in.
        case .some, .none: return hint
        }
    }

    /// A firm single-language instruction — the small model otherwise switches
    /// or mixes languages, especially when the target isn't English.
    private func languageRule(_ language: String) -> String {
        "Write everything in \(language). Use \(language) only — do not switch to or mix in any other language."
    }

    /// True when the text carries a non-trivial run of CJK script while the
    /// target language isn't CJK — the on-device model's rare cross-language leak.
    private func hasForeignScriptLeak(_ text: String, language: String) -> Bool {
        let cjkTargets: Set<String> = ["Chinese", "Japanese", "Korean"]
        guard !cjkTargets.contains(language) else { return false }
        let count = text.unicodeScalars.reduce(into: 0) { total, scalar in
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) {
                total += 1
            }
        }
        return count >= 5
    }

    // MARK: - Prompt

    /// The notes prompt. Internal so a test can hold it to its wording: the
    /// transcript labels its speaker "You", and a model told that "You" is
    /// "the app's user" writes "The user discussed…" through every section.
    func buildPrompt(transcript: String, userNotes: String,
                     template: NotesTemplate, language: String, hardToHear: Bool = false) -> (system: String, user: String) {
        // A place for decisions is a place the model fills. Your own notes are
        // not in doubt, and a template you picked keeps its shape.
        let onlyTheGist = hardToHear && userNotes.isEmpty && template.id == NotesTemplate.general.id
        let sectionList = (onlyTheGist ? ["Summary"] : template.sections).map { "## \($0)" }.joined(separator: "\n")

        var system = """
        You are a meeting-notes assistant. You will receive a transcript of a spoken conversation. \
        Lines labeled "You" were spoken by the person these notes are for; lines labeled "Others" are the other participants. Far-side lines may instead carry a voice label — "S1", "S2", … or "Speaker 1", "Speaker 2", … — each of which is one distinct participant; the PARTICIPANTS header, when present, gives their real names. \
        Lines labeled "On screen" are text Seal read from that person's screen at that moment — a shared slide or document; use them as context for what was discussed, never as something anyone said. \
        Write these as that person's own meeting notes: call people by the names the PARTICIPANTS header gives. Where "You" has no name, write impersonally ("Discussed…", "Agreed to…") or in the first person — never as "the user" or "the speaker".
        """
        if !template.guidance.isEmpty {
            system += "\nContext: \(template.guidance)"
        }
        system += """


        Produce clear, faithful notes using exactly these Markdown sections:
        \(sectionList)
        """
        if !userNotes.isEmpty {
            system += """


            The user also jotted their own rough notes during the meeting (provided after "USER NOTES"). \
            Treat those as the priority: expand, organize, and complete them using the transcript. \
            Where the transcript adds relevant detail the user didn't capture, include it — but never contradict the user's notes. \
            Lines marked "★ IMPORTANT" are moments the user explicitly starred: cover each one clearly in the notes. \
            Lines marked "[todo]" or "[done]" are tasks the user tracked — reflect them, with their state, wherever the notes cover actions.
            """
        }
        if hardToHear {
            system += """


            This recording was hard to hear: many words of the transcript are wrong, and some lines mean nothing. \
            Begin by saying in one short sentence that the recording was hard to hear and these notes may be wrong. \
            Then write only what several lines make clear together, in general words, and leave out the rest. \
            \(onlyTheGist ? "Two or three sentences on what was talked about are enough, without names, numbers, decisions or tasks." : "Report a decision only where somebody plainly agrees to it.")
            """
        }
        system += """


        Rules: be concise and never invent anything not supported by the transcript. If a section \
        would have nothing to report, omit that section entirely — heading and all — rather than \
        writing a placeholder like "—" or "None". \(languageRule(language))
        """

        let user = userNotes.isEmpty
            ? transcript
            : "TRANSCRIPT:\n\(transcript)\n\nUSER NOTES:\n\(userNotes)"
        return (system, user)
    }

    // MARK: - Local (embedded MLX)

    /// Runs the prompt on the on-device MLX model. This is the shipping default —
    /// fully offline, nothing leaves the Mac. The model auto-downloads on first use.
    private func sendEmbedded(model: String, system: String, user: String,
                              onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        do {
            return try await MLXEngine.shared.generate(system: system, user: user, maxTokens: 2048,
                                                       modelID: model, onPartial: onPartial)
        } catch let error as MLXEngine.EngineError {
            throw GenerationError(message: error.message)
        }
    }

    // MARK: - Cloud (OpenAI-compatible)

    private func sendOpenAICompatible(baseURL: String, apiKey: String, model: String,
                                      system: String, user: String) async throws -> String {
        var base = baseURL.trimmingCharacters(in: .whitespaces)
        if base.hasSuffix("/") { base.removeLast() }
        guard let endpoint = URL(string: base + "/chat/completions") else {
            throw GenerationError(message: "The cloud base URL in Settings isn't valid.")
        }
        let payload: [String: Any] = [
            "model": model,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 120

        let (data, response) = try await send(request,
            unreachable: "Couldn't reach the cloud model. Check the base URL in Settings and your connection.")
        try checkStatus(response, data, context: "The cloud API")

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw GenerationError(message: "Couldn't read the cloud model's reply. Check the model name in Settings.")
        }
        return try nonEmpty(content)
    }

    // MARK: - Helpers

    private func send(_ request: URLRequest, unreachable: String) async throws -> (Data, URLResponse) {
        do {
            return try await URLSession.shared.data(for: request)
        } catch {
            throw GenerationError(message: "\(unreachable) (\(error.localizedDescription))")
        }
    }

    private func checkStatus(_ response: URLResponse, _ data: Data, context: String) throws {
        guard let http = response as? HTTPURLResponse else {
            throw GenerationError(message: "Unexpected response from \(context).")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw GenerationError(message: "\(context) returned status \(http.statusCode). \(body.prefix(300))")
        }
    }

    private func nonEmpty(_ content: String) throws -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw GenerationError(message: "The model returned an empty response. Try again, or switch the notes model.")
        }
        return trimmed
    }
}
