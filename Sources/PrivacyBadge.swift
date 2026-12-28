import SwiftUI

/// A small, always-visible signal of where data goes. Green dot when
/// everything stays on the Mac; amber dot, and the service's own name, when
/// an external AI is in use (audio and transcription still stay on the Mac —
/// only the meeting's text goes out). The color lives in the dot; the text
/// stays neutral. `compact` shows just the dot and a short label (the full
/// sentence in the tooltip) for tight spots like the recording control bar.
struct PrivacyBadge: View {
    /// The external AI in use; nil when notes and Ask run on the Mac.
    let external: CloudConnection?
    var compact = false

    /// Text really leaves the Mac. A custom endpoint on this Mac (a local
    /// Ollama or LM Studio) is named too, but it is not a caution.
    private var leavesMac: Bool {
        guard let external else { return false }
        return !external.isOnThisMac
    }

    private var fullText: String {
        guard let external else { return "On-device · nothing leaves your Mac" }
        return external.isOnThisMac
            ? "Transcribed on your Mac · notes and Ask run through your own server at \(external.displayName), on this Mac"
            : "Transcribed on your Mac · the text of notes and Ask goes to \(external.displayName)"
    }

    private var shortText: String {
        external.map { "via \($0.displayName)" } ?? "On-device"
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(leavesMac ? Theme.amber : Theme.green)
                .frame(width: 6, height: 6)
            Text(compact ? shortText : fullText)
                .font(Theme.metaMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: compact ? 130 : nil)
                .fixedSize(horizontal: compact, vertical: false)
        }
        .padding(.horizontal, compact ? 0 : 8)
        .padding(.vertical, compact ? 0 : 3.5)
        .background(compact ? Color.clear : Theme.surface,
                    in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5)
            .strokeBorder(compact ? Color.clear : Theme.border, lineWidth: 1))
        .help(fullText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fullText)
    }
}
