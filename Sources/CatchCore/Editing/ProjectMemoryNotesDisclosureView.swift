import AppKit
import SwiftUI

// MARK: - Reusable Project Notes, Brief & Reference Links Disclosure

public struct ProjectMemoryNotesDisclosureView: View {
    public let memory: ProjectMemory
    public let onSaveBrief: (String) -> Void
    public let onAddNote: (String) -> Void
    public let onAddLink: (String, String?) -> Void
    public let onRemoveLink: ((String) -> Void)?

    @State private var isExpanded: Bool = false
    @State private var briefDraft: String = ""
    @State private var noteDraft: String = ""
    @State private var linkURLDraft: String = ""
    @State private var linkTitleDraft: String = ""
    @State private var localError: String?

    public init(
        memory: ProjectMemory,
        onSaveBrief: @escaping (String) -> Void,
        onAddNote: @escaping (String) -> Void,
        onAddLink: @escaping (String, String?) -> Void,
        onRemoveLink: ((String) -> Void)? = nil
    ) {
        self.memory = memory
        self.onSaveBrief = onSaveBrief
        self.onAddNote = onAddNote
        self.onAddLink = onAddLink
        self.onRemoveLink = onRemoveLink
    }

    private var summaryBadge: String {
        var parts: [String] = []
        if let brief = memory.brief, !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("brief")
        }
        if !memory.notes.isEmpty {
            parts.append("\(memory.notes.count) note\(memory.notes.count == 1 ? "" : "s")")
        }
        if !memory.referenceLinks.isEmpty {
            parts.append("\(memory.referenceLinks.count) link\(memory.referenceLinks.count == 1 ? "" : "s")")
        }
        if !memory.decisions.isEmpty {
            parts.append("\(memory.decisions.count) decision\(memory.decisions.count == 1 ? "" : "s")")
        }
        return parts.isEmpty ? "empty" : parts.joined(separator: " · ")
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                // 1. Project Brief Editor
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Project Brief")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Save Brief") {
                            if briefDraft.count > ProjectMemory.maxBriefCharacters {
                                localError = "Brief exceeds \(ProjectMemory.maxBriefCharacters) characters."
                                return
                            }
                            localError = nil
                            onSaveBrief(briefDraft)
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                    }
                    TextEditor(text: $briefDraft)
                        .font(.caption)
                        .frame(minHeight: 54, maxHeight: 92)
                        .padding(3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                        .accessibilityLabel("Project Brief")
                }

                // 2. Project Notes
                VStack(alignment: .leading, spacing: 5) {
                    Text("Notes (\(memory.notes.count))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if !memory.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(memory.notes.suffix(6)) { note in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(note.source.rawValue.uppercased())
                                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                                    Text(note.text)
                                        .font(.caption2)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
                    }

                    HStack(spacing: 6) {
                        TextField("Add a project note…", text: $noteDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            .onSubmit { submitNote() }
                        Button("Add") { submitNote() }
                            .controlSize(.small)
                            .disabled(noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                // 3. Reference Links (stored only, never fetched)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Reference Links (stored only, never fetched)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if !memory.referenceLinks.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(memory.referenceLinks) { link in
                                HStack(spacing: 6) {
                                    Image(systemName: "link")
                                        .font(.caption2)
                                        .foregroundStyle(Color.accentColor)
                                    Text(link.title ?? link.url)
                                        .font(.caption2)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(link.url)
                                    Spacer()
                                    if let url = URL(string: link.url) {
                                        Button("Open") { NSWorkspace.shared.open(url) }
                                            .controlSize(.mini)
                                            .buttonStyle(.borderless)
                                    }
                                    if let onRemoveLink {
                                        Button {
                                            onRemoveLink(link.url)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Remove reference link")
                                    }
                                }
                            }
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
                    }

                    HStack(spacing: 6) {
                        TextField("https://…", text: $linkURLDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                        TextField("Title (optional)", text: $linkTitleDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            .frame(maxWidth: 120)
                        Button("Save Link") { submitLink() }
                            .controlSize(.small)
                            .disabled(linkURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if let localError {
                    Text(localError)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                Label("Project Notes & Memory", systemImage: "note.text")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(summaryBadge)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )
        )
        .onAppear {
            briefDraft = memory.brief ?? ""
        }
        .onChange(of: memory.brief) { _, newVal in
            let incoming = newVal ?? ""
            if incoming != briefDraft {
                briefDraft = incoming
            }
        }
    }

    private func submitNote() {
        let trimmed = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.count > ProjectMemory.maxNoteCharacters {
            localError = "Note exceeds \(ProjectMemory.maxNoteCharacters) characters."
            return
        }
        localError = nil
        onAddNote(trimmed)
        noteDraft = ""
    }

    private func submitLink() {
        let raw = linkURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let valid = try ProjectMemoryStore.validateReferenceURL(raw)
            localError = nil
            let title = linkTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            onAddLink(valid, title.isEmpty ? nil : title)
            linkURLDraft = ""
            linkTitleDraft = ""
        } catch {
            localError = error.localizedDescription
        }
    }
}
