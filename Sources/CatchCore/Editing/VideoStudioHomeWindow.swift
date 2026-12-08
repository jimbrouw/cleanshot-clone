import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Video Studio Home Window Controller (`⌘⇧E`)

public final class VideoStudioHomeWindowController {
    public static let shared = VideoStudioHomeWindowController()
    private var window: NSWindow?
    private var model: VideoStudioHomeModel?

    public func show() {
        DispatchQueue.main.async {
            if let window = self.window {
                self.model?.refresh()
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            let model = VideoStudioHomeModel()
            self.model = model
            let win = NSWindow(
                contentRect: NSRect(x: 120, y: 90, width: 1120, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.minSize = NSSize(width: 940, height: 640)
            win.title = "Catch Video Studio"
            win.toolbarStyle = .unified
            win.collectionBehavior.insert(.fullScreenPrimary)
            win.setFrameAutosaveName("CatchVideoStudioHomeWindow")
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: VideoStudioHomeView(model: model))
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            self.window = win
        }
    }
}

// MARK: - View Model

@MainActor
public final class VideoStudioHomeModel: ObservableObject {
    public let historyStore: HistoryStore
    public let brandKitStore: BrandKitStore

    @Published public var projects: [StudioProjectSummary] = []
    @Published public var brandKits: [BrandKit] = []
    @Published public var selectedBrandKitSlug: String = ""
    @Published public var selectedLane: SkillLaneID = .autoFullEdit
    @Published public var referenceReelInput: String = ""
    @Published public var searchQuery: String = ""
    @Published public var statusMessage: String?
    @Published public var errorMessage: String?
    @Published public var isImporting: Bool = false

    @Published public var pendingBrandFolderScan: BrandFolderScanResult?
    @Published public var showingBrandFolderSheet: Bool = false

    public init(
        historyStore: HistoryStore = .shared,
        brandKitStore: BrandKitStore = .shared
    ) {
        self.historyStore = historyStore
        self.brandKitStore = brandKitStore
        refresh()
    }

    public var filteredProjects: [StudioProjectSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return projects }
        return projects.filter { project in
            project.title.lowercased().contains(q)
                || project.lane.lowercased().contains(q)
                || (project.brandKitID?.lowercased().contains(q) ?? false)
        }
    }

    public var recentStudioTakes: [StudioProjectSummary] {
        Array(projects.filter(\.hasMultiStream).prefix(6))
    }

    public func refresh() {
        historyStore.reload()
        brandKits = brandKitStore.listKits(seedStarterIfEmpty: true)
        if selectedBrandKitSlug.isEmpty || !brandKits.contains(where: { $0.slug == selectedBrandKitSlug }) {
            selectedBrandKitSlug = brandKits.first?.slug ?? ""
        }
        projects = ProjectStageReader.recentVideoProjects(historyStore: historyStore, limit: 30)
    }

    public func importDroppedMediaURLs(_ urls: [URL]) {
        guard let mediaURL = urls.first(where: {
            ExternalMediaImporter.supportedExtensions.contains($0.pathExtension.lowercased())
        }) else {
            errorMessage = "Drop a supported video or audio file (.mp4, .mov, .m4v, .mkv, .wav, .m4a)."
            return
        }
        importMediaAndOpen(url: mediaURL)
    }

    public func chooseMediaFileFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Video or Podcast Episode"
        panel.message = "Files are referenced non-destructively in place (never copied or modified)."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.mpeg4Movie, .quickTimeMovie, .movie, .wav, .mpeg4Audio]
        for ext in ["m4v", "mkv"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importMediaAndOpen(url: url)
    }

    public func importMediaAndOpen(url: URL) {
        isImporting = true
        errorMessage = nil
        statusMessage = "Indexing \(url.lastPathComponent) in place…"

        let store = historyStore
        let lane = selectedLane
        let kitSlug = selectedBrandKitSlug
        let refReel = referenceReelInput.trimmingCharacters(in: .whitespacesAndNewlines)

        Task.detached(priority: .userInitiated) {
            do {
                let result = try ExternalMediaImporter.importFile(at: url, historyStore: store)
                let projectDir = result.projectDir ?? CatchEditEngine.defaultProjectDirectory(for: result.sourceURL)
                if !refReel.isEmpty {
                    try? ProjectStageReader.saveReferenceReel(ReferenceReelRecord(source: refReel), in: projectDir)
                }
                await MainActor.run {
                    self.isImporting = false
                    self.statusMessage = "Opened \(result.title) in Review Studio."
                    self.refresh()
                    TakeReviewWindowController.shared.show(
                        url: result.sourceURL,
                        launchOptions: TakeReviewLaunchOptions(
                            initialLane: refReel.isEmpty ? lane : .cloneReferenceReel,
                            initialBrandKitSlug: kitSlug.isEmpty ? nil : kitSlug,
                            initialReferenceReel: refReel.isEmpty ? nil : refReel
                        )
                    )
                }
            } catch {
                await MainActor.run {
                    self.isImporting = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func handleDroppedReferenceURLs(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let ext = first.pathExtension.lowercased()
        guard ["mp4", "mov", "m4v", "mkv"].contains(ext) else {
            errorMessage = "Reference reel must be a video file (.mp4, .mov, .m4v, .mkv) or URL."
            return
        }
        referenceReelInput = first.path
        selectedLane = .cloneReferenceReel
        statusMessage = "Reference reel attached — Clone Reference Reel lane selected."
        errorMessage = nil
    }

    public func chooseReferenceReelFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose Reference Reel"
        panel.message = "Select a reference .mp4 or .mov whose pacing, captions, and style should be cloned into STYLE-GUIDE.md."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        referenceReelInput = url.path
        selectedLane = .cloneReferenceReel
        statusMessage = "Reference reel attached: \(url.lastPathComponent)"
        errorMessage = nil
    }

    public func openProject(_ project: StudioProjectSummary) {
        let ref = referenceReelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveRef = ref.isEmpty ? project.referenceReel : ref
        let effectiveKit = project.brandKitID ?? (selectedBrandKitSlug.isEmpty ? nil : selectedBrandKitSlug)
        let effectiveLane = SkillLaneCatalog.lane(matchingRawID: project.lane).id
        TakeReviewWindowController.shared.show(
            url: project.sourceVideoURL,
            launchOptions: TakeReviewLaunchOptions(
                initialLane: effectiveLane,
                initialBrandKitSlug: effectiveKit,
                initialReferenceReel: effectiveRef
            )
        )
    }

    public func previewBrandKit(_ kit: BrandKit) {
        do {
            let previewURL = try brandKitStore.writeOnePagePreview(for: kit)
            NSWorkspace.shared.open(previewURL)
            statusMessage = "Opened Brand Kit specimen for \(kit.name)."
        } catch {
            errorMessage = error.localizedDescription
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
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Video Studio Home SwiftUI View

public struct VideoStudioHomeView: View {
    @ObservedObject var model: VideoStudioHomeModel
    @State private var isDropTargeted = false
    @State private var isRefDropTargeted = false

    public init(model: VideoStudioHomeModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerBanner
                intakeGridSection
                brandKitSection
                recentProjectsSection
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Import Media…", systemImage: "plus.rectangle.on.folder") {
                    model.chooseMediaFileFromPanel()
                }
            }
            ToolbarItem(placement: .automatic) {
                Button("Record Take", systemImage: "record.circle") {
                    ScreenRecordingStudio.shared.presentStudio(
                        captureMode: .fullscreen,
                        cameraMode: .separateFullResFile,
                        exportWAVStems: true
                    )
                }
                .help("Open Catch Studio Dual 4K ISO Recorder")
            }
            ToolbarItem(placement: .automatic) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    model.refresh()
                }
            }
        }
        .searchable(text: $model.searchQuery, placement: .toolbar, prompt: "Filter projects or lanes")
        .onAppear {
            model.refresh()
        }
        .sheet(isPresented: $model.showingBrandFolderSheet) {
            if let scan = model.pendingBrandFolderScan {
                BrandFolderImportSheetView(scan: scan, brandKitStore: model.brandKitStore) { savedKit in
                    model.refresh()
                    model.selectedBrandKitSlug = savedKit.slug
                    model.statusMessage = "Imported Brand Kit '\(savedKit.name)'."
                }
            }
        }
    }

    // MARK: - Header

    private var headerBanner: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Label("Catch Video Studio", systemImage: "sparkles.tv.fill")
                        .font(.title2.weight(.bold))
                    Text("Non-Destructive · HyperFrames")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                }
                Text("Drop raw footage or a podcast episode, optionally pair a reference reel & Brand Kit, and resume any project from its durable stage checkpoint.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.isImporting {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Intake Drop Zone + Optional Reference Reel + Quick Studio Takes

    private var intakeGridSection: some View {
        HStack(alignment: .top, spacing: 16) {
            // Primary Drop Zone
            VStack(spacing: 12) {
                Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "film.badge.plus")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)

                VStack(spacing: 4) {
                    Text("Drop Raw Video or Podcast Audio")
                        .font(.headline)
                    Text(".mp4, .mov, .m4v, .mkv, .wav, .m4a — referenced in place, never copied")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button("Choose Media File…", systemImage: "folder") {
                        model.chooseMediaFileFromPanel()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)

                    Picker("Start Lane", selection: $model.selectedLane) {
                        ForEach(SkillLaneCatalog.lanes) { lane in
                            Label(lane.title, systemImage: lane.symbol).tag(lane.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 230)
                }

                if !model.recentStudioTakes.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Recent Multi-Stream Studio Takes")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(model.recentStudioTakes) { take in
                                    Button {
                                        model.openProject(take)
                                    } label: {
                                        Label(take.title, systemImage: "video.badge.waveform")
                                            .font(.caption)
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 196)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.28),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.25, dash: [6, 5])
                    )
            )
            .dropDestination(for: URL.self) { urls, _ in
                model.importDroppedMediaURLs(urls)
                return true
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }

            // Optional Reference Reel Slot (`reel-style-clone` -> `STYLE-GUIDE.md`)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Reference Reel (Optional)", systemImage: "doc.on.doc.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("reel-style-clone")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                }

                Text("Drop a winning .mp4/.mov or paste a path/URL to reverse-engineer its pacing, framing, captions & cards into STYLE-GUIDE.md.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    TextField("Path or reference reel URL…", text: $model.referenceReelInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Button("Browse…") {
                        model.chooseReferenceReelFromPanel()
                    }
                    .controlSize(.small)
                    if !model.referenceReelInput.isEmpty {
                        Button {
                            model.referenceReelInput = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear Reference Reel")
                    }
                }

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    Image(systemName: model.referenceReelInput.isEmpty ? "sparkles" : "checkmark.circle.fill")
                        .foregroundStyle(model.referenceReelInput.isEmpty ? Color.secondary : Color.green)
                        .font(.caption)
                    Text(model.referenceReelInput.isEmpty
                         ? "Drop a reference .mp4/.mov anywhere on this card"
                         : "Style clone armed — Stage 1 will generate STYLE-GUIDE.md")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 340, maxWidth: 340, minHeight: 196, alignment: .topLeading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isRefDropTargeted ? Color.pink.opacity(0.10) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isRefDropTargeted ? Color.pink : Color.primary.opacity(0.10),
                        lineWidth: isRefDropTargeted ? 1.75 : 1
                    )
            )
            .dropDestination(for: URL.self) { urls, _ in
                model.handleDroppedReferenceURLs(urls)
                return true
            } isTargeted: { targeted in
                isRefDropTargeted = targeted
            }
        }
    }

    // MARK: - Brand Kit Visual Picker

    private var brandKitSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            BrandKitVisualPickerView(
                brandKits: model.brandKits,
                selectedSlug: $model.selectedBrandKitSlug,
                compact: false,
                onPreviewKit: { model.previewBrandKit($0) },
                onImportBrandFolder: { model.chooseBrandFolderToImport() }
            )

            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if let status = model.statusMessage {
                Label(status, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Recent Video Projects Grid

    private var recentProjectsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Recent Video Projects", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("(\(model.filteredProjects.count))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Synced with .catch-edit/ checkpoints & editor.py")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if model.filteredProjects.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "film")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text("No video projects yet")
                        .font(.callout.weight(.medium))
                    Text("Drop a video file above or record a take in Catch Studio to start your first project.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 14)], spacing: 14) {
                    ForEach(model.filteredProjects) { project in
                        StudioProjectCardView(
                            project: project,
                            onResume: { model.openProject(project) }
                        )
                    }
                }
            }
        }
    }
}

private struct StudioProjectCardView: View {
    let project: StudioProjectSummary
    let onResume: () -> Void
    @State private var isHovered = false

    private var editBadge: VideoEditBadgeInfo {
        if let version = project.currentVersion {
            let qaSuffix: String
            if let qa = project.qaVerdict {
                switch qa.uppercased() {
                case "PASS": qaSuffix = " · QA PASS"
                case "PASS_WITH_WARNINGS": qaSuffix = " · QA WARN"
                default: qaSuffix = " · QA \(qa.uppercased())"
                }
            } else {
                qaSuffix = ""
            }
            return VideoEditBadgeInfo(label: "\(version)\(qaSuffix)", version: version, qaVerdict: project.qaVerdict)
        }
        return VideoEditBadgeInfo(label: "Raw", version: nil, qaVerdict: nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VideoThumbnailView(
                videoURL: project.sourceVideoURL,
                editBadge: editBadge,
                height: 138
            )

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(project.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if project.openNotesCount > 0 {
                    Label("\(project.openNotesCount)", systemImage: "bubble.left.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                        .help("\(project.openNotesCount) open revision note(s)")
                }
            }

            // Durable 6-stage checkpoint strip (Ingest -> Style -> Storyboard -> Sound -> QA -> Review)
            HStack(spacing: 4) {
                ForEach(project.stages) { snap in
                    VStack(spacing: 3) {
                        Capsule()
                            .fill(stageColor(snap.status))
                            .frame(height: 4)
                        Text(snap.stage.homePillTitle)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(snap.status == .pending ? .tertiary : .secondary)
                            .lineLimit(1)
                    }
                    .help("\(snap.stage.shortTitle): \(snap.detail ?? snap.status.rawValue)")
                }
            }

            HStack(spacing: 6) {
                let laneDef = SkillLaneCatalog.lane(matchingRawID: project.lane)
                Label(laneDef.title, systemImage: laneDef.symbol)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Resume") {
                    onResume()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHovered ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.09),
                    lineWidth: isHovered ? 1.5 : 1
                )
        )
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: onResume)
        .contextMenu {
            Button("Resume in Review Studio", action: onResume)
            Button("Reveal Raw Source in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([project.sourceVideoURL])
            }
            if FileManager.default.fileExists(atPath: project.projectDir.path) {
                Button("Reveal .catch-edit Project Folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([project.projectDir])
                }
            }
        }
    }

    private func stageColor(_ state: StudioStageState) -> Color {
        switch state {
        case .complete: return .green
        case .running: return .accentColor
        case .skipped: return .secondary.opacity(0.45)
        case .stale: return .orange
        case .failed: return .red
        case .pending: return .secondary.opacity(0.18)
        }
    }
}
