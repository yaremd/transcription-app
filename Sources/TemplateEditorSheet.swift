import SwiftUI

/// Create, edit, and delete the user's own note templates (YAR-103, Pro).
/// Left: the list — built-ins shown read-only for reference, customs
/// editable. Right: the editor for the selected custom template. Deliberately
/// small: a template is a name, section headings, and one guidance line.
struct TemplateEditorSheet: View {
    @ObservedObject private var store = CustomTemplateStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var selectedID: String?
    @State private var name = ""
    @State private var sectionsText = ""
    @State private var guidance = ""
    @FocusState private var naming: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Note templates")
                    .font(Theme.title)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.linearQuietCompact)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            ThemeDivider()

            HStack(spacing: 0) {
                list
                    .frame(width: 200)
                Rectangle().fill(Theme.divider).frame(width: 1)
                editor
            }
        }
        .frame(width: 620, height: 440)
        .background(Theme.background)
    }

    // MARK: - List

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SectionLabel("Built-in")
                    .padding(.horizontal, 12)
                    .padding(.top, 14)
                    .padding(.bottom, 2)
                ForEach(NotesTemplate.all) { template in
                    Text(template.name)
                        .font(Theme.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                }
                SectionLabel("Yours")
                    .padding(.horizontal, 12)
                    .padding(.top, 16)
                    .padding(.bottom, 2)
                ForEach(store.templates) { template in
                    Button {
                        select(template)
                    } label: {
                        HStack {
                            Text(template.name.isEmpty ? "Untitled" : template.name)
                                .font(Theme.body)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(selectedID == template.id ? Theme.hover : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    select(store.add(name: "", sections: ["Summary"], guidance: ""))
                    // The field comes up with the template, a moment later.
                    Task { @MainActor in naming = true }
                } label: {
                    Label("New template", systemImage: "plus")
                        .font(Theme.body)
                }
                .buttonStyle(.linearQuietCompact)
                .padding(12)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.sidebar)
    }

    // MARK: - Editor

    @ViewBuilder
    private var editor: some View {
        if selectedID == nil {
            VStack(spacing: 6) {
                Text("Pick one of yours, or make a new one")
                    .font(Theme.bodyMedium)
                Text("A template decides the sections of the notes and what they pay attention to. It never changes the transcript.")
                    .font(Theme.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 330)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("Name")
                    TextField("Name", text: $name,
                              prompt: Text("Client kickoff, Supervision session…").foregroundStyle(.tertiary))
                        .linearField()
                        .focused($naming)
                        .onChange(of: name) { _, _ in save() }
                }
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("Sections, one on each line")
                    TextEditor(text: $sectionsText)
                        .font(Theme.body)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(maxHeight: .infinity)
                        .insetPanel(radius: 8)
                        .onChange(of: sectionsText) { _, _ in save() }
                        .accessibilityLabel("Sections, one on each line")
                }
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("Anything the notes should pay attention to")
                    TextEditor(text: $guidance)
                        .font(Theme.body)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(height: 70)
                        .insetPanel(radius: 8)
                        .onChange(of: guidance) { _, _ in save() }
                        .accessibilityLabel("Anything the notes should pay attention to")
                }

                HStack {
                    Button("Delete template") {
                        if let selectedID { store.remove(id: selectedID) }
                        selectedID = nil
                    }
                    .buttonStyle(.linearDestructiveCompact)
                    Spacer()
                    Text("Saved automatically")
                        .font(Theme.meta)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
    }

    private func select(_ template: NotesTemplate) {
        selectedID = template.id
        name = template.name
        sectionsText = template.sections.joined(separator: "\n")
        guidance = template.guidance
    }

    private func save() {
        guard let selectedID else { return }
        let sections = sectionsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        store.update(NotesTemplate(id: selectedID,
                                   name: name.trimmingCharacters(in: .whitespaces),
                                   sections: sections.isEmpty ? ["Summary"] : sections,
                                   guidance: guidance.trimmingCharacters(in: .whitespaces)))
    }
}
