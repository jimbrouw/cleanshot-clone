import AppKit
import SwiftUI

public struct LibraryInspectorView: View {
    @ObservedObject var state: CatchMainWindowState
    let onToggleQuickLook: () -> Void

    @State private var newTagText: String = ""
    @State private var copiedOCRConfirmation: Bool = false
    @State private var copiedTranscriptConfirmation: Bool = false

    @Environment(\.colorSchemeContrast) private var contrast

    public init(state: CatchMainWindowState, onToggleQuickLook: @escaping () -> Void = {}) {
        self.state = state
        self.onToggleQuickLook = onToggleQuickLook
    }

    public var body: some View {
        let selected = state.selectedItems()
        Group {
            if !state.selectedSection.isLibrarySection {
                sectionSummaryInspector
            } else if selected.isEmpty {
                ContentUnavailableView(
                    "No Selection",
                    systemImage: "info.circle",
                    description: Text("Select a capture or recording to inspect metadata, OCR text, tags, and Video Studio status.")
                )
            } else if selected.count > 1 {
                multiSelectionInspector(selected)
            } else if let item = selected.first {
                singleItemInspector(item)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityLabel("Capture Inspector")
    }

    // MARK: - Single Item Inspector

    private func singleItemInspector(_ item: CaptureHistoryItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                previewHeader(for: item)
                quickActionsRow(for: item)
                Divider()
                metadataSection(for: item)
                Divider()
                tagsSection(for: item)

                if item.mediaType == .video {
                    Divider()
                    videoStudioSection(for: item)
                } else {
                    Divider()
                    ocrSection(for: item)
                }
            }
            .padding(16)
        }
    }

    private func previewHeader(for item: CaptureHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if item.mediaType == .video {
                VideoThumbnailView(
                    videoURL: URL(fileURLWithPath: item.filePath),
                    fallbackWidth: item.width,
                    fallbackHeight: item.height,
                    editBadge: VideoThumbnailCache.editBadge(
                        for: item.filePath,
                        projectPath: item.projectPath,
                        historyStore: state.historyStore
                    ),
                    height: 152
                )
            } else if let nsImg = NSImage(contentsOfFile: item.filePath) {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 152)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 1)
                    )
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .frame(height: 120)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.title)
                    .font(.headline)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer()
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Pinned")
                }
            }
        }
    }

    private func quickActionsRow(for item: CaptureHistoryItem) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    state.openItem(item)
                } label: {
                    Label(
                        item.mediaType == .video ? "Open in Review Studio" : "Annotate",
                        systemImage: item.mediaType == .video ? "sparkles.tv" : "pencil.and.outline"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button {
                    onToggleQuickLook()
                } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(.bordered)
                .help("Quick Look (Space)")
                .accessibilityLabel("Quick Look")
            }

            HStack(spacing: 6) {
                Button {
                    state.copyItemToPasteboard(item)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    state.togglePin(for: item)
                } label: {
                    Label(item.isPinned ? "Unpin" : "Pin", systemImage: item.isPinned ? "pin.slash" : "pin")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    state.revealInFinder([item])
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Show in Finder")
                .accessibilityLabel("Show in Finder")

                Button {
                    state.shareItems([item])
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Share")
                .accessibilityLabel("Share")
            }
        }
    }

    private func metadataSection(for item: CaptureHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Information")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            inspectorRow("Kind", value: kindDisplayName(item.mediaType))
            inspectorRow("Dimensions", value: "\(item.width) × \(item.height)")
            inspectorRow("Size", value: ByteCountFormatter.string(fromByteCount: Int64(item.byteSize), countStyle: .file))
            inspectorRow("Created", value: Self.dateFormatter.string(from: item.createdAt))

            if item.mediaType == .video {
                let dur = state.cachedDuration(for: item)
                if dur > 0 {
                    inspectorRow("Duration", value: VideoThumbnailMetadata.formatDuration(dur))
                }
            }
            if let app = item.sourceAppName, !app.isEmpty {
                inspectorRow("Source App", value: app)
            }
            if let win = item.sourceWindowTitle, !win.isEmpty {
                inspectorRow("Window", value: win)
            }
            inspectorRow("Location", value: friendlyLocation(for: item))
        }
    }

    private func friendlyLocation(for item: CaptureHistoryItem) -> String {
        let fileURL = URL(fileURLWithPath: item.filePath).standardizedFileURL
        let historyRoot = state.historyStore.rootDirectory.standardizedFileURL.path
        if fileURL.path.hasPrefix(historyRoot) {
            return "Catch Library"
        }
        return fileURL.deletingLastPathComponent().lastPathComponent
    }

    private func tagsSection(for item: CaptureHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tags")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            if !item.tags.isEmpty {
                InspectorTagFlowLayout(spacing: 6) {
                    ForEach(item.tags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text(tag)
                                .font(.caption)
                            Button {
                                state.historyStore.removeTag(tag, from: item.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove tag \(tag)")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        .foregroundStyle(.primary)
                    }
                }
            }

            HStack(spacing: 6) {
                TextField("Add tag…", text: $newTagText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit {
                        addDraftTag(to: item)
                    }
                Button("Add") {
                    addDraftTag(to: item)
                }
                .controlSize(.small)
                .disabled(newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func ocrSection(for item: CaptureHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("OCR Text")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let ocr = item.ocrText, !ocr.isEmpty {
                    Button {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(ocr, forType: .string)
                        copiedOCRConfirmation = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedOCRConfirmation = false
                        }
                    } label: {
                        Label(copiedOCRConfirmation ? "Copied" : "Copy", systemImage: copiedOCRConfirmation ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                } else {
                    Button("Extract Text") {
                        state.extractOCRForItem(item)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }

            if let ocr = item.ocrText, !ocr.isEmpty {
                ScrollView {
                    Text(ocr)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                )
            } else {
                Text("No OCR text extracted yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func videoStudioSection(for item: CaptureHistoryItem) -> some View {
        let videoURL = URL(fileURLWithPath: item.filePath)
        let projectDir = item.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? CatchEditEngine.defaultProjectDirectory(for: videoURL)
        let stages = ProjectStageReader.readStages(in: projectDir, invokeEditorPy: false)
        let badge = VideoThumbnailCache.editBadge(
            for: item.filePath,
            projectPath: item.projectPath,
            historyStore: state.historyStore
        )
        let transcript = state.cachedTranscriptText(for: item)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Video Studio")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(badge.label)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(qaPillColor(badge).opacity(0.16)))
                    .foregroundStyle(qaPillColor(badge))
            }

            // 6-stage pipeline checkpoint strip
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(stages) { snap in
                        VStack(spacing: 3) {
                            Capsule()
                                .fill(stageColor(snap.status))
                                .frame(height: 5)
                            Text(snap.stage.homePillTitle)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(snap.status == .pending ? .tertiary : .secondary)
                                .lineLimit(1)
                        }
                        .help("\(snap.stage.shortTitle): \(snap.detail ?? snap.status.rawValue)")
                    }
                }
            }

            // Transcript excerpt
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Transcript Excerpt")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let transcript, !transcript.isEmpty {
                        Button {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(transcript, forType: .string)
                            copiedTranscriptConfirmation = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedTranscriptConfirmation = false
                            }
                        } label: {
                            Label(copiedTranscriptConfirmation ? "Copied" : "Copy", systemImage: copiedTranscriptConfirmation ? "checkmark" : "doc.on.doc")
                                .font(.caption2)
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                    }
                }

                if let transcript, !transcript.isEmpty {
                    Text(String(transcript.prefix(380)) + (transcript.count > 380 ? "…" : ""))
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(borderColor, lineWidth: 1)
                        )
                } else {
                    Text("Not transcribed yet. Open in Review Studio to transcribe or score clips.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Quick Studio actions
            HStack(spacing: 8) {
                if let match = state.studioHomeModel.projects.first(where: {
                    $0.sourceVideoURL.standardizedFileURL.path == videoURL.standardizedFileURL.path
                }) {
                    Button {
                        PodcastClipsWindowController.shared.show(
                            primaryVideoURL: match.sourceVideoURL,
                            brandKitStore: state.brandKitStore,
                            initialBrandKitSlug: match.brandKitID
                        )
                    } label: {
                        Label("Podcast Clips", systemImage: "scissors")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if FileManager.default.fileExists(atPath: projectDir.path) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([projectDir])
                    } label: {
                        Label("Project Folder", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Multi-Selection & Non-Library Section Inspectors

    private func multiSelectionInspector(_ items: [CaptureHistoryItem]) -> some View {
        let totalBytes = items.reduce(Int64(0)) { $0 + Int64($1.byteSize) }
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(items.count) Items Selected")
                    .font(.headline)
                Text("Total size: \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(spacing: 8) {
                Button {
                    state.shareItems(items)
                } label: {
                    Label("Share \(items.count) Items", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    state.setPinnedForSelected(true)
                } label: {
                    Label("Pin Selected", systemImage: "pin")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    state.revealInFinder(items)
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    state.moveSelectedToRecentlyDeleted()
                } label: {
                    Label(
                        state.selectedSection == .recentlyDeleted ? "Delete Permanently" : "Move to Recently Deleted",
                        systemImage: "trash"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
        .padding(16)
    }

    private var sectionSummaryInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(state.selectedSection.title, systemImage: state.selectedSection.systemImage)
                .font(.headline)
            Divider()
            switch state.selectedSection {
            case .videoProjects:
                inspectorRow("Projects", value: "\(state.studioHomeModel.projects.count)")
                inspectorRow("Brand Kits", value: "\(state.brandKits.count)")
                Text("Drop any raw .mp4, .mov, .mkv, .wav, or .m4a file to create a non-destructive .catch-edit project in place.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .podcastClips:
                inspectorRow("Episodes", value: "\(state.studioHomeModel.projects.count)")
                Text("Score moments with Cut Brief guidance, audition boundaries, and export Premiere/Resolve FCP7 XML with zero render wait.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .brandKits:
                if let kit = state.brandKits.first(where: { $0.slug == state.selectedBrandKitSlug }) {
                    inspectorRow("Name", value: kit.name)
                    inspectorRow("Font", value: kit.primaryFontDisplayName)
                    inspectorRow("Crop Mode", value: kit.cropModeDisplayLabel)
                    inspectorRow("Aspect Ratio", value: kit.defaultAspectRatio)
                    inspectorRow("Dated Rules", value: "\(kit.datedRules.count)")
                    Button("Preview Specimen") {
                        state.previewBrandKit(kit)
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                }
            case .clipboard:
                inspectorRow("Indexed Items", value: "\(state.clipboardStore.entries.count)")
                inspectorRow("Pinned", value: "\(state.clipboardStore.entries.filter(\.isPinned).count)")
                Button("Open Floating Popup (⌥⇧⌘V)") {
                    ClipboardWindowController.shared.show()
                }
                .buttonStyle(.bordered)
            default:
                EmptyView()
            }
            Spacer()
        }
        .padding(16)
    }

    // MARK: - Helpers

    private func addDraftTag(to item: CaptureHistoryItem) {
        let trimmed = newTagText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.historyStore.addTag(trimmed, to: item.id)
        newTagText = ""
    }

    private func inspectorRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private var borderColor: Color {
        contrast == .increased ? Color.primary.opacity(0.45) : Color.primary.opacity(0.10)
    }

    private func kindDisplayName(_ type: CaptureMediaType) -> String {
        switch type {
        case .screenshot: return "Screenshot"
        case .video: return "Recording / Video"
        case .gif: return "Animated GIF"
        }
    }

    private func qaPillColor(_ badge: VideoEditBadgeInfo) -> Color {
        guard let verdict = badge.qaVerdict?.uppercased() else {
            return badge.isEdited ? .accentColor : .secondary
        }
        switch verdict {
        case "PASS": return .green
        case "PASS_WITH_WARNINGS": return .orange
        case "FAIL": return .red
        default: return .accentColor
        }
    }

    private func stageColor(_ state: StudioStageState) -> Color {
        switch state {
        case .complete: return .green
        case .running: return .accentColor
        case .skipped: return .secondary.opacity(0.45)
        case .stale: return .orange
        case .failed: return .red
        case .pending: return .secondary.opacity(0.20)
        }
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}

// MARK: - Simple Flow Layout for Tag Pills

private struct InspectorTagFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 260
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
