import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct LibraryGridView: View {
    @ObservedObject var state: CatchMainWindowState
    let onToggleQuickLook: () -> Void

    @State private var isDropTargeted = false
    @State private var tableSortOrder: [KeyPathComparator<LibraryTableRow>] = [
        .init(\.createdAt, order: .reverse)
    ]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public init(state: CatchMainWindowState, onToggleQuickLook: @escaping () -> Void = {}) {
        self.state = state
        self.onToggleQuickLook = onToggleQuickLook
    }

    public var body: some View {
        VStack(spacing: 0) {
            statusBannerStrip
            sectionContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if state.selectedSection.isLibrarySection {
                bottomStatusBar
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .dropDestination(for: URL.self) { urls, _ in
            state.importDroppedURLs(urls, targetSection: state.selectedSection)
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .overlay {
            if isDropTargeted && state.selectedSection.isLibrarySection {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.06))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Section Router

    @ViewBuilder
    private var sectionContent: some View {
        switch state.selectedSection {
        case .allCaptures, .screenshots, .recordings, .gifs, .pinned, .recentlyDeleted:
            libraryContent
        case .videoProjects:
            VideoStudioHomeView(model: state.studioHomeModel, embeddedInMainWindow: true)
        case .podcastClips:
            podcastClipsSectionView
        case .brandKits:
            brandKitsSectionView
        case .clipboard:
            NativeClipboardLibrarySectionView(store: state.clipboardStore, searchQuery: state.searchQuery)
        }
    }

    // MARK: - Status Banner

    @ViewBuilder
    private var statusBannerStrip: some View {
        if let err = state.errorBannerMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(err)
                    .font(.caption)
                    .lineLimit(2)
                Spacer()
                Button {
                    state.errorBannerMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss error")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.red.opacity(0.10))
            Divider()
        } else if let status = state.statusBannerMessage {
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if state.canUndoDelete {
                    Button("Undo") {
                        state.undoLastDelete()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
                Button {
                    state.statusBannerMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss status")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            Divider()
        }
    }

    // MARK: - Library Content (Grid or Sortable Table)

    @ViewBuilder
    private var libraryContent: some View {
        let items = state.displayedItems()
        VStack(spacing: 0) {
            if state.selectedSection == .recentlyDeleted && !items.isEmpty {
                recentlyDeletedBanner
                Divider()
            }

            if items.isEmpty {
                emptyStateView
            } else if state.viewMode == .grid {
                gridBrowserView(items: items)
            } else {
                listTableView(items: items)
            }
        }
    }

    private var recentlyDeletedBanner: some View {
        HStack(spacing: 12) {
            Label("Items in Recently Deleted can be restored or permanently removed.", systemImage: "trash")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Restore All") {
                state.restoreFromRecentlyDeleted(state.historyStore.deletedItems.map(\.id))
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            Button("Empty Recently Deleted", role: .destructive) {
                state.emptyRecentlyDeleted()
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))
    }

    private func gridBrowserView(items: [CaptureHistoryItem]) -> some View {
        let groups = state.groupedByDay(items)
        let columns = [GridItem(.adaptive(minimum: state.gridTileSize), spacing: 16)]

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    Section {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(group.items) { item in
                                LibraryGridTileView(
                                    item: item,
                                    isSelected: state.selectedItemIDs.contains(item.id),
                                    tileHeight: max(108, state.gridTileSize * 0.62),
                                    historyStore: state.historyStore,
                                    isRecentlyDeleted: state.selectedSection == .recentlyDeleted,
                                    onSelect: { extending, toggling in
                                        state.selectItem(item.id, extending: extending, toggling: toggling)
                                    },
                                    onOpen: { state.openItem(item) },
                                    onQuickLook: {
                                        if !state.selectedItemIDs.contains(item.id) {
                                            state.selectItem(item.id, extending: false, toggling: false)
                                        }
                                        onToggleQuickLook()
                                    },
                                    onPin: { state.togglePin(for: item) },
                                    onCopy: { state.copyItemToPasteboard(item) },
                                    onReveal: { state.revealInFinder([item]) },
                                    onShare: { state.shareItems([item]) },
                                    onRename: { state.beginRename(item) },
                                    onDelete: { state.moveItemsToRecentlyDeleted([item.id]) },
                                    onRestore: { state.restoreFromRecentlyDeleted([item.id]) }
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                    } header: {
                        HStack {
                            Text(group.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text("\(group.items.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(.regularMaterial)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .left: state.moveSelection(offset: -1)
            case .right: state.moveSelection(offset: 1)
            case .up: state.moveSelection(offset: -3)
            case .down: state.moveSelection(offset: 3)
            @unknown default: break
            }
        }
        .accessibilityLabel("Captures Grid")
    }

    private func listTableView(items: [CaptureHistoryItem]) -> some View {
        let rows = items.map { item in
            LibraryTableRow(
                item: item,
                durationSeconds: state.cachedDuration(for: item),
                statusLabel: state.statusLabel(for: item)
            )
        }.sorted(using: tableSortOrder)

        return Table(rows, selection: $state.selectedItemIDs, sortOrder: $tableSortOrder) {
            TableColumn("Name", value: \.title) { row in
                HStack(spacing: 8) {
                    Image(systemName: iconName(for: row.item.mediaType))
                        .foregroundStyle(.secondary)
                    Text(row.title)
                        .lineLimit(1)
                    if row.item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .width(min: 180, ideal: 260)

            TableColumn("Kind", value: \.kindLabel) { row in
                Text(row.kindLabel)
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 100)

            TableColumn("Date", value: \.createdAt) { row in
                Text(Self.tableDateFormatter.string(from: row.createdAt))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 130, ideal: 155)

            TableColumn("Duration", value: \.durationSeconds) { row in
                Text(row.durationSeconds > 0 ? VideoThumbnailMetadata.formatDuration(row.durationSeconds) : "—")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 70, ideal: 80)

            TableColumn("Size", value: \.byteSize) { row in
                Text(ByteCountFormatter.string(fromByteCount: Int64(row.byteSize), countStyle: .file))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 70, ideal: 85)

            TableColumn("Status", value: \.statusLabel) { row in
                Text(row.statusLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(row.statusLabel.contains("PASS") ? .green : .secondary)
            }
            .width(min: 85, ideal: 110)
        }
        .contextMenu(forSelectionType: UUID.self) { selection in
            let targets = items.filter { selection.contains($0.id) }
            if let first = targets.first {
                contextMenuItems(for: first, isRecentlyDeleted: state.selectedSection == .recentlyDeleted)
            }
        } primaryAction: { selection in
            if let id = selection.first, let item = items.first(where: { $0.id == id }) {
                state.openItem(item)
            }
        }
        .accessibilityLabel("Captures Table")
    }

    // MARK: - Bottom Status & Grid Scale Bar

    private var bottomStatusBar: some View {
        let visibleCount = state.displayedItems().count
        let selectedCount = state.selectedItems().count

        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text(selectedCount > 0
                     ? "\(selectedCount) of \(visibleCount) selected"
                     : "\(visibleCount) \(visibleCount == 1 ? "item" : "items")")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if state.viewMode == .grid {
                    HStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Slider(value: $state.gridTileSize, in: 160...320)
                            .frame(width: 110)
                            .controlSize(.mini)
                            .accessibilityLabel("Thumbnail Grid Size")
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }

    // MARK: - Empty States (First-Run Welcome + Per-Section ContentUnavailableView)

    @ViewBuilder
    private var emptyStateView: some View {
        if !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: state.searchQuery)
        } else if state.selectedSection == .allCaptures && state.historyStore.items.isEmpty {
            firstRunWelcomeView
        } else {
            switch state.selectedSection {
            case .recordings:
                ContentUnavailableView {
                    Label("No Recordings Yet", systemImage: "video")
                } description: {
                    Text("Record your screen, camera ISO, or podcast audio, or drop an existing video file to edit non-destructively.")
                } actions: {
                    HStack(spacing: 10) {
                        Button("Record Studio Take") {
                            ScreenRecordingStudio.shared.presentStudio(
                                captureMode: .fullscreen,
                                cameraMode: .separateFullResFile,
                                exportWAVStems: true
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Import Video…") {
                            state.importMediaViaPanel()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            case .screenshots:
                ContentUnavailableView {
                    Label("No Screenshots Yet", systemImage: "camera.viewfinder")
                } description: {
                    Text("Capture an area, window, or full screen to annotate, copy, or extract OCR text.")
                } actions: {
                    Button("Capture Area (⇧⌘4)") {
                        CaptureEngine.shared.captureArea()
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .gifs:
                ContentUnavailableView {
                    Label("No GIFs Yet", systemImage: "sparkles.rectangle.stack")
                } description: {
                    Text("Drop a GIF or record a short screen clip to see it here.")
                } actions: {
                    Button("Record Screen") {
                        ScreenRecordingStudio.shared.presentStudio()
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .pinned:
                ContentUnavailableView(
                    "No Pinned Captures",
                    systemImage: "pin",
                    description: Text("Right-click any capture or click Pin in the Inspector to keep important items here.")
                )
            case .recentlyDeleted:
                ContentUnavailableView(
                    "Recently Deleted Is Empty",
                    systemImage: "trash",
                    description: Text("Items you delete appear here so you can restore them or press ⌘Z to undo.")
                )
            default:
                ContentUnavailableView(
                    "No Captures",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("Take a screenshot, record a Studio take, or import local media.")
                )
            }
        }
    }

    private var firstRunWelcomeView: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 44, weight: .regular))
                        .foregroundStyle(Color.accentColor)
                    Text("Welcome to Catch")
                        .font(.title.weight(.semibold))
                    Text("Capture screenshots, record multi-stream Studio takes, and edit videos non-destructively in place.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }

                // Key Capture Shortcuts
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    welcomeShortcutCard(title: "All-In-One HUD", shortcut: "⇧⌘5", symbol: "square.grid.2x2") {
                        AllInOneHUDController.shared.show()
                    }
                    welcomeShortcutCard(title: "Capture Area", shortcut: "⇧⌘4", symbol: "viewfinder") {
                        CaptureEngine.shared.captureArea()
                    }
                    welcomeShortcutCard(title: "Record Studio Take", shortcut: "⌥⇧⌘L", symbol: "video.badge.waveform") {
                        ScreenRecordingStudio.shared.presentStudio(
                            captureMode: .fullscreen,
                            cameraMode: .separateFullResFile,
                            exportWAVStems: true
                        )
                    }
                    welcomeShortcutCard(title: "Import Video / Episode", shortcut: "⌘I", symbol: "plus.rectangle.on.folder") {
                        state.importMediaViaPanel()
                    }
                }
                .frame(maxWidth: 520)

                // Drop Zone
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Drop videos, audio episodes, or screenshots anywhere here")
                        .font(.callout.weight(.medium))
                    Text("Media files are referenced in place and never copied.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: 520)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1.25, dash: [6, 5]))
                )
            }
            .padding(32)
            .frame(maxWidth: .infinity, minHeight: 460)
        }
    }

    private func welcomeShortcutCard(title: String, shortcut: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(shortcut)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(contrast == .increased ? Color.primary.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }

    // MARK: - Studio: Podcast Clips & Brand Kits Sections

    private var podcastClipsSectionView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Podcast & Hook Clips")
                            .font(.title2.weight(.semibold))
                        Text("Select any episode or recording to answer a Cut Brief, score viral moments, audition cuts, and export 9:16 clips or Premiere/Resolve XML.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Import Episode…", systemImage: "plus.rectangle.on.folder") {
                        state.importMediaViaPanel()
                    }
                    .buttonStyle(.borderedProminent)
                }

                if state.studioHomeModel.filteredProjects.isEmpty {
                    ContentUnavailableView {
                        Label("No Episodes Yet", systemImage: "scissors")
                    } description: {
                        Text("Import a local podcast video or audio episode (.mp4, .mov, .mkv, .wav, .m4a) to start scoring clips.")
                    } actions: {
                        Button("Import Episode…") {
                            state.importMediaViaPanel()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(minHeight: 320)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 16)], spacing: 16) {
                        ForEach(state.studioHomeModel.filteredProjects) { project in
                            VStack(alignment: .leading, spacing: 10) {
                                VideoThumbnailView(
                                    videoURL: project.sourceVideoURL,
                                    editBadge: VideoEditBadgeInfo(
                                        label: project.currentVersion ?? "Raw",
                                        version: project.currentVersion,
                                        qaVerdict: project.qaVerdict
                                    ),
                                    height: 132
                                )
                                Text(project.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                HStack {
                                    Button("Open Clips Studio") {
                                        PodcastClipsWindowController.shared.show(
                                            primaryVideoURL: project.sourceVideoURL,
                                            brandKitStore: state.brandKitStore,
                                            initialBrandKitSlug: project.brandKitID
                                        )
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    Spacer()
                                    Button("Review Studio") {
                                        state.studioHomeModel.openProject(project)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                            )
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private var brandKitsSectionView: some View {
        let filteredKits: [BrandKit] = {
            let q = state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return state.brandKits }
            return state.brandKits.filter {
                $0.name.lowercased().contains(q)
                    || $0.slug.lowercased().contains(q)
                    || $0.fontFamily.lowercased().contains(q)
            }
        }()

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                BrandKitVisualPickerView(
                    brandKits: filteredKits,
                    selectedSlug: $state.selectedBrandKitSlug,
                    compact: false,
                    onPreviewKit: { state.previewBrandKit($0) },
                    onImportBrandFolder: { state.chooseBrandFolderToImport() }
                )

                if let selectedKit = filteredKits.first(where: { $0.slug == state.selectedBrandKitSlug }) ?? filteredKits.first {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(selectedKit.name)
                                    .font(.title3.weight(.semibold))
                                Text("\(selectedKit.primaryFontDisplayName) · \(selectedKit.cropModeDisplayLabel) · \(selectedKit.defaultAspectRatio)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Preview Specimen", systemImage: "safari") {
                                state.previewBrandKit(selectedKit)
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        HStack(spacing: 12) {
                            brandColorTile("Primary", hex: selectedKit.primaryColor)
                            brandColorTile("Secondary", hex: selectedKit.secondaryColor)
                            brandColorTile("Accent", hex: selectedKit.accentColor)
                            brandColorTile("Text", hex: selectedKit.textColor)
                        }

                        if !selectedKit.datedRules.isEmpty {
                            Divider()
                            Text("Dated Brand Rules (\(selectedKit.datedRules.count))")
                                .font(.subheadline.weight(.semibold))
                            ForEach(selectedKit.datedRules) { entry in
                                Text("• [\(entry.date)] \(entry.rule)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                    )
                }
            }
            .padding(20)
        }
    }

    private func brandColorTile(_ title: String, hex: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(catchHex: hex))
                .frame(height: 44)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            Text(title)
                .font(.caption2.weight(.semibold))
            Text(hex)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Context Menu Builder

    @ViewBuilder
    private func contextMenuItems(for item: CaptureHistoryItem, isRecentlyDeleted: Bool) -> some View {
        if isRecentlyDeleted {
            Button("Restore") {
                state.restoreFromRecentlyDeleted([item.id])
            }
            Divider()
            Button("Delete Permanently", role: .destructive) {
                state.permanentlyDelete([item.id])
            }
        } else {
            Button("Open") { state.openItem(item) }
            if item.mediaType == .video {
                Button("Review / Edit Video") { state.openItem(item) }
            } else {
                Button("Annotate") { state.openItem(item) }
            }
            Divider()
            Button(item.isPinned ? "Unpin" : "Pin") { state.togglePin(for: item) }
            Button("Copy") { state.copyItemToPasteboard(item) }
            Button("Show in Finder") { state.revealInFinder([item]) }
            Button("Share…") { state.shareItems([item]) }
            Divider()
            Button("Rename…") { state.beginRename(item) }
            Button("Move to Recently Deleted", role: .destructive) {
                state.moveItemsToRecentlyDeleted([item.id])
            }
        }
    }

    private func iconName(for type: CaptureMediaType) -> String {
        switch type {
        case .screenshot: return "photo"
        case .video: return "film"
        case .gif: return "sparkles.rectangle.stack"
        }
    }

    private static let tableDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
}

// MARK: - Table Row Wrapper

private struct LibraryTableRow: Identifiable {
    let item: CaptureHistoryItem
    let durationSeconds: Double
    let statusLabel: String

    var id: UUID { item.id }
    var title: String { item.title }
    var createdAt: Date { item.createdAt }
    var byteSize: Int { item.byteSize }
    var kindLabel: String {
        switch item.mediaType {
        case .screenshot: return "Screenshot"
        case .video: return "Video"
        case .gif: return "GIF"
        }
    }
}

// MARK: - Grid Tile Card (Hover, Multi-Select, Drag-Out, Context Menu)

private struct LibraryGridTileView: View {
    let item: CaptureHistoryItem
    let isSelected: Bool
    let tileHeight: CGFloat
    let historyStore: HistoryStore
    let isRecentlyDeleted: Bool
    let onSelect: (_ extending: Bool, _ toggling: Bool) -> Void
    let onOpen: () -> Void
    let onQuickLook: () -> Void
    let onPin: () -> Void
    let onCopy: () -> Void
    let onReveal: () -> Void
    let onShare: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onRestore: () -> Void

    @State private var isHovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var editBadge: VideoEditBadgeInfo {
        VideoThumbnailCache.editBadge(
            for: item.filePath,
            projectPath: item.projectPath,
            historyStore: historyStore
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                thumbnailContent

                if isHovered && !isRecentlyDeleted {
                    HStack(spacing: 4) {
                        Button(action: onQuickLook) {
                            Image(systemName: "eye")
                                .font(.caption2.weight(.semibold))
                                .padding(5)
                        }
                        .buttonStyle(.plain)
                        .catchAdaptiveSurface(cornerRadius: 6, interactive: true)
                        .help("Quick Look (Space)")
                        .accessibilityLabel("Quick Look \(item.title)")

                        Button(action: onPin) {
                            Image(systemName: item.isPinned ? "pin.fill" : "pin")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(item.isPinned ? Color.accentColor : .primary)
                                .padding(5)
                        }
                        .buttonStyle(.plain)
                        .catchAdaptiveSurface(cornerRadius: 6, interactive: true)
                        .help(item.isPinned ? "Unpin" : "Pin")
                        .accessibilityLabel(item.isPinned ? "Unpin \(item.title)" : "Pin \(item.title)")
                    }
                    .padding(6)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(item.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                HStack(spacing: 6) {
                    Text("\(item.width)×\(item.height)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(item.byteSize), countStyle: .file))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? Color.accentColor
                        : (isHovered
                            ? Color.accentColor.opacity(0.45)
                            : (contrast == .increased ? Color.primary.opacity(0.35) : Color.primary.opacity(0.08))),
                    lineWidth: isSelected ? 2 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(count: 2) {
            onOpen()
        }
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                onSelect(flags.contains(.shift), flags.contains(.command))
            }
        )
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDrag {
            let url = URL(fileURLWithPath: item.filePath)
            return NSItemProvider(object: url as NSURL)
        }
        .contextMenu {
            if isRecentlyDeleted {
                Button("Restore", action: onRestore)
                Divider()
                Button("Delete Permanently", role: .destructive, action: onDelete)
            } else {
                Button("Open", action: onOpen)
                if item.mediaType == .video {
                    Button("Review / Edit Video", action: onOpen)
                } else {
                    Button("Annotate", action: onOpen)
                }
                Divider()
                Button(item.isPinned ? "Unpin" : "Pin", action: onPin)
                Button("Copy", action: onCopy)
                Button("Show in Finder", action: onReveal)
                Button("Share…", action: onShare)
                Divider()
                Button("Rename…", action: onRename)
                Button("Delete", role: .destructive, action: onDelete)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.mediaType.rawValue), \(item.width) by \(item.height)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        if item.mediaType == .video {
            VideoThumbnailView(
                videoURL: URL(fileURLWithPath: item.filePath),
                fallbackWidth: item.width,
                fallbackHeight: item.height,
                editBadge: editBadge,
                height: tileHeight
            )
        } else if let nsImg = NSImage(contentsOfFile: item.filePath) {
            Image(nsImage: nsImg)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: tileHeight)
                .frame(maxWidth: .infinity)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
                .frame(height: tileHeight)
                .overlay {
                    Image(systemName: item.mediaType == .gif ? "sparkles.rectangle.stack" : "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
        }
    }
}

// MARK: - Native Adaptive Clipboard Section (Reuses ClipboardHistoryStore without Raycast Dark Theme)

private struct NativeClipboardLibrarySectionView: View {
    @ObservedObject var store: ClipboardHistoryStore
    let searchQuery: String
    @State private var selectedCategory: ClipboardCategory = .all
    @State private var selectedEntryID: UUID?

    private var entries: [ClipboardEntry] {
        store.filteredEntries(query: searchQuery, category: selectedCategory)
    }

    private var selectedEntry: ClipboardEntry? {
        if let id = selectedEntryID, let match = entries.first(where: { $0.id == id }) {
            return match
        }
        return entries.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Category", selection: $selectedCategory) {
                    ForEach([ClipboardCategory.all, .text, .image, .link, .color, .file]) { cat in
                        Text(cat == .all ? "All" : cat.displayName.replacingOccurrences(of: " Only", with: "")).tag(cat)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)

                Spacer()

                Button("Floating Popup (⌥⇧⌘V)") {
                    ClipboardWindowController.shared.show()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                Button("Clear Unpinned", role: .destructive) {
                    store.clearAll(includePinned: false)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(store.entries.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()

            if entries.isEmpty {
                ContentUnavailableView(
                    "Clipboard History Is Empty",
                    systemImage: "doc.on.clipboard",
                    description: Text("Copy text, links, colors, or images to browse and reuse them here.")
                )
            } else {
                HSplitView {
                    List(entries, selection: $selectedEntryID) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: entry.primaryCategory.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.displayTitle)
                                    .font(.callout)
                                    .lineLimit(1)
                                Text(entry.sourceAppName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if entry.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .tag(entry.id)
                        .contextMenu {
                            Button("Copy") { store.copyEntryToClipboard(entry) }
                            Button(entry.isPinned ? "Unpin" : "Pin") { store.togglePin(id: entry.id) }
                            Divider()
                            Button("Delete", role: .destructive) { store.deleteEntry(id: entry.id) }
                        }
                    }
                    .frame(minWidth: 260, idealWidth: 320)

                    if let entry = selectedEntry {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Button("Copy to Clipboard", systemImage: "doc.on.doc") {
                                    store.copyEntryToClipboard(entry)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button(entry.isPinned ? "Unpin" : "Pin", systemImage: entry.isPinned ? "pin.slash" : "pin") {
                                    store.togglePin(id: entry.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Spacer()
                            }

                            if let png = entry.imagePNGData, let img = NSImage(data: png) {
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: .infinity, maxHeight: 280)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            } else {
                                ScrollView {
                                    Text(entry.text ?? entry.fileURLPath ?? entry.displayTitle)
                                        .font(.system(.body, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(12)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color(nsColor: .controlBackgroundColor))
                                )
                            }
                            Spacer()
                        }
                        .padding(16)
                        .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .onAppear {
            store.checkSystemPasteboard()
            if selectedEntryID == nil {
                selectedEntryID = entries.first?.id
            }
        }
    }
}
