import AppKit
import SwiftUI

// MARK: - Review & QA Inspector Tab (Threaded Revision Notes, Before/After Frame Evidence, Stage 6 Loop & 4-Layer QA Cards)

enum RevisionFilterOption: String, CaseIterable, Identifiable {
    case all = "All"
    case open = "Open"
    case resolved = "Resolved"
    var id: String { rawValue }
}

struct InspectorReviewQATabView: View {
    @ObservedObject var model: TakeReviewModel
    @ObservedObject var controller: HyperFramesEditController
    let highlightedNoteID: String?

    @State private var statusFilter: RevisionFilterOption = .all
    @State private var replyDrafts: [String: String] = [:]
    @State private var expandedReplyNoteID: String?
    @State private var inspectedImagePath: String?

    private var filteredNotes: [RevisionLedgerNote] {
        switch statusFilter {
        case .all:
            return controller.revisionLedger.notes
        case .open:
            return controller.revisionLedger.notes.filter { $0.status == .open }
        case .resolved:
            return controller.revisionLedger.notes.filter { $0.status == .resolved }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                revisionNotesSection
                Divider()
                fourLayerQASection
            }
            .padding(14)
        }
        .sheet(isPresented: Binding(
            get: { inspectedImagePath != nil },
            set: { if !$0 { inspectedImagePath = nil } }
        )) {
            if let path = inspectedImagePath, let img = NSImage(contentsOfFile: path) {
                VStack(spacing: 12) {
                    HStack {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.headline)
                        Spacer()
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                        .controlSize(.small)
                        Button("Close") { inspectedImagePath = nil }
                            .keyboardShortcut(.cancelAction)
                    }
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 780, maxHeight: 560)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .padding(18)
                .frame(minWidth: 520, minHeight: 420)
            }
        }
    }

    // MARK: - Threaded Revision Notes (Bidirectional revision-ledger.json)

    private var revisionNotesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Revision Notes", systemImage: "bubble.left.and.text.bubble.right.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                let openCount = controller.openRevisionNotes.count
                if openCount > 0 {
                    Text("\(openCount) open")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                }
                Spacer()
                Button("Import JSON…") {
                    controller.importRevisionLedgerFromPanel()
                }
                .controlSize(.mini)
                .help("Merge notes exported from browser video-review-canvas")
                Button("Export JSON…") {
                    controller.exportRevisionLedgerFromPanel()
                }
                .controlSize(.mini)
                .help("Export schemaVersion 2 revision-ledger.json")
            }

            HStack(spacing: 8) {
                Picker("Filter", selection: $statusFilter) {
                    ForEach(RevisionFilterOption.allCases) { opt in
                        Text(opt.rawValue).tag(opt)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 200)

                Spacer()

                Button {
                    model.openInlineCommentComposer()
                } label: {
                    Label("Pin Note [C]", systemImage: "pin.fill")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            // Primary 1-Click Stage 6 Revision Loop CTA
            Button {
                controller.startRevisionRoundFromOpenNotes(
                    currentPlaybackURL: model.source,
                    enableBridgeAndSelect: true
                )
            } label: {
                Label(
                    "Run Revision Round from \(controller.openRevisionNotes.count) Open Note\(controller.openRevisionNotes.count == 1 ? "" : "s")",
                    systemImage: "arrow.triangle.2.circlepath.circle.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.regular)
            .disabled(controller.jobState.isRunning || controller.openRevisionNotes.isEmpty)
            .help("Grabs exact PNG frames for every open note, runs Stage 6 revision loop, renders v(N+1).mp4, and populates before/after evidence.")

            if filteredNotes.isEmpty {
                VStack(spacing: 6) {
                    Text("No \(statusFilter == .all ? "" : statusFilter.rawValue.lowercased() + " ")revision notes yet.")
                        .font(.caption.weight(.medium))
                    Text("Pause on any frame and press C (or click Comment at Frame) to pin a note with an automatic PNG frame grab.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(filteredNotes.enumerated()), id: \.element.id) { index, note in
                        revisionNoteCard(note: note, index: index + 1)
                    }
                }
            }
        }
    }

    private func revisionNoteCard(note: RevisionLedgerNote, index: Int) -> some View {
        let isHighlighted = highlightedNoteID == note.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("#\(index)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(note.status == .resolved ? Color.green : Color.accentColor))

                Button {
                    model.seek(to: note.t, pause: true)
                } label: {
                    Text("\(note.version) · \(HyperFramesFrameMarker.formatTimecode(note.t)) · f\(note.frame)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Jump player to frame \(note.frame)")

                Spacer()

                Text(note.status == .resolved ? "Resolved" : "Open")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(note.status == .resolved ? .green : .orange)

                Button(note.status == .resolved ? "Reopen" : "Resolve") {
                    controller.setRevisionNoteStatus(
                        commentId: note.id,
                        status: note.status == .resolved ? .open : .resolved
                    )
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
            }

            HStack(alignment: .top, spacing: 8) {
                if let grabPath = note.frameGrabPath, let thumb = NSImage(contentsOfFile: grabPath) {
                    Button {
                        inspectedImagePath = grabPath
                    } label: {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("Inspect captured frame grab")
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(note.text)
                        .font(.caption)
                        .foregroundStyle(note.status == .resolved ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("by \(note.author)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // Before / After Frame Evidence Cards
            if !note.evidence.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(note.evidence) { ev in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Label(ev.summary, systemImage: "checkmark.seal.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                                Spacer()
                                if let bVer = ev.beforeVersion, let bTime = ev.beforeTime, let aTime = ev.afterTime {
                                    Button("Compare Change") {
                                        model.activateEvidenceComparison(
                                            beforeVersion: bVer,
                                            beforeTime: bTime,
                                            afterVersion: ev.afterVersion,
                                            afterTime: aTime
                                        )
                                    }
                                    .controlSize(.mini)
                                    .buttonStyle(.bordered)
                                }
                            }

                            HStack(spacing: 8) {
                                if let beforePath = ev.beforeImagePath, let img = NSImage(contentsOfFile: beforePath) {
                                    evidenceThumb(label: "Before (\(ev.beforeVersion ?? "prev"))", image: img, path: beforePath)
                                }
                                if let afterPath = ev.afterImagePath, let img = NSImage(contentsOfFile: afterPath) {
                                    evidenceThumb(label: "After (\(ev.afterVersion ?? "new"))", image: img, path: afterPath)
                                }
                            }
                        }
                        .padding(7)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.green.opacity(0.08)))
                    }
                }
            }

            // Replies Thread
            if !note.replies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(note.replies) { reply in
                        HStack(alignment: .top, spacing: 6) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.secondary.opacity(0.35))
                                .frame(width: 2)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(reply.author): \(reply.text)")
                                    .font(.caption2)
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                }
                .padding(.leading, 6)
            }

            // Inline Reply Toggle & Box
            if expandedReplyNoteID == note.id {
                HStack(spacing: 6) {
                    TextField("Reply to note…", text: Binding(
                        get: { replyDrafts[note.id] ?? "" },
                        set: { replyDrafts[note.id] = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit {
                        submitReply(for: note.id)
                    }
                    Button("Send") {
                        submitReply(for: note.id)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Button("Reply") {
                    expandedReplyNoteID = note.id
                }
                .controlSize(.mini)
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isHighlighted ? Color.orange : Color.primary.opacity(0.10), lineWidth: isHighlighted ? 1.5 : 1)
        )
    }

    private func evidenceThumb(label: String, image: NSImage, path: String) -> some View {
        Button {
            inspectedImagePath = path
        } label: {
            VStack(spacing: 3) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 96, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private func submitReply(for commentId: String) {
        let text = (replyDrafts[commentId] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        controller.replyToRevisionNote(commentId: commentId, text: text)
        replyDrafts[commentId] = ""
        expandedReplyNoteID = nil
    }

    // MARK: - Visual 4-Layer QA Cards & Contact-Sheet Stills

    private var fourLayerQASection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("4-Layer Video QA", systemImage: "checkmark.shield.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let verdict = controller.activeQAVerdict {
                    Text(verdict)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(qaColor(verdict))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(qaColor(verdict).opacity(0.16)))
                }
                Button("Run QA") {
                    controller.startPreset(.runQACheck)
                }
                .controlSize(.mini)
                .disabled(controller.jobState.isRunning)
                if controller.activeQAReportPath != nil {
                    Button("Report") {
                        controller.openQAReport()
                    }
                    .controlSize(.mini)
                }
            }

            if let report = controller.parsedQAReport {
                VStack(spacing: 6) {
                    ForEach(report.layers) { layer in
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: layerIcon(layer.status))
                                .foregroundStyle(layerColor(layer.status))
                                .font(.caption)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(layer.title)
                                    .font(.caption.weight(.semibold))
                                if !layer.metrics.isEmpty {
                                    Text(layer.metrics.joined(separator: " · "))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(layer.status.uppercased())
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(layerColor(layer.status))
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(layerColor(layer.status).opacity(0.08))
                        )
                    }
                }

                if !report.issues.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Flagged Issues (click to seek)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(report.issues) { issue in
                            Button {
                                if let t = issue.timeSeconds {
                                    model.seek(to: t, pause: true)
                                }
                            } label: {
                                HStack(alignment: .top, spacing: 6) {
                                    Text(issue.severity)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(issue.severity == "CRITICAL" || issue.severity == "HIGH" ? .red : .orange)
                                    Text(issue.message)
                                        .font(.caption2)
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                    Spacer()
                                    if let t = issue.timeSeconds {
                                        Text(HyperFramesFrameMarker.formatTimecode(t))
                                            .font(.caption2.monospacedDigit().weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(7)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.red.opacity(0.08)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !report.contactSheetImagePaths.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("QA Inspection & Contact-Sheet Stills (\(report.contactSheetImagePaths.count))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(report.contactSheetImagePaths, id: \.self) { path in
                                    if let img = NSImage(contentsOfFile: path) {
                                        Button {
                                            inspectedImagePath = path
                                        } label: {
                                            VStack(spacing: 3) {
                                                Image(nsImage: img)
                                                    .resizable()
                                                    .aspectRatio(contentMode: .fill)
                                                    .frame(width: 96, height: 64)
                                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .frame(width: 96)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                Text("Run QA Check to inspect Layer 1 technical dB/freeze/black-frame metrics, Layer 2 transcript seam checks, and rendered inspection stills.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            }
        }
    }

    private func qaColor(_ verdict: String) -> Color {
        switch verdict.uppercased() {
        case "PASS": return .green
        case "PASS_WITH_WARNINGS": return .orange
        default: return .red
        }
    }

    private func layerColor(_ status: String) -> Color {
        switch status.lowercased() {
        case "pass": return .green
        case "warn", "warning", "pass_with_warnings": return .orange
        case "fail", "error": return .red
        default: return .secondary
        }
    }

    private func layerIcon(_ status: String) -> String {
        switch status.lowercased() {
        case "pass": return "checkmark.circle.fill"
        case "warn", "warning", "pass_with_warnings": return "exclamationmark.triangle.fill"
        case "fail", "error": return "xmark.octagon.fill"
        default: return "minus.circle"
        }
    }
}
