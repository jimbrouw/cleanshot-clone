import AppKit
import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class PodcastClipsSheetModel: ObservableObject {
    public let primaryVideoURL: URL
    public let editEngine: CatchEditEngine
    public let brandKitStore: BrandKitStore
    public let pipeline: ClipPipelineEngine
    public let auditionPlayer: AVPlayer

    @Published public var brandKits: [BrandKit] = []
    @Published public var selectedBrandKitSlug: String = ""
    @Published public var plan: EpisodeClipPlan?
    @Published public var renderSummary: ClipBatchRenderSummary?
    @Published public var targetClipCount: Int = 6
    @Published public var minDurationSeconds: Double = 20.0
    @Published public var maxDurationSeconds: Double = 65.0
    @Published public var renderQuality: String = "standard"
    @Published public var includeHorizontal: Bool = false

    // Inline Clip Audition & Visual Crop Preview State
    @Published public var selectedClipID: String?
    @Published public var auditionPlayhead: Double = 0.0
    @Published public var isAuditionPlaying: Bool = false
    @Published public var activeAuditionEnd: Double?
    @Published public var cropPreviewCache: [String: VisualCropPreviewPair] = [:]
    @Published public var loadingCropPreviewClipID: String?

    @Published public var isBusy: Bool = false
    @Published public var progressValue: Double = 0.0
    @Published public var statusText: String = ""
    @Published public var errorMessage: String?
    @Published public var lastExportBundle: ClipDeliverablesBundle?
    @Published public var xmlExportLayout: XMEMLLayout = .both

    // Project Memory & Cut Brief state (Milestone B)
    @Published public var projectMemory: ProjectMemory = ProjectMemory()
    @Published public var showingCutBriefForm: Bool = false
    @Published public var cutBriefQuestions: [CutBriefQuestion] = []
    @Published public var suggestedCutBrief: CutBrief = CutBrief()
    @Published public var cutBriefTopicOptions: [String] = []

    // Quick New Brand Kit sheet state
    @Published public var showingNewKitEditor: Bool = false
    @Published public var pendingFolderScan: BrandFolderScanResult?
    @Published public var showingFolderImportSheet: Bool = false
    @Published public var newKitName: String = ""
    @Published public var newKitPrimaryHex: String = "#0D44E8"
    @Published public var newKitAccentHex: String = "#FACC15"
    @Published public var newKitCropMode: String = "zoom_to_speaker"
    @Published public var newKitMusicPath: String = ""
    @Published public var newKitMusicGainDB: Double = -18.0

    private var timeObserver: Any?
    private var playbackEndObservers: [NSObjectProtocol] = []
    private var timeControlObservation: NSKeyValueObservation?

    public init(
        primaryVideoURL: URL,
        editEngine: CatchEditEngine,
        brandKitStore: BrandKitStore = .shared,
        initialBrandKitSlug: String? = nil
    ) {
        self.primaryVideoURL = primaryVideoURL
        self.editEngine = editEngine
        self.brandKitStore = brandKitStore
        self.pipeline = ClipPipelineEngine(
            runtime: editEngine.runtime,
            editEngine: editEngine,
            brandKitStore: brandKitStore
        )
        self.auditionPlayer = AVPlayer()
        let assetURL = primaryVideoURL
        Task.detached(priority: .userInitiated) { [weak self] in
            let item = AVPlayerItem(url: assetURL)
            await MainActor.run {
                self?.auditionPlayer.replaceCurrentItem(with: item)
            }
        }

        timeObserver = auditionPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let sec = time.seconds
            Task { @MainActor [weak self] in
                guard let self, sec.isFinite else { return }
                let playing = (self.auditionPlayer.timeControlStatus == .playing)
                if self.isAuditionPlaying != playing {
                    self.isAuditionPlaying = playing
                }
                let clamped = max(0, sec)
                if playing && abs(self.auditionPlayhead - clamped) >= 0.04 {
                    self.auditionPlayhead = clamped
                }
                if let stopAt = self.activeAuditionEnd, sec >= stopAt, playing {
                    self.auditionPlayer.pause()
                    self.auditionPlayhead = stopAt
                    self.isAuditionPlaying = false
                }
            }
        }

        // The periodic observer stops firing once the item reaches EOF, so playback state is also
        // synchronised from end-of-item / failure notifications and from timeControlStatus itself.
        let center = NotificationCenter.default
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let item = note.object as? AVPlayerItem
                MainActor.assumeIsolated {
                    guard let self, let item, item === self.auditionPlayer.currentItem else { return }
                    self.handleAuditionPlaybackFinished()
                }
            }
            playbackEndObservers.append(observer)
        }
        timeControlObservation = auditionPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus == .playing
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !playing && player.rate == 0 && self.isAuditionPlaying && player.timeControlStatus == .paused {
                        self.isAuditionPlaying = false
                    } else if playing && !self.isAuditionPlaying {
                        self.isAuditionPlaying = true
                    }
                }
            }
        }

        reloadBrandKits(preferredSlug: initialBrandKitSlug)
        loadExistingSidecarState()
    }

    deinit {
        if let timeObserver {
            auditionPlayer.removeTimeObserver(timeObserver)
        }
        for observer in playbackEndObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        timeControlObservation?.invalidate()
        auditionPlayer.pause()
    }

    /// Resets both audition controls to Play when the item ends, fails, or is replaced.
    func handleAuditionPlaybackFinished() {
        auditionPlayer.pause()
        isAuditionPlaying = false
        let now = auditionPlayer.currentTime().seconds
        if let stopAt = activeAuditionEnd {
            auditionPlayhead = now.isFinite ? min(max(0, now), stopAt) : stopAt
        } else if now.isFinite {
            auditionPlayhead = max(0, now)
        }
    }

    /// Duration of the loaded audition item, when known.
    var auditionPlayableDuration: Double? {
        guard let item = auditionPlayer.currentItem else { return nil }
        let seconds = item.duration.seconds
        return (seconds.isFinite && seconds > 0) ? seconds : nil
    }

    public var projectDir: URL {
        CatchEditEngine.defaultProjectDirectory(for: primaryVideoURL)
    }

    public var selectedBrandKit: BrandKit? {
        brandKits.first { $0.slug == selectedBrandKitSlug }
    }

    public var selectedClip: ClipCandidate? {
        guard let clips = plan?.clips else { return nil }
        if let id = selectedClipID, let match = clips.first(where: { $0.id == id }) {
            return match
        }
        return clips.first
    }

    // MARK: - Audition & Boundary Seam Helpers

    public static func boundaryAuditionRange(
        for clip: ClipCandidate,
        leadInSeconds: Double = 2.0,
        checkOutBoundary: Bool = false,
        playableDuration: Double? = nil
    ) -> (start: Double, end: Double) {
        var range: (start: Double, end: Double)
        if checkOutBoundary {
            let start = max(clip.snappedStart, clip.snappedEnd - leadInSeconds)
            let end = clip.snappedEnd + 0.35
            range = (start, max(start + 0.5, end))
        } else {
            let start = max(0, clip.snappedStart - leadInSeconds)
            let end = min(clip.snappedEnd, clip.snappedStart + 2.5)
            range = (start, max(start + 0.5, end))
        }
        // Never ask playback to stop beyond the end of the media: the stop point would be unreachable.
        if let limit = playableDuration, limit.isFinite, limit > 0 {
            range.end = min(range.end, limit)
            range.start = min(range.start, max(0, range.end - 0.05))
        }
        return range
    }

    public static func midpointTimestamp(for clip: ClipCandidate) -> Double {
        max(0, (clip.snappedStart + clip.snappedEnd) * 0.5)
    }

    private func ensurePlayerItemLoaded() {
        if auditionPlayer.currentItem == nil {
            auditionPlayer.replaceCurrentItem(with: AVPlayerItem(url: primaryVideoURL))
        }
    }

    public func selectAndAuditionClip(_ clip: ClipCandidate, autoPlay: Bool = true) {
        ensurePlayerItemLoaded()
        selectedClipID = clip.id
        activeAuditionEnd = clip.snappedEnd
        let target = CMTime(seconds: max(0, clip.snappedStart), preferredTimescale: 600)
        auditionPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        auditionPlayhead = clip.snappedStart
        if autoPlay {
            auditionPlayer.play()
            isAuditionPlaying = true
        }
        loadCropPreviewsIfNeeded(for: clip)
    }

    public func playBoundarySeam(for clip: ClipCandidate, checkOutBoundary: Bool = false) {
        ensurePlayerItemLoaded()
        selectedClipID = clip.id
        let range = Self.boundaryAuditionRange(
            for: clip,
            leadInSeconds: 2.0,
            checkOutBoundary: checkOutBoundary,
            playableDuration: auditionPlayableDuration
        )
        activeAuditionEnd = range.end
        let target = CMTime(seconds: range.start, preferredTimescale: 600)
        auditionPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        auditionPlayhead = range.start
        auditionPlayer.play()
        isAuditionPlaying = true
        statusText = checkOutBoundary
            ? "Auditioning \(clip.id.uppercased()) out-seam (\(HyperFramesFrameMarker.formatTimecode(range.start)) → \(HyperFramesFrameMarker.formatTimecode(range.end)))."
            : "Auditioning \(clip.id.uppercased()) in-seam (-2s lead-in: \(HyperFramesFrameMarker.formatTimecode(range.start)))."
        loadCropPreviewsIfNeeded(for: clip)
    }

    public func toggleAuditionPlayPause() {
        if auditionPlayer.timeControlStatus == .playing {
            auditionPlayer.pause()
            isAuditionPlaying = false
        } else {
            if let clip = selectedClip {
                if auditionPlayhead < clip.snappedStart || auditionPlayhead >= clip.snappedEnd - 0.05 {
                    selectAndAuditionClip(clip, autoPlay: true)
                    return
                }
                activeAuditionEnd = clip.snappedEnd
            }
            auditionPlayer.play()
            isAuditionPlaying = true
        }
    }

    public func stopAuditionPlayback() {
        auditionPlayer.pause()
        isAuditionPlaying = false
    }

    public func loadCropPreviewsIfNeeded(for clip: ClipCandidate) {
        guard cropPreviewCache[clip.id] == nil else { return }
        let mid = Self.midpointTimestamp(for: clip)
        let url = primaryVideoURL
        let clipID = clip.id
        loadingCropPreviewClipID = clipID
        Task {
            let pair = await VisualCropPreviewService.shared.generatePreviewPair(
                for: url,
                at: mid,
                canvasWidth: 216,
                canvasHeight: 384
            )
            if let pair {
                self.cropPreviewCache[clipID] = pair
            }
            if self.loadingCropPreviewClipID == clipID {
                self.loadingCropPreviewClipID = nil
            }
        }
    }

    // MARK: - Brand Kit & Sidecar State

    public func reloadBrandKits(preferredSlug: String? = nil) {
        brandKits = brandKitStore.listKits(seedStarterIfEmpty: true)
        if let preferredSlug, !preferredSlug.isEmpty, brandKits.contains(where: { $0.slug == preferredSlug }) {
            selectedBrandKitSlug = preferredSlug
        } else if selectedBrandKitSlug.isEmpty || !brandKits.contains(where: { $0.slug == selectedBrandKitSlug }) {
            selectedBrandKitSlug = brandKits.first?.slug ?? ""
        }
    }

    public func loadExistingSidecarState() {
        if let loadedPlan = try? pipeline.loadClipPlan(in: projectDir) {
            plan = loadedPlan
            if let kitSlug = loadedPlan.brandKitID, brandKits.contains(where: { $0.slug == kitSlug }) {
                selectedBrandKitSlug = kitSlug
            }
            if let first = loadedPlan.clips.first {
                selectedClipID = first.id
                loadCropPreviewsIfNeeded(for: first)
            }
        }
        if let summary = try? pipeline.loadRenderSummary(in: projectDir) {
            renderSummary = summary
        }
        reloadProjectMemory()
    }

    public func reloadProjectMemory() {
        projectMemory = ProjectMemoryStore.load(in: projectDir)
        if let cb = projectMemory.cutBrief {
            targetClipCount = cb.targetClipCount
            minDurationSeconds = cb.minDuration
            maxDurationSeconds = cb.maxDuration
        }
    }

    public func saveProjectBrief(_ brief: String) {
        do {
            projectMemory = try ProjectMemoryStore.setBrief(brief, in: projectDir)
            statusText = "Saved project brief."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func addProjectNote(_ text: String) {
        do {
            projectMemory = try ProjectMemoryStore.appendNote(text: text, source: .user, in: projectDir)
            statusText = "Added project note."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func addProjectReferenceLink(url: String, title: String?) {
        do {
            projectMemory = try ProjectMemoryStore.addReferenceLink(url: url, title: title, in: projectDir)
            statusText = "Saved reference link."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func removeProjectReferenceLink(url: String) {
        do {
            projectMemory = try ProjectMemoryStore.removeReferenceLink(url: url, in: projectDir)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func saveCutBriefAndScore(_ brief: CutBrief) {
        do {
            projectMemory = try ProjectMemoryStore.setCutBrief(brief, in: projectDir)
            targetClipCount = brief.targetClipCount
            minDurationSeconds = brief.minDuration
            maxDurationSeconds = brief.maxDuration
            showingCutBriefForm = false
            cutBriefQuestions = []
            scoreMoments(skipBrief: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func skipCutBriefAndScore() {
        showingCutBriefForm = false
        cutBriefQuestions = []
        scoreMoments(skipBrief: true)
    }

    public func previewSelectedBrandKit() {
        guard let kit = selectedBrandKit else {
            errorMessage = "Select or create a Brand Kit first."
            return
        }
        do {
            let previewURL = try brandKitStore.writeOnePagePreview(for: kit)
            NSWorkspace.shared.open(previewURL)
            statusText = "Opened one-page Brand Preview for \(kit.name)."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func createNewBrandKit() {
        let trimmed = newKitName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Enter a Brand Kit name."
            return
        }
        let kit = BrandKit(
            slug: BrandKit.slugify(trimmed),
            name: trimmed,
            primaryColor: newKitPrimaryHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "#0D44E8" : newKitPrimaryHex,
            accentColor: newKitAccentHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "#FACC15" : newKitAccentHex,
            captionConfig: CatchCaptionConfig(
                enabled: true,
                style: "karaoke",
                position: "bottom",
                fontSize: 54,
                highlightColor: newKitAccentHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "#FACC15" : newKitAccentHex,
                maxWordsPerLine: 4
            ),
            cropMode: newKitCropMode,
            musicBedPath: newKitMusicPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : newKitMusicPath,
            musicGainDB: newKitMusicGainDB
        )
        do {
            let saved = try brandKitStore.saveKit(kit)
            reloadBrandKits(preferredSlug: saved.kit.slug)
            showingNewKitEditor = false
            newKitName = ""
            newKitMusicPath = ""
            statusText = "Saved Brand Kit '\(saved.kit.name)'."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func importBrandFolderFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Brand Folder"
        panel.message = "Select a folder containing your logos, fonts, stings, music, SFX, or brand guide."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        do {
            let scan = try BrandFolderImporter.scanFolder(at: folderURL)
            pendingFolderScan = scan
            showingFolderImportSheet = true
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func attachExternalTranscriptFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Attach Episode Transcript"
        panel.message = "Choose an existing .srt, .vtt, .txt, or Whisper .json transcript."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.plainText, .json]
        for ext in ["srt", "vtt"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isBusy = true
        errorMessage = nil
        statusText = "Importing transcript \(url.lastPathComponent)…"
        let engine = self.editEngine
        let takeURL = self.primaryVideoURL
        Task.detached(priority: .userInitiated) {
            do {
                let (state, _) = try engine.initEditProject(takeURL: takeURL)
                let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                let tx = try engine.transcribeTake(projectDir: dir, force: true, externalTranscriptPath: url.path)
                await MainActor.run {
                    self.isBusy = false
                    self.statusText = "Attached transcript: \(tx.transcript.words.count) timed words (\(tx.engineUsed))."
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func scoreMoments(skipBrief: Bool? = nil) {
        guard !isBusy else { return }

        // Interactive Cut Brief check when skipBrief is not explicitly forced
        if skipBrief == nil {
            let mem = ProjectMemoryStore.load(in: projectDir)
            projectMemory = mem
            if mem.cutBrief == nil {
                let state = try? editEngine.loadState(in: projectDir)
                let transcript = try? editEngine.loadTranscript(at: CatchEditEngine.sourceTranscriptURL(in: projectDir))
                let sourceDur = state?.sourceDuration ?? (transcript?.words.last?.end ?? 0)
                let questions = CutBriefQuestionGenerator.questions(
                    memory: mem,
                    transcript: transcript,
                    brandKit: selectedBrandKit,
                    sourceDuration: sourceDur
                )
                if !questions.isEmpty {
                    cutBriefQuestions = questions
                    suggestedCutBrief = CutBriefQuestionGenerator.suggestedCutBrief(
                        memory: mem,
                        transcript: transcript,
                        brandKit: selectedBrandKit,
                        sourceDuration: sourceDur
                    )
                    cutBriefTopicOptions = CutBriefQuestionGenerator.extractTopNGrams(from: transcript?.words ?? [], limit: 8)
                    showingCutBriefForm = true
                    statusText = "Review pre-filled Cut Brief defaults, then click Save & Score (or Skip)."
                    return
                }
            }
        }

        let effectiveSkipBrief = skipBrief ?? false
        isBusy = true
        progressValue = 0.2
        errorMessage = nil
        statusText = "Scoring episode transcript & waveform boundaries…"

        let engine = self.editEngine
        let pipe = self.pipeline
        let takeURL = self.primaryVideoURL
        let count: Int? = effectiveSkipBrief ? self.targetClipCount : nil
        let minDur: Double? = effectiveSkipBrief ? self.minDurationSeconds : nil
        let maxDur: Double? = effectiveSkipBrief ? self.maxDurationSeconds : nil
        let activeKit = self.selectedBrandKitSlug

        Task.detached(priority: .userInitiated) {
            do {
                let (state, _) = try engine.initEditProject(takeURL: takeURL)
                let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                var scored = try pipe.scoreMoments(
                    projectDir: dir,
                    targetCount: count,
                    minDuration: minDur,
                    maxDuration: maxDur,
                    skipBrief: effectiveSkipBrief
                )
                if !activeKit.isEmpty {
                    scored.brandKitID = activeKit
                    try pipe.saveClipPlan(scored, in: dir)
                }
                await MainActor.run {
                    self.plan = scored
                    self.reloadProjectMemory()
                    self.cropPreviewCache.removeAll()
                    self.isBusy = false
                    self.progressValue = 1.0
                    let excludedSuffix = (scored.excludedByBriefCount ?? 0) > 0 ? " (\(scored.excludedByBriefCount!) excluded by brief)" : ""
                    self.statusText = "Scored \(scored.clips.count) candidate clip(s)\(excludedSuffix). Click any clip to audition & pick crop."
                    if let first = scored.clips.first {
                        self.selectAndAuditionClip(first, autoPlay: false)
                    }
                }
            } catch ClipPipelineError.missingCutBrief(let questions) {
                await MainActor.run {
                    self.isBusy = false
                    self.cutBriefQuestions = questions
                    self.showingCutBriefForm = true
                    self.statusText = "Answer or skip the Cut Brief to continue scoring."
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func setAllApproved(_ approved: Bool) {
        guard var current = plan else { return }
        for idx in current.clips.indices {
            current.clips[idx].approved = approved
        }
        plan = current
        try? pipeline.saveClipPlan(current, in: projectDir)
    }

    public func updateClip(_ clip: ClipCandidate) {
        guard var current = plan,
              let idx = current.clips.firstIndex(where: { $0.id == clip.id }) else { return }
        current.clips[idx] = clip
        plan = current
        try? pipeline.saveClipPlan(current, in: projectDir)
    }

    public func renderApprovedClips() {
        guard !isBusy else { return }
        guard !selectedBrandKitSlug.isEmpty else {
            errorMessage = "Select or create a Brand Kit first ('No Brand, No Edit' safeguard)."
            return
        }
        stopAuditionPlayback()
        isBusy = true
        progressValue = 0.05
        errorMessage = nil
        statusText = "Starting 9:16 batch render…"

        let pipe = self.pipeline
        let dir = self.projectDir
        let kitSlug = self.selectedBrandKitSlug
        let quality = self.renderQuality
        let include16x9 = self.includeHorizontal
        let currentPlan = self.plan

        Task.detached(priority: .userInitiated) {
            do {
                if var p = currentPlan {
                    p.brandKitID = kitSlug
                    try pipe.saveClipPlan(p, in: dir)
                }
                let summary = try pipe.renderApprovedClips(
                    projectDir: dir,
                    brandKitID: kitSlug,
                    allowDefaultBrand: false,
                    quality: quality,
                    includeHorizontal: include16x9
                ) { msg, pct in
                    Task { @MainActor in
                        self.statusText = msg
                        self.progressValue = pct
                    }
                }
                await MainActor.run {
                    self.renderSummary = summary
                    self.isBusy = false
                    self.progressValue = 1.0
                    self.statusText = "Rendered \(summary.renderedCount) clip(s): \(summary.passedCount) passed QA, \(summary.blockedByQACount) blocked."
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func openClipInHyperFramesStudio(_ outcome: ClipRenderOutcome) {
        let clipDir = ClipPipelineEngine.clipProjectDirURL(
            in: projectDir,
            clipID: outcome.clipID,
            aspectRatio: outcome.aspectRatio
        )
        let engine = self.editEngine
        let title = "\(outcome.clipID) — \(outcome.title) (\(outcome.aspectRatio))"
        statusText = "Opening \(outcome.clipID) in HyperFrames Studio…"
        errorMessage = nil

        Task.detached(priority: .userInitiated) {
            do {
                let session = try engine.launchHyperFramesStudio(projectDir: clipDir)
                await MainActor.run {
                    self.statusText = "Opened \(outcome.clipID) in HyperFrames Studio (\(session.serverURL))."
                    HyperFramesStudioWindowController.shared.show(
                        title: title,
                        session: session,
                        engine: engine
                    )
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func exportTimelineXMLFromPanel() {
        guard let currentPlan = plan, currentPlan.clips.contains(where: \.approved) else {
            errorMessage = "Approve at least one clip before exporting Premiere/Resolve XML."
            return
        }
        let stem = BrandKit.slugify(primaryVideoURL.deletingPathExtension().lastPathComponent)
        let panel = NSSavePanel()
        panel.title = "Export Premiere Pro / DaVinci Resolve XML"
        panel.message = "Exports approved clips as FCP7 XMEML v4 referencing source media in place (no render required)."
        panel.allowedContentTypes = [.xml]
        panel.nameFieldStringValue = "\(stem)-selects.xml"
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        isBusy = true
        errorMessage = nil
        statusText = "Exporting Premiere/Resolve XMEML…"
        let pipe = self.pipeline
        let dir = self.projectDir
        let layout = self.xmlExportLayout
        let planToSave = currentPlan

        Task.detached(priority: .userInitiated) {
            do {
                try pipe.saveClipPlan(planToSave, in: dir)
                let written = try pipe.exportTimelineXML(
                    projectDir: dir,
                    destination: dest,
                    layout: layout
                )
                await MainActor.run {
                    self.isBusy = false
                    self.statusText = "Exported Premiere/Resolve XML (\(layout.displayName)): \(written.lastPathComponent)"
                    NSWorkspace.shared.activateFileViewerSelecting([written])
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func exportDeliverablesFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Export Podcast Clips Bundle"
        panel.message = "Choose a destination folder for 9:16 MP4s, SRT/VTT captions, Premiere edit lists, and QA stills."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        isBusy = true
        errorMessage = nil
        statusText = "Exporting deliverables bundle…"
        let pipe = self.pipeline
        let dir = self.projectDir

        Task.detached(priority: .userInitiated) {
            do {
                let bundle = try pipe.exportClipDeliverables(projectDir: dir, destinationDir: folder)
                await MainActor.run {
                    self.lastExportBundle = bundle
                    self.isBusy = false
                    self.statusText = "Exported \(bundle.exportedClipCount) clip(s) + SRT/VTT + Premiere edit list."
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bundle.premiereCSVPath)])
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Standalone Resizable Window Controller (Prevents Modal Sheet / NSSplitView Lockups)

public final class PodcastClipsWindowController: NSObject, NSWindowDelegate {
    public static let shared = PodcastClipsWindowController()
    private var windows: [String: NSWindow] = [:]

    public func show(
        primaryVideoURL: URL,
        editEngine: CatchEditEngine = CatchEditEngine(),
        brandKitStore: BrandKitStore = .shared,
        initialBrandKitSlug: String? = nil
    ) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let key = primaryVideoURL.standardizedFileURL.path
                if let existing = self.windows[key] {
                    if existing.isMiniaturized {
                        existing.deminiaturize(nil)
                    }
                    existing.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    return
                }

                let model = PodcastClipsSheetModel(
                    primaryVideoURL: primaryVideoURL,
                    editEngine: editEngine,
                    brandKitStore: brandKitStore,
                    initialBrandKitSlug: initialBrandKitSlug
                )
                let win = NSWindow(
                    contentRect: NSRect(x: 110, y: 80, width: 1120, height: 760),
                    styleMask: [.titled, .closable, .miniaturizable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                win.minSize = NSSize(width: 960, height: 640)
                win.title = "Podcast → 9:16 Clips Studio — \(primaryVideoURL.lastPathComponent)"
                win.toolbarStyle = .unified
                win.collectionBehavior.insert(.fullScreenPrimary)
                win.isReleasedWhenClosed = false
                win.delegate = self

                let rootView = PodcastClipsSheetView(model: model, onClose: { [weak win] in
                    win?.close()
                })
                win.contentViewController = NSHostingController(rootView: rootView)
                if !win.setFrameUsingName("CatchPodcastClipsWindow") {
                    win.center()
                }
                win.setFrameAutosaveName("CatchPodcastClipsWindow")

                self.windows[key] = win
                win.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    public func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        for (key, win) in windows where win === closing {
            windows.removeValue(forKey: key)
        }
    }
}

// MARK: - Split-Layout Visual Audition & Crop Curation View

public struct PodcastClipsSheetView: View {
    @ObservedObject var model: PodcastClipsSheetModel
    public var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var inspectedStillPath: String?

    public init(model: PodcastClipsSheetModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            brandKitBar
            if model.showingNewKitEditor {
                newKitInlineForm
            }
            ProjectMemoryNotesDisclosureView(
                memory: model.projectMemory,
                onSaveBrief: { model.saveProjectBrief($0) },
                onAddNote: { model.addProjectNote($0) },
                onAddLink: { url, title in model.addProjectReferenceLink(url: url, title: title) },
                onRemoveLink: { model.removeProjectReferenceLink(url: $0) }
            )
            scorerControlsBar
            if model.showingCutBriefForm {
                CutBriefFormView(
                    suggestedBrief: model.suggestedCutBrief,
                    topicOptions: model.cutBriefTopicOptions,
                    primaryActionTitle: "Save & Score",
                    showSkipButton: true,
                    onSave: { brief in model.saveCutBriefAndScore(brief) },
                    onSkip: { model.skipCutBriefAndScore() }
                )
            }

            HStack(alignment: .top, spacing: 12) {
                // Left Pane: Scored Candidate Clips
                clipCandidatesSection
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                // Right Pane: Inline Clip Audition Player + Visual 9:16 Crop Cards + Inline Hook Title
                clipAuditionInspectorPane
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 340, maxHeight: .infinity)

            if let summary = model.renderSummary, !summary.outcomes.isEmpty {
                renderedOutcomesSection(summary)
            }
            footerBar
        }
        .padding(18)
        .frame(minWidth: 960, minHeight: 640)
        .onDisappear {
            model.stopAuditionPlayback()
        }
        .sheet(isPresented: $model.showingFolderImportSheet) {
            if let scan = model.pendingFolderScan {
                BrandFolderImportSheetView(scan: scan, brandKitStore: model.brandKitStore) { savedKit in
                    model.reloadBrandKits(preferredSlug: savedKit.slug)
                    model.statusText = "Imported Brand Kit '\(savedKit.name)' from folder."
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { inspectedStillPath != nil },
            set: { if !$0 { inspectedStillPath = nil } }
        )) {
            if let path = inspectedStillPath, let img = NSImage(contentsOfFile: path) {
                VStack(spacing: 12) {
                    HStack {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.headline)
                        Spacer()
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                        .controlSize(.small)
                        Button("Close") { inspectedStillPath = nil }
                            .keyboardShortcut(.cancelAction)
                    }
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 460, maxHeight: 620)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .padding(18)
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Label("Podcast → 9:16 Branded Clips Studio", systemImage: "film.stack")
                    .font(.title3.weight(.semibold))
                Text(model.primaryVideoURL.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close") {
                model.stopAuditionPlayback()
                if let onClose {
                    onClose()
                } else {
                    dismiss()
                }
            }
            .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Brand Kit Bar

    private var brandKitBar: some View {
        HStack(spacing: 10) {
            if let kit = model.selectedBrandKit {
                HStack(spacing: 3) {
                    Circle().fill(Color(catchHex: kit.primaryColor)).frame(width: 11, height: 11)
                    Circle().fill(Color(catchHex: kit.accentColor)).frame(width: 11, height: 11)
                }
            }
            Text("Brand Kit")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("Brand Kit", selection: $model.selectedBrandKitSlug) {
                ForEach(model.brandKits) { kit in
                    Text("\(kit.name) (\(kit.cropModeDisplayLabel))").tag(kit.slug)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 260)

            Button("Preview Brand Kit") {
                model.previewSelectedBrandKit()
            }
            .controlSize(.small)
            .disabled(model.selectedBrandKit == nil)

            Button("Import Brand Folder…") {
                model.importBrandFolderFromPanel()
            }
            .controlSize(.small)

            Button(model.showingNewKitEditor ? "Cancel New Kit" : "New Kit…") {
                model.showingNewKitEditor.toggle()
            }
            .controlSize(.small)

            Spacer()

            if let kit = model.selectedBrandKit {
                Text("\(kit.datedRules.count) rule(s) · 9:16 safe zones active")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private var newKitInlineForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Create Brand Kit (saved to ~/Library/Application Support/Catch/BrandKits/)")
                .font(.caption.weight(.semibold))
            HStack(spacing: 8) {
                TextField("Brand / Show Name", text: $model.newKitName)
                    .textFieldStyle(.roundedBorder)
                TextField("Primary #Hex", text: $model.newKitPrimaryHex)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)
                TextField("Accent #Hex", text: $model.newKitAccentHex)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)
                Picker("Crop", selection: $model.newKitCropMode) {
                    Text("Zoom to Speaker").tag("zoom_to_speaker")
                    Text("Blur-Pad").tag("blur_pad")
                    Text("Center Fill").tag("center_fill")
                }
                .labelsHidden()
                .frame(width: 150)
            }
            HStack(spacing: 8) {
                TextField("Optional local music bed path (.wav / .mp3 / .m4a)", text: $model.newKitMusicPath)
                    .textFieldStyle(.roundedBorder)
                Text("Ducking: \(Int(model.newKitMusicGainDB)) dB")
                    .font(.caption)
                    .frame(width: 96)
                Slider(value: $model.newKitMusicGainDB, in: -30 ... -8, step: 1)
                    .frame(width: 100)
                Button("Save Kit") {
                    model.createNewBrandKit()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))
    }

    // MARK: - Moment Scorer Controls

    private var scorerControlsBar: some View {
        HStack(spacing: 10) {
            Stepper("Target clips: \(model.targetClipCount)", value: $model.targetClipCount, in: 1...12)
                .font(.caption)
            Text("Window: \(Int(model.minDurationSeconds))–\(Int(model.maxDurationSeconds))s")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Attach Transcript (Optional)…") {
                model.attachExternalTranscriptFromPanel()
            }
            .controlSize(.small)
            .help("Optional: attach an existing .srt, .vtt, .txt, or Whisper .json transcript. Otherwise Save & Score auto-transcribes from the video's audio.")
            .disabled(model.isBusy)

            Spacer()

            Button {
                model.scoreMoments()
            } label: {
                Label("Score Episode Moments", systemImage: "sparkles")
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .disabled(model.isBusy)
        }
    }

    // MARK: - Left Pane: Candidate Clips List

    private var clipCandidatesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Scored Moment Candidates (\(model.plan?.clips.count ?? 0))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let excluded = model.plan?.excludedByBriefCount, excluded > 0 {
                    Text("· \(excluded) excluded by brief")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Spacer()
                if let plan = model.plan, !plan.clips.isEmpty {
                    Button("Approve All") { model.setAllApproved(true) }
                        .controlSize(.mini)
                    Button("Deselect All") { model.setAllApproved(false) }
                        .controlSize(.mini)
                }
            }

            if let plan = model.plan, !plan.clips.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(plan.clips) { clip in
                            clipRow(clip, fps: plan.sourceFPS)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                VStack(spacing: 6) {
                    Text("No moments scored yet.")
                        .font(.callout.weight(.medium))
                    Text("Click \"Score Episode Moments\" to rank self-contained 20–65s clips with waveform-snapped boundaries.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
            }
        }
        .padding(.trailing, 8)
    }

    private func clipRow(_ clip: ClipCandidate, fps: Double) -> some View {
        let tcIn = ClipPipelineEngine.formatPremiereTimecode(clip.snappedStart, fps: fps)
        let tcOut = ClipPipelineEngine.formatPremiereTimecode(clip.snappedEnd, fps: fps)
        let isSelected = model.selectedClip?.id == clip.id

        return HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { clip.approved },
                set: { val in
                    var copy = clip
                    copy.approved = val
                    model.updateClip(copy)
                }
            ))
            .labelsHidden()
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(clip.id.uppercased())
                        .font(.caption2.monospaced().weight(.bold))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Text(clip.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(String(format: "%.0f", clip.score))
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    Spacer()
                    Text(String(format: "%.1fs", clip.durationSeconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text("Hook: \(clip.hookText)")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                let briefReasons = clip.reasons.filter { $0.hasPrefix("matches brief:") || $0.hasPrefix("matches tone:") }
                if !briefReasons.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(briefReasons.prefix(3), id: \.self) { reason in
                            Text(reason)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                .lineLimit(1)
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text("\(tcIn) → \(tcOut)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)

                    if clip.tightBoundaryWarning {
                        Button {
                            model.playBoundarySeam(for: clip, checkOutBoundary: false)
                        } label: {
                            Label("tight — Play Boundary (-2s)", systemImage: "waveform.path.ecg")
                                .font(.caption2.weight(.bold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.mini)
                        .help("Play 2 seconds before the snapped cut seam to verify clean audio")
                    }

                    Spacer()

                    Button {
                        model.selectAndAuditionClip(clip, autoPlay: true)
                    } label: {
                        Image(systemName: isSelected && model.isAuditionPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.callout)
                    }
                    .buttonStyle(.borderless)
                    .help("Audition snapped clip window")
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.13) : (clip.approved ? Color.accentColor.opacity(0.05) : Color.secondary.opacity(0.04)))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.18), lineWidth: isSelected ? 1.5 : 1)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            model.selectAndAuditionClip(clip, autoPlay: true)
        }
    }

    // MARK: - Right Pane: Inline Clip Audition Player + Side-by-Side 9:16 Visual Crop Cards + Editable Hook Title

    private var clipAuditionInspectorPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let clip = model.selectedClip {
                    let effectiveCrop = clip.cropMode ?? model.selectedBrandKit?.cropMode ?? "zoom_to_speaker"
                    let previews = model.cropPreviewCache[clip.id]

                    // 1. Inline Clip Audition Player
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Clip Audition · \(clip.id.uppercased())", systemImage: "play.rectangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(HyperFramesFrameMarker.formatTimecode(model.auditionPlayhead)) / \(HyperFramesFrameMarker.formatTimecode(clip.snappedEnd))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        CinemaAVPlayerView(player: model.auditionPlayer, showsControls: false)
                            .frame(height: 196)
                            .background(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onTapGesture { model.toggleAuditionPlayPause() }

                        // Snapped window progress bar
                        let clipDur = max(0.1, clip.snappedEnd - clip.snappedStart)
                        let pct = min(max(0, (model.auditionPlayhead - clip.snappedStart) / clipDur), 1)
                        ProgressView(value: pct)
                            .tint(.accentColor)

                        HStack(spacing: 8) {
                            Button {
                                model.toggleAuditionPlayPause()
                            } label: {
                                Label(model.isAuditionPlaying ? "Pause" : "Play Clip", systemImage: model.isAuditionPlaying ? "pause.fill" : "play.fill")
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)

                            Button {
                                model.playBoundarySeam(for: clip, checkOutBoundary: false)
                            } label: {
                                Label("Play Boundary (-2s)", systemImage: "gobackward")
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .tint(clip.tightBoundaryWarning ? .orange : nil)
                            .help("Audition 2 seconds leading into the clip's snapped In cut")

                            Button("Out Seam (-2s)") {
                                model.playBoundarySeam(for: clip, checkOutBoundary: true)
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .help("Audition the last 2 seconds leading through the clip's snapped Out cut")
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))

                    // 2. Inline Editable Hook Title & Hook Text
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Hook Title & Opening Line (editable)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        TextField("Clip / Hook Title", text: Binding(
                            get: { clip.title },
                            set: { newVal in
                                var copy = clip
                                copy.title = newVal
                                model.updateClip(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.weight(.semibold))

                        TextField("3-second Hook Card text", text: Binding(
                            get: { clip.hookText },
                            set: { newVal in
                                var copy = clip
                                copy.hookText = newVal
                                model.updateClip(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    }

                    // 3. Live Side-by-Side 9:16 Zoom vs Blur-Pad Midpoint Previews
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("9:16 Crop Preview (Midpoint \(HyperFramesFrameMarker.formatTimecode(PodcastClipsSheetModel.midpointTimestamp(for: clip))))", systemImage: "crop")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Click to select")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 10) {
                            clipCropCard(
                                clip: clip,
                                mode: "zoom_to_speaker",
                                title: "Zoom to Speaker",
                                selected: effectiveCrop == "zoom_to_speaker",
                                image: previews?.zoomToSpeakerImage
                            )
                            clipCropCard(
                                clip: clip,
                                mode: "blur_pad",
                                title: "Blur-Pad",
                                selected: effectiveCrop == "blur_pad",
                                image: previews?.blurPadImage
                            )
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "play.rectangle.on.rectangle")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("Select a scored clip candidate to audition its snapped window and compare 9:16 Zoom vs Blur-Pad crops.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .padding()
                }
            }
            .padding(.leading, 10)
        }
    }

    private func clipCropCard(
        clip: ClipCandidate,
        mode: String,
        title: String,
        selected: Bool,
        image: NSImage?
    ) -> some View {
        Button {
            var copy = clip
            copy.cropMode = mode
            model.updateClip(copy)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black)
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(9.0 / 16.0, contentMode: .fit)
                    } else if model.loadingCropPreviewClipID == clip.id {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: "person.crop.rectangle")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 158)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack(spacing: 4) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.caption2)
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Rendered Outcomes & Clickable QA Verification Stills

    private func renderedOutcomesSection(_ summary: ClipBatchRenderSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Rendered Clips & QA Verification Stills (\(summary.passedCount) passed · \(summary.blockedByQACount) blocked by QA)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(summary.outcomes, id: \.mp4Path) { outcome in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text("\(outcome.clipID) · \(outcome.aspectRatio)")
                                    .font(.caption.weight(.bold))
                                Spacer()
                                Text(outcome.blockedByQA ? "QA FAIL (BLOCKED)" : "QA \(outcome.qaVerdict)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(outcome.blockedByQA ? .red : .green)
                            }
                            Text("\(outcome.cropMode) · \(String(format: "%.1fs", outcome.durationSeconds ?? 0))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            if !outcome.cardStillPaths.isEmpty {
                                HStack(spacing: 4) {
                                    ForEach(outcome.cardStillPaths.prefix(3), id: \.self) { stillPath in
                                        if let img = NSImage(contentsOfFile: stillPath) {
                                            Button {
                                                inspectedStillPath = stillPath
                                            } label: {
                                                Image(nsImage: img)
                                                    .resizable()
                                                    .aspectRatio(contentMode: .fill)
                                                    .frame(width: 48, height: 64)
                                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                            }
                                            .buttonStyle(.plain)
                                            .help("Inspect QA verification still: \(URL(fileURLWithPath: stillPath).lastPathComponent)")
                                        }
                                    }
                                }
                            }

                            HStack(spacing: 6) {
                                Button("Open in Studio") {
                                    model.openClipInHyperFramesStudio(outcome)
                                }
                                .controlSize(.mini)
                                .buttonStyle(.borderedProminent)
                                Button("MP4") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: outcome.mp4Path)])
                                }
                                .controlSize(.mini)
                            }
                        }
                        .padding(8)
                        .frame(width: 248)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isBusy {
                HStack(spacing: 8) {
                    ProgressView(value: model.progressValue)
                        .frame(width: 180)
                    Text(model.statusText)
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                }
            } else if let err = model.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } else if !model.statusText.isEmpty {
                Text(model.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Picker("Quality", selection: $model.renderQuality) {
                    Text("Draft").tag("draft")
                    Text("Standard").tag("standard")
                    Text("High").tag("high")
                }
                .frame(width: 140)
                .controlSize(.small)

                Toggle("Also render 16:9", isOn: $model.includeHorizontal)
                    .font(.caption)

                Spacer()

                Picker("XML Layout", selection: $model.xmlExportLayout) {
                    ForEach(XMEMLLayout.allCases) { layout in
                        Text(layout.displayName).tag(layout)
                    }
                }
                .labelsHidden()
                .frame(width: 170)
                .controlSize(.small)

                Button("Export Premiere/Resolve XML…") {
                    model.exportTimelineXMLFromPanel()
                }
                .controlSize(.regular)
                .disabled(model.isBusy || (model.plan?.clips.filter(\.approved).isEmpty ?? true))
                .help("Export approved clips directly to FCP7 XML for Premiere Pro or DaVinci Resolve (no render required)")

                Button("Export Bundle (MP4 + SRT + Premiere List)…") {
                    model.exportDeliverablesFromPanel()
                }
                .controlSize(.regular)
                .disabled(model.isBusy || (model.renderSummary?.passedCount ?? 0) == 0)

                Button {
                    model.renderApprovedClips()
                } label: {
                    Label("Render Approved Clips", systemImage: "play.rectangle.on.rectangle")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(model.isBusy || (model.plan?.clips.filter(\.approved).isEmpty ?? true))
            }
        }
    }
}
