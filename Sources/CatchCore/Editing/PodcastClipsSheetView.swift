import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class PodcastClipsSheetModel: ObservableObject {
    public let primaryVideoURL: URL
    public let editEngine: CatchEditEngine
    public let brandKitStore: BrandKitStore
    public let pipeline: ClipPipelineEngine

    @Published public var brandKits: [BrandKit] = []
    @Published public var selectedBrandKitSlug: String = ""
    @Published public var plan: EpisodeClipPlan?
    @Published public var renderSummary: ClipBatchRenderSummary?
    @Published public var targetClipCount: Int = 6
    @Published public var minDurationSeconds: Double = 20.0
    @Published public var maxDurationSeconds: Double = 65.0
    @Published public var renderQuality: String = "standard"
    @Published public var includeHorizontal: Bool = false

    @Published public var isBusy: Bool = false
    @Published public var progressValue: Double = 0.0
    @Published public var statusText: String = ""
    @Published public var errorMessage: String?
    @Published public var lastExportBundle: ClipDeliverablesBundle?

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
        reloadBrandKits(preferredSlug: initialBrandKitSlug)
        loadExistingSidecarState()
    }

    public var projectDir: URL {
        CatchEditEngine.defaultProjectDirectory(for: primaryVideoURL)
    }

    public var selectedBrandKit: BrandKit? {
        brandKits.first { $0.slug == selectedBrandKitSlug }
    }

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
        }
        if let summary = try? pipeline.loadRenderSummary(in: projectDir) {
            renderSummary = summary
        }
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

    public func scoreMoments() {
        guard !isBusy else { return }
        isBusy = true
        progressValue = 0.2
        errorMessage = nil
        statusText = "Scoring episode transcript & waveform boundaries…"

        let engine = self.editEngine
        let pipe = self.pipeline
        let takeURL = self.primaryVideoURL
        let count = self.targetClipCount
        let minDur = self.minDurationSeconds
        let maxDur = self.maxDurationSeconds
        let activeKit = self.selectedBrandKitSlug

        Task.detached(priority: .userInitiated) {
            do {
                let (state, _) = try engine.initEditProject(takeURL: takeURL)
                let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                var scored = try pipe.scoreMoments(
                    projectDir: dir,
                    targetCount: count,
                    minDuration: minDur,
                    maxDuration: maxDur
                )
                if !activeKit.isEmpty {
                    scored.brandKitID = activeKit
                    try pipe.saveClipPlan(scored, in: dir)
                }
                await MainActor.run {
                    self.plan = scored
                    self.isBusy = false
                    self.progressValue = 1.0
                    self.statusText = "Scored \(scored.clips.count) candidate clip(s). Review and approve before rendering."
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

public struct PodcastClipsSheetView: View {
    @ObservedObject var model: PodcastClipsSheetModel
    @Environment(\.dismiss) private var dismiss

    public init(model: PodcastClipsSheetModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            brandKitBar
            if model.showingNewKitEditor {
                newKitInlineForm
            }
            scorerControlsBar
            clipCandidatesSection
            if let summary = model.renderSummary, !summary.outcomes.isEmpty {
                renderedOutcomesSection(summary)
            }
            footerBar
        }
        .padding(18)
        .frame(minWidth: 820, minHeight: 620)
        .sheet(isPresented: $model.showingFolderImportSheet) {
            if let scan = model.pendingFolderScan {
                BrandFolderImportSheetView(scan: scan, brandKitStore: model.brandKitStore) { savedKit in
                    model.reloadBrandKits(preferredSlug: savedKit.slug)
                    model.statusText = "Imported Brand Kit '\(savedKit.name)' from folder."
                }
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Label("Podcast → 9:16 Branded Clips", systemImage: "film.stack")
                    .font(.title3.weight(.semibold))
                Text(model.primaryVideoURL.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Brand Kit Bar

    private var brandKitBar: some View {
        HStack(spacing: 10) {
            Text("Brand Kit")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("Brand Kit", selection: $model.selectedBrandKitSlug) {
                ForEach(model.brandKits) { kit in
                    Text("\(kit.name) (\(kit.cropMode))").tag(kit.slug)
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
            Button("Attach Transcript (.srt/.vtt/.txt/.json)…") {
                model.attachExternalTranscriptFromPanel()
            }
            .controlSize(.small)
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

    // MARK: - Candidate Clips List

    private var clipCandidatesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Scored Moment Candidates (\(model.plan?.clips.count ?? 0))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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
                .frame(minHeight: 190, maxHeight: 260)
            } else {
                VStack(spacing: 6) {
                    Text("No moments scored yet.")
                        .font(.callout.weight(.medium))
                    Text("Click \"Score Episode Moments\" to rank self-contained 20–65s clips with waveform-snapped boundaries.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
            }
        }
    }

    private func clipRow(_ clip: ClipCandidate, fps: Double) -> some View {
        let tcIn = ClipPipelineEngine.formatPremiereTimecode(clip.snappedStart, fps: fps)
        let tcOut = ClipPipelineEngine.formatPremiereTimecode(clip.snappedEnd, fps: fps)
        let effectiveCrop = clip.cropMode ?? model.selectedBrandKit?.cropMode ?? "zoom_to_speaker"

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
                        .foregroundStyle(.secondary)
                    Text(clip.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(String(format: "Score %.0f", clip.score))
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    if clip.tightBoundaryWarning {
                        Text("tight — check audio")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                    }
                    Spacer()
                    Text("\(tcIn) → \(tcOut) (\(String(format: "%.1fs", clip.durationSeconds)))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }

                Text("Hook: \(clip.hookText)")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    if !clip.reasons.isEmpty {
                        Text(clip.reasons.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Picker("Crop", selection: Binding(
                        get: { effectiveCrop },
                        set: { newCrop in
                            var copy = clip
                            copy.cropMode = newCrop
                            model.updateClip(copy)
                        }
                    )) {
                        Text("Zoom").tag("zoom_to_speaker")
                        Text("Blur-Pad").tag("blur_pad")
                        Text("Center").tag("center_fill")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                    .controlSize(.mini)
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(clip.approved ? Color.accentColor.opacity(0.06) : Color.secondary.opacity(0.05))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1))
        )
    }

    // MARK: - Rendered Outcomes & QA Stills

    private func renderedOutcomesSection(_ summary: ClipBatchRenderSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Rendered Clips (\(summary.passedCount) passed · \(summary.blockedByQACount) blocked by QA)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(summary.outcomes, id: \.mp4Path) { outcome in
                        VStack(alignment: .leading, spacing: 4) {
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
                                if let firstStill = outcome.cardStillPaths.first {
                                    Button("Stills (\(outcome.cardStillPaths.count))") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: firstStill)])
                                    }
                                    .controlSize(.mini)
                                }
                            }
                        }
                        .padding(8)
                        .frame(width: 240)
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
