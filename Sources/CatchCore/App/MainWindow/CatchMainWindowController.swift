import AppKit
import Combine
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Sidebar Section, View Mode & Sort Models

public enum MainSidebarGroup: String, CaseIterable, Sendable {
    case library = "Library"
    case studio = "Studio"
    case clipboard = "Clipboard"
}

public enum MainSidebarSection: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    // Library
    case allCaptures
    case screenshots
    case recordings
    case gifs
    case pinned
    case recentlyDeleted

    // Studio
    case videoProjects
    case podcastClips
    case brandKits

    // Clipboard
    case clipboard

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .allCaptures: return "All Captures"
        case .screenshots: return "Screenshots"
        case .recordings: return "Recordings"
        case .gifs: return "GIFs"
        case .pinned: return "Pinned"
        case .recentlyDeleted: return "Recently Deleted"
        case .videoProjects: return "Video Projects"
        case .podcastClips: return "Podcast Clips"
        case .brandKits: return "Brand Kits"
        case .clipboard: return "Clipboard History"
        }
    }

    public var systemImage: String {
        switch self {
        case .allCaptures: return "photo.on.rectangle.angled"
        case .screenshots: return "camera.viewfinder"
        case .recordings: return "video"
        case .gifs: return "sparkles.rectangle.stack"
        case .pinned: return "pin"
        case .recentlyDeleted: return "trash"
        case .videoProjects: return "film.stack"
        case .podcastClips: return "scissors"
        case .brandKits: return "paintpalette"
        case .clipboard: return "doc.on.clipboard"
        }
    }

    public var group: MainSidebarGroup {
        switch self {
        case .allCaptures, .screenshots, .recordings, .gifs, .pinned, .recentlyDeleted:
            return .library
        case .videoProjects, .podcastClips, .brandKits:
            return .studio
        case .clipboard:
            return .clipboard
        }
    }

    public var isLibrarySection: Bool {
        group == .library
    }

    public static let librarySections: [MainSidebarSection] = [
        .allCaptures, .screenshots, .recordings, .gifs, .pinned, .recentlyDeleted
    ]

    public static let studioSections: [MainSidebarSection] = [
        .videoProjects, .podcastClips, .brandKits
    ]
}

public enum LibraryViewMode: String, CaseIterable, Codable, Sendable {
    case grid
    case list
}

public enum LibrarySortKey: String, CaseIterable, Codable, Sendable {
    case date
    case name
    case kind
    case duration
    case size
    case status
}

public struct LibraryDayGroup: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let date: Date
    public let items: [CaptureHistoryItem]
}

// MARK: - Main Window State & Persistence

@MainActor
public final class CatchMainWindowState: ObservableObject {
    public let historyStore: HistoryStore
    public let settings: SettingsStore
    public let brandKitStore: BrandKitStore
    public let clipboardStore: ClipboardHistoryStore
    private let defaults: UserDefaults
    private let keyPrefix = "com.catchapp.mainwindow."

    @Published public var selectedSection: MainSidebarSection {
        didSet {
            defaults.set(selectedSection.rawValue, forKey: keyPrefix + "selectedSection")
            if !selectedSection.isLibrarySection {
                selectedItemIDs.removeAll()
                selectionAnchorID = nil
            }
            if selectedSection == .videoProjects || selectedSection == .podcastClips {
                studioHomeModel.refresh()
            }
            if selectedSection == .brandKits {
                refreshBrandKits()
            }
            if selectedSection == .clipboard {
                clipboardStore.checkSystemPasteboard()
            }
        }
    }

    @Published public var viewMode: LibraryViewMode {
        didSet { defaults.set(viewMode.rawValue, forKey: keyPrefix + "viewMode") }
    }

    @Published public var columnVisibility: NavigationSplitViewVisibility {
        didSet {
            let collapsed = (columnVisibility == .detailOnly)
            defaults.set(collapsed, forKey: keyPrefix + "sidebarCollapsed")
        }
    }

    @Published public var sidebarWidth: CGFloat {
        didSet {
            let clamped = min(320, max(200, sidebarWidth))
            defaults.set(Double(clamped), forKey: keyPrefix + "sidebarWidth")
        }
    }

    @Published public var isInspectorVisible: Bool {
        didSet { defaults.set(isInspectorVisible, forKey: keyPrefix + "inspectorVisible") }
    }

    @Published public var gridTileSize: Double {
        didSet { defaults.set(gridTileSize, forKey: keyPrefix + "gridTileSize") }
    }

    @Published public var sortKey: LibrarySortKey {
        didSet { defaults.set(sortKey.rawValue, forKey: keyPrefix + "sortKey") }
    }

    @Published public var sortAscending: Bool {
        didSet { defaults.set(sortAscending, forKey: keyPrefix + "sortAscending") }
    }

    @Published public var isLibraryGroupExpanded: Bool = true
    @Published public var isStudioGroupExpanded: Bool = true
    @Published public var isClipboardGroupExpanded: Bool = true

    @Published public var searchQuery: String = "" {
        didSet {
            studioHomeModel.searchQuery = searchQuery
        }
    }
    @Published public var selectedItemIDs: Set<UUID> = []
    @Published public var selectionAnchorID: UUID?
    @Published public var renamingItem: CaptureHistoryItem?
    @Published public var renameDraft: String = ""
    @Published public var statusBannerMessage: String?
    @Published public var errorBannerMessage: String?
    @Published public var brandKits: [BrandKit] = []
    @Published public var selectedBrandKitSlug: String = ""
    @Published public var podcastClipsTarget: StudioProjectSummary?
    @Published public var pendingBrandFolderScan: BrandFolderScanResult?
    @Published public var showingBrandFolderSheet: Bool = false

    public let studioHomeModel: VideoStudioHomeModel

    private var deletedUndoStack: [[UUID]] = []
    private var transcriptCache: [String: (signature: String, text: String)] = [:]
    private var cancellables: Set<AnyCancellable> = []

    public init(
        historyStore: HistoryStore = .shared,
        settings: SettingsStore = .shared,
        brandKitStore: BrandKitStore = .shared,
        clipboardStore: ClipboardHistoryStore = .shared,
        defaults: UserDefaults = .standard
    ) {
        self.historyStore = historyStore
        self.settings = settings
        self.brandKitStore = brandKitStore
        self.clipboardStore = clipboardStore
        self.defaults = defaults

        let savedSection = defaults.string(forKey: keyPrefix + "selectedSection")
            .flatMap(MainSidebarSection.init(rawValue:)) ?? .allCaptures
        if savedSection == .clipboard && !settings.clipboardHistoryEnabled {
            self.selectedSection = .allCaptures
        } else {
            self.selectedSection = savedSection
        }

        self.viewMode = defaults.string(forKey: keyPrefix + "viewMode")
            .flatMap(LibraryViewMode.init(rawValue:)) ?? .grid
        let collapsed = defaults.bool(forKey: keyPrefix + "sidebarCollapsed")
        self.columnVisibility = collapsed ? .detailOnly : .all
        let savedWidth = defaults.object(forKey: keyPrefix + "sidebarWidth") as? Double ?? 232.0
        self.sidebarWidth = CGFloat(min(320, max(200, savedWidth)))
        self.isInspectorVisible = defaults.object(forKey: keyPrefix + "inspectorVisible") as? Bool ?? true
        let savedTile = defaults.object(forKey: keyPrefix + "gridTileSize") as? Double ?? 224.0
        self.gridTileSize = min(320, max(160, savedTile))
        self.sortKey = defaults.string(forKey: keyPrefix + "sortKey")
            .flatMap(LibrarySortKey.init(rawValue:)) ?? .date
        self.sortAscending = defaults.object(forKey: keyPrefix + "sortAscending") as? Bool ?? false
        self.studioHomeModel = VideoStudioHomeModel(historyStore: historyStore, brandKitStore: brandKitStore)

        self.brandKits = brandKitStore.listKits(seedStarterIfEmpty: true)
        self.selectedBrandKitSlug = self.brandKits.first?.slug ?? ""

        historyStore.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        settings.$clipboardHistoryEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                guard let self else { return }
                if !enabled && self.selectedSection == .clipboard {
                    self.selectedSection = .allCaptures
                }
                self.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    public var isSidebarCollapsed: Bool {
        columnVisibility == .detailOnly
    }

    public var canUndoDelete: Bool {
        !deletedUndoStack.isEmpty
    }

    public var searchPlaceholder: String {
        switch selectedSection {
        case .videoProjects, .podcastClips:
            return "Search projects, lanes, or brands"
        case .brandKits:
            return "Search Brand Kits"
        case .clipboard:
            return "Search clipboard history"
        default:
            return "Search titles, OCR text, or transcripts"
        }
    }

    // MARK: - Section Badge Counts

    public func badgeCount(for section: MainSidebarSection) -> Int {
        switch section {
        case .allCaptures:
            return historyStore.items.count
        case .screenshots:
            return historyStore.items.filter { $0.mediaType == .screenshot }.count
        case .recordings:
            return historyStore.items.filter { $0.mediaType == .video }.count
        case .gifs:
            return historyStore.items.filter { $0.mediaType == .gif }.count
        case .pinned:
            return historyStore.items.filter(\.isPinned).count
        case .recentlyDeleted:
            return historyStore.deletedItems.count
        case .videoProjects:
            return studioHomeModel.projects.count
        case .podcastClips:
            return studioHomeModel.projects.count
        case .brandKits:
            return brandKits.count
        case .clipboard:
            return clipboardStore.entries.count
        }
    }

    // MARK: - Library Filtering, Search (Title + OCR + Transcript) & Sorting

    public func displayedItems() -> [CaptureHistoryItem] {
        let base: [CaptureHistoryItem]
        switch selectedSection {
        case .allCaptures:
            base = historyStore.items
        case .screenshots:
            base = historyStore.items.filter { $0.mediaType == .screenshot }
        case .recordings:
            base = historyStore.items.filter { $0.mediaType == .video }
        case .gifs:
            base = historyStore.items.filter { $0.mediaType == .gif }
        case .pinned:
            base = historyStore.items.filter(\.isPinned)
        case .recentlyDeleted:
            base = historyStore.deletedItems
        case .videoProjects, .podcastClips, .brandKits, .clipboard:
            return []
        }

        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [CaptureHistoryItem]
        if trimmed.isEmpty {
            filtered = base
        } else {
            let foldedNeedle = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let storeSearchMatches: Set<UUID> = Set(
                historyStore.filteredItems(tab: .all, query: trimmed).map(\.id)
            )
            filtered = base.filter { item in
                if storeSearchMatches.contains(item.id) {
                    return true
                }
                if item.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).contains(foldedNeedle) {
                    return true
                }
                if let ocr = item.ocrText,
                   ocr.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).contains(foldedNeedle) {
                    return true
                }
                if item.tags.contains(where: {
                    $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).contains(foldedNeedle)
                }) {
                    return true
                }
                if let app = item.sourceAppName,
                   app.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).contains(foldedNeedle) {
                    return true
                }
                if item.mediaType == .video,
                   let transcript = cachedTranscriptText(for: item),
                   transcript.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).contains(foldedNeedle) {
                    return true
                }
                return false
            }
        }

        return sort(items: filtered)
    }

    public func sort(items: [CaptureHistoryItem]) -> [CaptureHistoryItem] {
        items.sorted { lhs, rhs in
            let ascendingResult: Bool
            switch sortKey {
            case .date:
                ascendingResult = lhs.createdAt < rhs.createdAt
            case .name:
                ascendingResult = lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .kind:
                if lhs.mediaType.rawValue == rhs.mediaType.rawValue {
                    ascendingResult = lhs.createdAt < rhs.createdAt
                } else {
                    ascendingResult = lhs.mediaType.rawValue < rhs.mediaType.rawValue
                }
            case .duration:
                let ld = cachedDuration(for: lhs)
                let rd = cachedDuration(for: rhs)
                ascendingResult = ld == rd ? (lhs.createdAt < rhs.createdAt) : (ld < rd)
            case .size:
                ascendingResult = lhs.byteSize == rhs.byteSize ? (lhs.createdAt < rhs.createdAt) : (lhs.byteSize < rhs.byteSize)
            case .status:
                let ls = statusLabel(for: lhs)
                let rs = statusLabel(for: rhs)
                ascendingResult = ls == rs ? (lhs.createdAt < rhs.createdAt) : (ls < rs)
            }
            return sortAscending ? ascendingResult : !ascendingResult
        }
    }

    public func groupedByDay(_ items: [CaptureHistoryItem], calendar: Calendar = .current) -> [LibraryDayGroup] {
        var order: [Date] = []
        var buckets: [Date: [CaptureHistoryItem]] = [:]
        for item in items {
            let day = calendar.startOfDay(for: item.createdAt)
            if buckets[day] == nil {
                order.append(day)
                buckets[day] = []
            }
            buckets[day]?.append(item)
        }
        return order.map { day in
            let title: String
            if calendar.isDateInToday(day) {
                title = "Today"
            } else if calendar.isDateInYesterday(day) {
                title = "Yesterday"
            } else {
                title = Self.dayHeaderFormatter.string(from: day)
            }
            return LibraryDayGroup(
                id: Self.dayIDFormatter.string(from: day),
                title: title,
                date: day,
                items: buckets[day] ?? []
            )
        }
    }

    public func cachedDuration(for item: CaptureHistoryItem) -> Double {
        guard item.mediaType == .video else { return 0 }
        let url = URL(fileURLWithPath: item.filePath)
        return VideoThumbnailCache.shared.cachedEntry(for: url)?.metadata.durationSeconds ?? 0
    }

    public func statusLabel(for item: CaptureHistoryItem) -> String {
        if item.deletedAt != nil { return "Deleted" }
        if item.mediaType == .video {
            return VideoThumbnailCache.editBadge(
                for: item.filePath,
                projectPath: item.projectPath,
                historyStore: historyStore
            ).label
        }
        return item.isPinned ? "Pinned" : "Saved"
    }

    public func cachedTranscriptText(for item: CaptureHistoryItem) -> String? {
        guard item.mediaType == .video else { return nil }
        // Raw media is never modified, so key the cache on the transcript/caption sidecars that
        // `HistoryStore.transcriptText` actually reads (and on the project the item points at).
        let signature = HistoryStore.transcriptSourceSignature(for: item)
        if let cached = transcriptCache[item.filePath], cached.signature == signature {
            return cached.text.isEmpty ? nil : cached.text
        }
        let text = HistoryStore.transcriptText(for: item) ?? ""
        transcriptCache[item.filePath] = (signature, text)
        return text.isEmpty ? nil : text
    }

    /// Drops cached transcript text, e.g. after a transcript is attached or a version is selected.
    public func invalidateTranscriptCache(for filePath: String? = nil) {
        if let filePath {
            transcriptCache.removeValue(forKey: filePath)
        } else {
            transcriptCache.removeAll()
        }
    }

    // MARK: - Selection & Keyboard Navigation

    public func selectedItems() -> [CaptureHistoryItem] {
        let visible = displayedItems()
        return visible.filter { selectedItemIDs.contains($0.id) }
    }

    public func primarySelectedItem() -> CaptureHistoryItem? {
        let visible = displayedItems()
        if let anchor = selectionAnchorID,
           selectedItemIDs.contains(anchor),
           let found = visible.first(where: { $0.id == anchor }) {
            return found
        }
        return visible.first { selectedItemIDs.contains($0.id) }
    }

    public func selectItem(_ id: UUID, extending: Bool, toggling: Bool) {
        let visible = displayedItems()
        if extending, let anchor = selectionAnchorID,
           let anchorIndex = visible.firstIndex(where: { $0.id == anchor }),
           let targetIndex = visible.firstIndex(where: { $0.id == id }) {
            let lower = min(anchorIndex, targetIndex)
            let upper = max(anchorIndex, targetIndex)
            selectedItemIDs = Set(visible[lower...upper].map(\.id))
            return
        }
        if toggling {
            if selectedItemIDs.contains(id) {
                selectedItemIDs.remove(id)
            } else {
                selectedItemIDs.insert(id)
                selectionAnchorID = id
            }
            return
        }
        selectedItemIDs = [id]
        selectionAnchorID = id
    }

    public func selectAllVisible() {
        let visible = displayedItems()
        selectedItemIDs = Set(visible.map(\.id))
        selectionAnchorID = visible.first?.id
    }

    public func moveSelection(offset: Int) {
        let visible = displayedItems()
        guard !visible.isEmpty else { return }
        guard let current = primarySelectedItem(),
              let idx = visible.firstIndex(where: { $0.id == current.id }) else {
            selectedItemIDs = [visible[0].id]
            selectionAnchorID = visible[0].id
            return
        }
        let nextIdx = max(0, min(visible.count - 1, idx + offset))
        let nextID = visible[nextIdx].id
        selectedItemIDs = [nextID]
        selectionAnchorID = nextID
    }

    // MARK: - Item Actions

    public func openItem(_ item: CaptureHistoryItem) {
        let url = URL(fileURLWithPath: item.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorBannerMessage = "File not found on disk: \(url.lastPathComponent)"
            return
        }
        if item.mediaType == .video {
            TakeReviewWindowController.shared.show(url: url)
        } else if let projectPath = item.projectPath, FileManager.default.fileExists(atPath: projectPath) {
            AnnotateWindowController.openFile(url: URL(fileURLWithPath: projectPath))
        } else {
            AnnotateWindowController.openFile(url: url)
        }
    }

    public func openSelected() {
        if let item = primarySelectedItem() {
            openItem(item)
        }
    }

    public func togglePin(for item: CaptureHistoryItem) {
        historyStore.togglePin(id: item.id)
        statusBannerMessage = item.isPinned ? "Unpinned \"\(item.title)\"" : "Pinned \"\(item.title)\""
    }

    public func setPinnedForSelected(_ pinned: Bool) {
        let ids = selectedItems().map(\.id)
        guard !ids.isEmpty else { return }
        historyStore.setPinned(pinned, ids: ids)
        statusBannerMessage = pinned ? "Pinned \(ids.count) item(s)" : "Unpinned \(ids.count) item(s)"
    }

    public func moveItemsToRecentlyDeleted(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        if selectedSection == .recentlyDeleted {
            for id in ids {
                historyStore.deleteItem(id: id)
            }
            selectedItemIDs.subtract(ids)
            statusBannerMessage = "Permanently deleted \(ids.count) item(s)"
        } else {
            historyStore.moveToRecentlyDeleted(ids: ids)
            deletedUndoStack.append(ids)
            selectedItemIDs.subtract(ids)
            statusBannerMessage = "Moved \(ids.count) item(s) to Recently Deleted — press ⌘Z to undo"
        }
    }

    public func moveSelectedToRecentlyDeleted() {
        let ids = selectedItems().map(\.id)
        moveItemsToRecentlyDeleted(ids)
    }

    @discardableResult
    public func undoLastDelete() -> Bool {
        // Skip batches whose rows were purged or pruned since they were deleted.
        while let lastBatch = deletedUndoStack.popLast() {
            guard !lastBatch.isEmpty else { continue }
            let restored = historyStore.restoreFromRecentlyDeleted(ids: lastBatch)
            guard !restored.isEmpty else { continue }
            let restoredSet = Set(restored)
            selectedItemIDs = restoredSet
            selectionAnchorID = lastBatch.first { restoredSet.contains($0) }
            let missing = lastBatch.count - restored.count
            statusBannerMessage = missing > 0
                ? "Restored \(restored.count) item(s); \(missing) had already been permanently removed"
                : "Restored \(restored.count) item(s)"
            return true
        }
        statusBannerMessage = "Nothing to undo — the deleted item(s) were permanently removed"
        return false
    }

    public func restoreFromRecentlyDeleted(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let restored = historyStore.restoreFromRecentlyDeleted(ids: ids)
        selectedItemIDs.subtract(ids)
        statusBannerMessage = "Restored \(restored.count) item(s)"
    }

    public func permanentlyDelete(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            historyStore.deleteItem(id: id)
        }
        selectedItemIDs.subtract(ids)
        statusBannerMessage = "Permanently deleted \(ids.count) item(s)"
    }

    public func emptyRecentlyDeleted() {
        historyStore.emptyRecentlyDeleted()
        selectedItemIDs.removeAll()
        statusBannerMessage = "Emptied Recently Deleted"
    }

    public func beginRename(_ item: CaptureHistoryItem) {
        renamingItem = item
        renameDraft = item.title
    }

    public func commitRename() {
        guard let item = renamingItem else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            historyStore.renameItem(id: item.id, title: trimmed)
            statusBannerMessage = "Renamed to \"\(trimmed)\""
        }
        renamingItem = nil
        renameDraft = ""
    }

    public func copyItemToPasteboard(_ item: CaptureHistoryItem) {
        let url = URL(fileURLWithPath: item.filePath)
        let pb = NSPasteboard.general
        pb.clearContents()
        var objects: [NSPasteboardWriting] = [url as NSURL]
        if item.mediaType != .video, let img = NSImage(contentsOf: url) {
            objects.append(img)
        }
        pb.writeObjects(objects)
        statusBannerMessage = "Copied \"\(item.title)\" to Clipboard"
    }

    public func revealInFinder(_ items: [CaptureHistoryItem]) {
        let urls = items.map { URL(fileURLWithPath: $0.filePath) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    public func shareItems(_ items: [CaptureHistoryItem], anchorView: NSView? = nil) {
        let urls = items.map { URL(fileURLWithPath: $0.filePath) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        let picker = NSSharingServicePicker(items: urls)
        let targetView = anchorView ?? NSApp.keyWindow?.contentView
        if let targetView {
            let rect = NSRect(x: targetView.bounds.midX, y: targetView.bounds.maxY - 40, width: 1, height: 1)
            picker.show(relativeTo: rect, of: targetView, preferredEdge: .minY)
        }
    }

    public func extractOCRForItem(_ item: CaptureHistoryItem) {
        guard item.mediaType != .video else { return }
        let url = URL(fileURLWithPath: item.filePath)
        guard let nsImg = NSImage(contentsOf: url),
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        let result = OCRService.shared.recognizeTextAndQRCodes(
            in: cg,
            language: settings.ocrLanguage,
            keepLineBreaks: settings.ocrKeepLineBreaks,
            detectLinks: settings.ocrDetectLinks
        )
        let trimmed = result.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            historyStore.updateOCRText(for: item.id, text: trimmed)
            historyStore.flushPendingSearchFolding()
            statusBannerMessage = "Extracted \(trimmed.count) characters via Vision OCR"
        } else {
            statusBannerMessage = "No text detected in \"\(item.title)\""
        }
    }

    // MARK: - Drag-and-Drop & Import

    public func importDroppedURLs(_ urls: [URL], targetSection: MainSidebarSection? = nil) {
        guard !urls.isEmpty else { return }
        let mediaURLs = urls.filter {
            ExternalMediaImporter.supportedExtensions.contains($0.pathExtension.lowercased())
        }
        if let firstMedia = mediaURLs.first {
            let openInReview = (targetSection == .videoProjects || targetSection == .recordings || targetSection == .podcastClips || targetSection == nil)
            let store = historyStore
            statusBannerMessage = "Importing \(firstMedia.lastPathComponent) in place…"
            errorBannerMessage = nil
            Task.detached(priority: .userInitiated) {
                do {
                    let result = try ExternalMediaImporter.importFile(at: firstMedia, historyStore: store)
                    await MainActor.run {
                        self.refreshAll()
                        self.statusBannerMessage = "Imported \(result.title) in place"
                        if openInReview {
                            TakeReviewWindowController.shared.show(url: result.sourceURL)
                        }
                    }
                } catch {
                    await MainActor.run {
                        self.errorBannerMessage = error.localizedDescription
                    }
                }
            }
            return
        }

        let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"]
        let imageURLs = urls.filter { imageExts.contains($0.pathExtension.lowercased()) }
        if !imageURLs.isEmpty {
            for url in imageURLs {
                if let data = try? Data(contentsOf: url),
                   let nsImg = NSImage(data: data),
                   let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let mediaType: CaptureMediaType = url.pathExtension.lowercased() == "gif" ? .gif : .screenshot
                    let item = historyStore.recordCapture(
                        image: cg,
                        imageData: data,
                        title: url.deletingPathExtension().lastPathComponent,
                        mediaType: mediaType,
                        fileExtension: url.pathExtension.lowercased()
                    )
                    if targetSection == .pinned {
                        historyStore.setPinned(true, ids: [item.id])
                    }
                }
            }
            refreshAll()
            statusBannerMessage = "Imported \(imageURLs.count) image(s)"
        } else {
            errorBannerMessage = "Drop supported video/audio (.mp4, .mov, .mkv, .wav, .m4a) or image files."
        }
    }

    public func importMediaViaPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Video, Audio, or Image"
        panel.message = "Video and audio files are referenced in place without copying."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.mpeg4Movie, .quickTimeMovie, .movie, .wav, .mpeg4Audio, .image]
        for ext in ["m4v", "mkv"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importDroppedURLs(panel.urls, targetSection: selectedSection)
    }

    public func refreshBrandKits() {
        brandKits = brandKitStore.listKits(seedStarterIfEmpty: true)
        if selectedBrandKitSlug.isEmpty || !brandKits.contains(where: { $0.slug == selectedBrandKitSlug }) {
            selectedBrandKitSlug = brandKits.first?.slug ?? ""
        }
    }

    public func previewBrandKit(_ kit: BrandKit) {
        do {
            let url = try brandKitStore.writeOnePagePreview(for: kit)
            NSWorkspace.shared.open(url)
            statusBannerMessage = "Opened Brand Kit specimen for \(kit.name)"
        } catch {
            errorBannerMessage = error.localizedDescription
        }
    }

    public func chooseBrandFolderToImport() {
        let panel = NSOpenPanel()
        panel.title = "Import Brand Folder"
        panel.message = "Select a folder containing logos, custom fonts, brand guides, stings, music, or SFX."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        do {
            pendingBrandFolderScan = try BrandFolderImporter.scanFolder(at: folderURL)
            showingBrandFolderSheet = true
            errorBannerMessage = nil
        } catch {
            errorBannerMessage = error.localizedDescription
        }
    }

    public func refreshAll() {
        historyStore.reload()
        studioHomeModel.refresh()
        refreshBrandKits()
        if settings.clipboardHistoryEnabled {
            clipboardStore.checkSystemPasteboard()
        }
    }

    private static let dayHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private static let dayIDFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

// MARK: - Main Library NSWindow Controller (Single Unified Apple-Style Window)

public final class CatchMainWindowController: NSObject, NSWindowDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = CatchMainWindowController()

    @MainActor public lazy var state: CatchMainWindowState = CatchMainWindowState()
    private var window: NSWindow?
    private var keyMonitor: Any?
    private var quickLookURLs: [URL] = []

    public var hostedWindow: NSWindow? { window }

    public var isMainWindowVisible: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    public var isMainWindowKey: Bool {
        guard let window else { return false }
        return window.isKeyWindow
    }

    public func show(section: MainSidebarSection? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                if let section {
                    self.state.selectedSection = section
                }
                self.state.refreshAll()

                if let existing = self.window {
                    if existing.isMiniaturized {
                        existing.deminiaturize(nil)
                    }
                    existing.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    return
                }

                let win = NSWindow(
                    contentRect: NSRect(x: 100, y: 80, width: 1200, height: 780),
                    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                    backing: .buffered,
                    defer: false
                )
                win.minSize = NSSize(width: 960, height: 620)
                win.title = "Catch"
                win.titleVisibility = .visible
                win.titlebarAppearsTransparent = true
                win.toolbarStyle = .unified
                win.collectionBehavior.insert(.fullScreenPrimary)
                win.isReleasedWhenClosed = false
                win.delegate = self

                let rootView = CatchMainWindowRootView(
                    state: self.state,
                    onToggleQuickLook: { [weak self] in self?.toggleQuickLook() }
                )
                win.contentViewController = NSHostingController(rootView: rootView)
                if !win.setFrameUsingName("CatchMainLibraryWindow") {
                    win.center()
                }
                win.setFrameAutosaveName("CatchMainLibraryWindow")

                self.window = win
                self.installKeyboardMonitor()
                win.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    @MainActor
    public func toggleSidebar() {
        if state.columnVisibility == .detailOnly {
            state.columnVisibility = .all
        } else {
            state.columnVisibility = .detailOnly
        }
    }

    @MainActor
    public func toggleInspector() {
        state.isInspectorVisible.toggle()
    }

    @MainActor
    public func setViewMode(_ mode: LibraryViewMode) {
        state.viewMode = mode
    }

    @MainActor
    public func focusSearchField() {
        guard let window else { return }
        if let searchField = findSearchField(in: window.contentView?.superview ?? window.contentView) {
            window.makeFirstResponder(searchField)
        }
    }

    private func findSearchField(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let sf = view as? NSSearchField { return sf }
        for sub in view.subviews {
            if let found = findSearchField(in: sub) { return found }
        }
        return nil
    }

    // MARK: - Quick Look (Space)

    @MainActor
    public func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
            return
        }
        let selected = state.selectedItems()
        let urls = selected.map { URL(fileURLWithPath: $0.filePath) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        quickLookURLs = urls
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        quickLookURLs.count
    }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        quickLookURLs[index] as NSURL
    }

    // MARK: - Window-Scoped Keyboard Shortcuts (Space, Return, Backspace, ⌘Z)

    private func installKeyboardMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window,
                  window.attachedSheet == nil else {
                return event
            }
            if Self.isTextInputFocused(in: window) {
                return event
            }

            let handled = MainActor.assumeIsolated { () -> Bool in
                guard self.state.selectedSection.isLibrarySection else { return false }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

                // Space -> Quick Look
                if event.keyCode == 49 && flags.isEmpty {
                    guard !self.state.selectedItemIDs.isEmpty else { return false }
                    self.toggleQuickLook()
                    return true
                }
                // Return / Enter -> Open selected item
                if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty {
                    guard !self.state.selectedItemIDs.isEmpty else { return false }
                    self.state.openSelected()
                    return true
                }
                // Backspace / Forward Delete -> Move to Recently Deleted
                if (event.keyCode == 51 || event.keyCode == 117) && (flags.isEmpty || flags == .command) {
                    guard !self.state.selectedItemIDs.isEmpty else { return false }
                    self.state.moveSelectedToRecentlyDeleted()
                    return true
                }
                // ⌘Z -> Undo soft delete
                if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
                    if self.state.canUndoDelete {
                        return self.state.undoLastDelete()
                    }
                }
                return false
            }
            return handled ? nil : event
        }
    }

    public static func isTextInputFocused(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if responder is NSTextView || responder is NSTextField || responder is NSText {
            return true
        }
        return false
    }

    public func windowWillClose(_ notification: Notification) {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
    }
}

// MARK: - Root 3-Column Apple-Style SwiftUI View

public struct CatchMainWindowRootView: View {
    @ObservedObject var state: CatchMainWindowState
    let onToggleQuickLook: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: CatchMainWindowState, onToggleQuickLook: @escaping () -> Void = {}) {
        self.state = state
        self.onToggleQuickLook = onToggleQuickLook
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $state.columnVisibility) {
            MainSidebarView(state: state)
                .navigationSplitViewColumnWidth(min: 200, ideal: state.sidebarWidth, max: 320)
        } detail: {
            LibraryGridView(state: state, onToggleQuickLook: onToggleQuickLook)
                .navigationTitle(state.selectedSection.title)
                .navigationSubtitle(subtitleText)
        }
        .navigationSplitViewStyle(.balanced)
        .inspector(isPresented: $state.isInspectorVisible) {
            LibraryInspectorView(state: state, onToggleQuickLook: onToggleQuickLook)
                .inspectorColumnWidth(min: 260, ideal: 300, max: 360)
        }
        .modifier(MainLibraryToolbarModifier(state: state))
        .searchable(
            text: $state.searchQuery,
            placement: .toolbar,
            prompt: state.searchPlaceholder
        )
        .sheet(item: $state.renamingItem) { item in
            RenameCaptureSheet(
                originalTitle: item.title,
                draft: $state.renameDraft,
                onCancel: { state.renamingItem = nil },
                onSave: { state.commitRename() }
            )
        }
        .sheet(item: $state.podcastClipsTarget) { project in
            PodcastClipsLauncherSheet(project: project)
        }
        .sheet(isPresented: $state.showingBrandFolderSheet) {
            if let scan = state.pendingBrandFolderScan {
                BrandFolderImportSheetView(scan: scan, brandKitStore: state.brandKitStore) { savedKit in
                    state.refreshBrandKits()
                    state.selectedBrandKitSlug = savedKit.slug
                    state.statusBannerMessage = "Imported Brand Kit '\(savedKit.name)'."
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: state.selectedSection)
    }

    private var subtitleText: String {
        if state.selectedSection.isLibrarySection {
            let count = state.displayedItems().count
            return "\(count) \(count == 1 ? "item" : "items")"
        }
        switch state.selectedSection {
        case .videoProjects:
            let count = state.studioHomeModel.projects.count
            return "\(count) \(count == 1 ? "project" : "projects")"
        case .podcastClips:
            return "Score, audition & export 9:16 clips or Premiere/Resolve XML"
        case .brandKits:
            let count = state.brandKits.count
            return "\(count) Brand \(count == 1 ? "Kit" : "Kits")"
        case .clipboard:
            let count = state.clipboardStore.entries.count
            return "\(count) \(count == 1 ? "entry" : "entries")"
        default:
            return ""
        }
    }
}

// MARK: - Rename Sheet & Podcast Clips Sheet Wrapper

private struct RenameCaptureSheet: View {
    let originalTitle: String
    @Binding var draft: String
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Capture")
                .font(.headline)
            TextField("Title", text: $draft)
                .textFieldStyle(.roundedBorder)
                .onSubmit(onSave)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: onSave)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

private struct PodcastClipsLauncherSheet: View {
    let project: StudioProjectSummary
    @StateObject private var model: PodcastClipsSheetModel

    init(project: StudioProjectSummary) {
        self.project = project
        _model = StateObject(wrappedValue: PodcastClipsSheetModel(
            primaryVideoURL: project.sourceVideoURL,
            editEngine: CatchEditEngine(),
            brandKitStore: .shared,
            initialBrandKitSlug: project.brandKitID
        ))
    }

    var body: some View {
        PodcastClipsSheetView(model: model)
    }
}

// MARK: - Native Liquid Glass / Material Surface Helper

public struct CatchAdaptiveSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    public func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(contrast == .increased ? Color.primary.opacity(0.45) : Color.primary.opacity(0.12), lineWidth: 1)
                )
        } else if #available(macOS 26.0, *) {
            if interactive {
                content
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                content
                    .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            content
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(contrast == .increased ? Color.primary.opacity(0.4) : Color.primary.opacity(0.10), lineWidth: 1)
                )
        }
    }
}

public extension View {
    func catchAdaptiveSurface(cornerRadius: CGFloat = 10, interactive: Bool = false) -> some View {
        modifier(CatchAdaptiveSurfaceModifier(cornerRadius: cornerRadius, interactive: interactive))
    }
}
