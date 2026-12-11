import AppKit
import Foundation

// MARK: - Cancellable Subprocess Executor

/// Process executor that tracks the currently running subprocess so a user clicking Cancel
/// terminates FFmpeg / HyperFrames / video-qa immediately without leaving orphan processes.
public final class CancellableProcessExecutor: EditCommandExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private var activeProcess: Process?
    private var cancelled = false

    public init() {}

    public func resetCancellation() {
        lock.lock()
        cancelled = false
        lock.unlock()
    }

    public func cancelActiveProcess() {
        lock.lock()
        cancelled = true
        let proc = activeProcess
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func execute(
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) -> RuntimeProbeOutput? {
        if isCancelled { return nil }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        lock.lock()
        if cancelled {
            lock.unlock()
            return nil
        }
        activeProcess = process
        lock.unlock()

        defer {
            lock.lock()
            if activeProcess === process { activeProcess = nil }
            lock.unlock()
        }

        do {
            try process.run()
        } catch {
            return nil
        }

        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 1.0)
            return nil
        }

        if isCancelled { return nil }

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        return RuntimeProbeOutput(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
            stderr: String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Executes a long-running CLI subprocess (e.g., `claude` or `codex`) while streaming stdout/stderr lines
    /// live to `onOutputLine` and supporting immediate termination via `cancelActiveProcess()`.
    public func executeStreaming(
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        timeoutSeconds: TimeInterval,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) -> RuntimeProbeOutput? {
        if isCancelled { return nil }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let outputLock = NSLock()
        var stdoutAll = Data()
        var stderrAll = Data()
        var stdoutLineBuf = Data()
        var stderrLineBuf = Data()

        func flushLines(from buffer: inout Data, prefix: String = "") {
            while let nlIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[..<nlIdx]
                buffer.removeSubrange(...nlIdx)
                let text = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    onOutputLine(prefix.isEmpty ? text : "\(prefix)\(text)")
                }
            }
        }

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            outputLock.lock()
            stdoutAll.append(chunk)
            stdoutLineBuf.append(chunk)
            flushLines(from: &stdoutLineBuf)
            outputLock.unlock()
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            outputLock.lock()
            stderrAll.append(chunk)
            stderrLineBuf.append(chunk)
            flushLines(from: &stderrLineBuf, prefix: "[stderr] ")
            outputLock.unlock()
        }

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        lock.lock()
        if cancelled {
            lock.unlock()
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        activeProcess = process
        lock.unlock()

        defer {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            lock.lock()
            if activeProcess === process { activeProcess = nil }
            lock.unlock()
        }

        do {
            try process.run()
        } catch {
            return nil
        }

        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 1.0)
            return nil
        }

        if isCancelled { return nil }

        // Drain any trailing bytes not terminated by newline
        let trailingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let trailingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        outputLock.lock()
        stdoutAll.append(trailingOut)
        stdoutLineBuf.append(trailingOut)
        if !stdoutLineBuf.isEmpty {
            let tail = String(decoding: stdoutLineBuf, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { onOutputLine(tail) }
        }
        stderrAll.append(trailingErr)
        stderrLineBuf.append(trailingErr)
        if !stderrLineBuf.isEmpty {
            let tail = String(decoding: stderrLineBuf, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { onOutputLine("[stderr] \(tail)") }
        }
        let finalOut = String(decoding: stdoutAll, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let finalErr = String(decoding: stderrAll, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        outputLock.unlock()

        return RuntimeProbeOutput(
            exitCode: process.terminationStatus,
            stdout: finalOut,
            stderr: finalErr
        )
    }
}

// MARK: - Presets, Version Selection & Job State

public enum HyperFramesQuickPreset: String, CaseIterable, Identifiable, Sendable {
    case tightenSilences = "tighten_silences"
    case polishScreenDemo = "polish_screen_demo"
    case burnKaraokeCaptions = "burn_karaoke_captions"
    case runQACheck = "run_qa_check"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tightenSilences: return "Tighten Silences"
        case .polishScreenDemo: return "Polish Screen Demo"
        case .burnKaraokeCaptions: return "Burn Karaoke Captions"
        case .runQACheck: return "Run QA Check"
        }
    }

    public var symbol: String {
        switch self {
        case .tightenSilences: return "scissors"
        case .polishScreenDemo: return "rectangle.inset.filled.and.person.filled"
        case .burnKaraokeCaptions: return "captions.bubble.fill"
        case .runQACheck: return "checkmark.shield.fill"
        }
    }

    public var subtitle: String {
        switch self {
        case .tightenSilences: return "Remove dead air & fillers via edl-tighten"
        case .polishScreenDemo: return "Gradient backdrop, rounded frame & screen/cam layout"
        case .burnKaraokeCaptions: return "Word-synced karaoke captions via HyperFrames"
        case .runQACheck: return "4-layer tools/video-qa check on active version"
        }
    }
}

public enum ReviewTakeVersionSelection: Hashable, Sendable {
    case rawTake
    case editedVersion(String)

    public var label: String {
        switch self {
        case .rawTake: return "Raw Take"
        case .editedVersion(let v): return "Edited \(v)"
        }
    }

    public var versionID: String? {
        switch self {
        case .rawTake: return nil
        case .editedVersion(let v): return v
        }
    }
}

public enum HyperFramesFrameActionKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case comment = "comment"
    case callout = "callout"
    case zoom = "zoom"
    case cutRange = "cut_range"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .comment: return "Comment / Note"
        case .callout: return "Add Callout"
        case .zoom: return "Add Zoom (1.35×)"
        case .cutRange: return "Cut Start–End"
        }
    }

    public var symbol: String {
        switch self {
        case .comment: return "text.bubble"
        case .callout: return "tag"
        case .zoom: return "plus.magnifyingglass"
        case .cutRange: return "scissors"
        }
    }

    public var placeholder: String {
        switch self {
        case .comment: return "Add revision note at this frame…"
        case .callout: return "Callout text at this frame…"
        case .zoom: return "Optional zoom note (defaults to 1.35× punch-in)…"
        case .cutRange: return "Optional reason for cutting Start–End…"
        }
    }
}

public struct HyperFramesFrameMarker: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timeSeconds: Double
    public let endSeconds: Double?
    public let frame: Int
    public let kind: HyperFramesFrameActionKind
    public let text: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        timeSeconds: Double,
        endSeconds: Double? = nil,
        frame: Int,
        kind: HyperFramesFrameActionKind,
        text: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.timeSeconds = timeSeconds
        self.endSeconds = endSeconds
        self.frame = frame
        self.kind = kind
        self.text = text
        self.createdAt = createdAt
    }

    public static func formatTimecode(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let mins = Int(clamped) / 60
        let secs = clamped - Double(mins * 60)
        return String(format: "%02d:%04.1f", mins, secs)
    }

    public var badgeLabel: String {
        let tc = Self.formatTimecode(timeSeconds)
        if let endSeconds, kind == .cutRange {
            return "\(tc)–\(Self.formatTimecode(endSeconds))"
        }
        return "\(tc) · f\(frame)"
    }
}

public enum HyperFramesJobState: Equatable, Sendable {
    case idle
    case running(title: String, step: String, progress: Double)
    case completed(String)
    case cancelled(String)
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

// MARK: - Review Take HyperFrames Edit Controller

@MainActor
public final class HyperFramesEditController: ObservableObject {
    public let bundle: RecordedTakeBundle
    public let engine: CatchEditEngine
    public let historyStore: HistoryStore
    public let runtime: VideoEditingRuntime
    internal let cancellableExecutor: CancellableProcessExecutor?

    @Published public private(set) var doctorReport: VideoEditingDoctorReport?
    @Published public private(set) var checkingDoctor = false
    @Published public private(set) var versions: [EditedTakeVersion] = []
    @Published public var selectedVersion: ReviewTakeVersionSelection = .rawTake
    @Published public var customInstructions: String = ""
    @Published public internal(set) var jobState: HyperFramesJobState = .idle
    @Published public internal(set) var jobLogs: [String] = []
    @Published public internal(set) var activeProjectDir: URL?
    @Published public internal(set) var lastReviewCanvasURL: URL?
    @Published public internal(set) var lastMCPPrompt: String?
    @Published public internal(set) var lastRawTakeQAResult: (verdict: String, reportPath: String)?
    @Published public internal(set) var frameMarkers: [HyperFramesFrameMarker] = []

    // Video Studio UX v2 State (Skill Lanes, Stage Stepper, Revision Ledger, Storyboard, Transcript & QA)
    @Published public var selectedSkillLane: SkillLaneID = .autoFullEdit
    @Published public var selectedBrandKitSlug: String = ""
    @Published public var referenceReelInput: String = ""
    @Published public var selectedCropMode: String = "zoom_to_speaker"
    @Published public var targetAspectRatio: String = "9:16"
    @Published public var preferredAgentCLI: VideoEditingToolID? = nil
    @Published public internal(set) var stageSnapshots: [StudioStageSnapshot] = StudioPipelineStageID.allCases.map {
        StudioStageSnapshot(stage: $0, status: .pending)
    }
    @Published public internal(set) var revisionLedger: RevisionLedgerDocument = RevisionLedgerDocument()
    @Published public internal(set) var projectState: CatchEditProjectState?
    @Published public internal(set) var edl: CatchEDLFile?
    @Published public internal(set) var sourceWords: [TranscriptWord] = []
    @Published public internal(set) var outputWords: [TranscriptWord] = []
    @Published public internal(set) var storyboardBeats: [StudioBeatItem] = []
    @Published public internal(set) var editorSummaryNotes: [StudioEditorSummaryNote] = []
    @Published public internal(set) var parsedQAReport: ParsedQAReport?
    @Published public internal(set) var brandKits: [BrandKit] = []
    @Published public internal(set) var projectMemory: ProjectMemory = ProjectMemory()
    @Published public internal(set) var approvedClipCountForXML: Int = 0
    @Published public var xmlExportLayout: XMEMLLayout = .both

    /// Invoked whenever a version switch or newly rendered version changes the playback URL.
    public var onSelectPlaybackURL: ((URL) -> Void)?

    internal var activeTask: Task<Void, Never>?
    internal var jobToken = UUID()

    public init(
        bundle: RecordedTakeBundle,
        runtime: VideoEditingRuntime = LocalMacVideoEditingRuntime.shared,
        historyStore: HistoryStore = .shared,
        engine: CatchEditEngine? = nil,
        executor: CancellableProcessExecutor? = nil
    ) {
        self.bundle = bundle
        self.runtime = runtime
        self.historyStore = historyStore
        if let engine {
            self.engine = engine
            self.cancellableExecutor = executor
        } else {
            let exec = executor ?? CancellableProcessExecutor()
            self.cancellableExecutor = exec
            self.engine = CatchEditEngine(runtime: runtime, executor: exec)
        }

        // Pre-fill custom editing instructions from .handoff.json v2 if present
        if let handoff = try? TakeHandoffStore.read(for: bundle.primaryVideoURL, verifyMediaStamp: false) {
            self.customInstructions = handoff.edit_notes
        }
        let defaultProjectDir = CatchEditEngine.defaultProjectDirectory(for: bundle.primaryVideoURL)
        if FileManager.default.fileExists(atPath: CatchEditEngine.stateFileURL(in: defaultProjectDir).path) {
            self.activeProjectDir = defaultProjectDir
        }
        reloadFrameMarkers()
        reloadVersions()
        refreshStudioWorkspaceState()
    }

    deinit {
        activeTask?.cancel()
        cancellableExecutor?.cancelActiveProcess()
        engine.stopAllReviewServers()
    }

    // MARK: - Active Version Helpers

    public var activeEditedVersion: EditedTakeVersion? {
        guard case .editedVersion(let versionID) = selectedVersion else { return nil }
        return versions.first { $0.version == versionID }
    }

    public var activeQAVerdict: String? {
        if let v = activeEditedVersion {
            return v.qaVerdict
        }
        return lastRawTakeQAResult?.verdict
    }

    public var activeQAReportPath: String? {
        if let v = activeEditedVersion {
            return v.qaReportPath
        }
        return lastRawTakeQAResult?.reportPath
    }

    public var activeReviewURLString: String? {
        if let remote = activeEditedVersion?.reviewURL, !remote.isEmpty {
            return remote
        }
        return lastReviewCanvasURL?.absoluteString
    }

    public func playbackURL(for selection: ReviewTakeVersionSelection, rawFallback: URL) -> URL {
        switch selection {
        case .rawTake:
            return rawFallback
        case .editedVersion(let versionID):
            if let match = versions.first(where: { $0.version == versionID }),
               FileManager.default.fileExists(atPath: match.renderedMP4Path) {
                return URL(fileURLWithPath: match.renderedMP4Path)
            }
            return rawFallback
        }
    }

    // MARK: - Runtime Doctor & Version Discovery

    public func refreshDoctor() {
        guard !checkingDoctor else { return }
        checkingDoctor = true
        let rt = runtime
        Task.detached(priority: .userInitiated) {
            let report = rt.diagnose()
            await MainActor.run { [weak self] in
                self?.doctorReport = report
                self?.checkingDoctor = false
            }
        }
    }

    public func reloadVersions() {
        let loaded = historyStore.editedVersions(forSourceTakePath: bundle.primaryVideoURL.path)
        versions = loaded
        if case .editedVersion(let versionID) = selectedVersion,
           !loaded.contains(where: { $0.version == versionID }) {
            selectedVersion = .rawTake
        }
    }

    public func selectVersion(_ selection: ReviewTakeVersionSelection, rawFallback: URL) {
        selectedVersion = selection
        let target = playbackURL(for: selection, rawFallback: rawFallback)
        onSelectPlaybackURL?(target)
        refreshParsedQAReport()
    }

    // MARK: - Cancel & Logging

    public func cancelCurrentJob() {
        guard jobState.isRunning else { return }
        jobToken = UUID()
        activeTask?.cancel()
        activeTask = nil
        cancellableExecutor?.cancelActiveProcess()
        appendLog("Cancellation requested — raw take remains untouched.")
        jobState = .cancelled("Edit cancelled. Raw take is unchanged.")
    }

    internal func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        jobLogs.append("[\(formatter.string(from: Date()))] \(message)")
        if jobLogs.count > 200 {
            jobLogs.removeFirst(jobLogs.count - 200)
        }
    }

    // MARK: - Quick Deterministic Presets (No LLM Required)

    public func startPreset(_ preset: HyperFramesQuickPreset) {
        guard !jobState.isRunning else { return }
        let token = UUID()
        jobToken = token
        cancellableExecutor?.resetCancellation()
        jobLogs.removeAll()
        jobState = .running(title: preset.title, step: "Initializing project…", progress: 0.1)
        appendLog("Starting preset: \(preset.title)")

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executePreset(preset, token: token)
        }
    }

    /// Awaits a preset directly (handy for deterministic tests).
    public func runPresetAndWait(_ preset: HyperFramesQuickPreset) async {
        startPreset(preset)
        await activeTask?.value
    }

    private func executePreset(_ preset: HyperFramesQuickPreset, token: UUID) async {
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        let hasScreen = self.bundle.screenVideoURL != nil
        let hasCamera = self.bundle.cameraVideoURL != nil
        let activeEdited = self.activeEditedVersion

        do {
            // Step 1: Ensure sidecar project exists
            try checkNotCancelled(token)
            updateProgress(token, title: preset.title, step: "Preparing .catch-edit sidecar…", progress: 0.15)
            let (state, created) = try await runBlocking {
                try engine.initEditProject(takeURL: primaryURL)
            }
            let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
            activeProjectDir = projectDir
            appendLog(created ? "Created sidecar project: \(projectDir.lastPathComponent)" : "Loaded sidecar project: \(projectDir.lastPathComponent)")

            try checkNotCancelled(token)

            switch preset {
            case .tightenSilences:
                updateProgress(token, title: preset.title, step: "Analyzing pauses & silences (edl-tighten)…", progress: 0.35)
                let tightenResult = try await runBlocking {
                    // Load existing captions sidecar into transcript if available so word gaps & fillers are tightened too
                    if !FileManager.default.fileExists(atPath: CatchEditEngine.sourceTranscriptURL(in: projectDir).path) {
                        _ = try? engine.transcribeTake(projectDir: projectDir, engine: "captions_sidecar")
                    }
                    return try engine.tightenPauses(
                        projectDir: projectDir,
                        maxPauseSeconds: 0.35,
                        keepPauseSeconds: 0.14,
                        removeFillers: true
                    )
                }
                appendLog("EDL updated: \(tightenResult.edl.cuts.count) cut(s), removed \(String(format: "%.2f", tightenResult.totalRemovedSeconds))s.")
                try checkNotCancelled(token)
                try await renderAndImportVersion(
                    projectDir: projectDir,
                    presetTitle: preset.title,
                    notes: "Preset: Tighten Silences (\(tightenResult.edl.cuts.count) cuts, -\(String(format: "%.2f", tightenResult.totalRemovedSeconds))s)",
                    token: token
                )

            case .polishScreenDemo:
                updateProgress(token, title: preset.title, step: "Applying Tella-style framing & layout…", progress: 0.35)
                let defaultLayout: String = (hasScreen && hasCamera) ? "screen_with_pip" : (hasCamera ? "camera_only" : "screen_only")
                let updated = try await runBlocking {
                    try engine.setLayoutAndFraming(
                        projectDir: projectDir,
                        background: CatchBackgroundStyle(type: "gradient", value: "#0F172A", gradient: ["#0F172A", "#1E3A8A"]),
                        padding: 44,
                        cornerRadius: 22,
                        shadow: true,
                        aspectRatio: "16:9",
                        defaultLayout: defaultLayout,
                        segments: nil
                    )
                }
                appendLog("Applied framing: \(updated.framing.aspectRatio), layout=\(updated.framing.defaultLayout), padding=\(Int(updated.framing.padding))px.")
                try checkNotCancelled(token)
                try await renderAndImportVersion(
                    projectDir: projectDir,
                    presetTitle: preset.title,
                    notes: "Preset: Polish Screen Demo (\(updated.framing.defaultLayout), \(updated.framing.aspectRatio))",
                    token: token
                )

            case .burnKaraokeCaptions:
                updateProgress(token, title: preset.title, step: "Transcribing word-level timestamps…", progress: 0.30)
                let txResult = try await runBlocking {
                    try engine.transcribeTake(projectDir: projectDir, engine: "auto")
                }
                appendLog("Transcript ready via \(txResult.engineUsed) (\(txResult.outputWords.count) words).")
                try checkNotCancelled(token)

                updateProgress(token, title: preset.title, step: "Configuring karaoke captions…", progress: 0.50)
                _ = try await runBlocking {
                    try engine.setCaptions(
                        projectDir: projectDir,
                        config: CatchCaptionConfig(
                            enabled: true,
                            style: "karaoke",
                            position: "bottom",
                            fontSize: 48,
                            highlightColor: "#FACC15",
                            maxWordsPerLine: 4
                        )
                    )
                }
                appendLog("Enabled karaoke captions in HyperFrames composition.")
                try checkNotCancelled(token)
                try await renderAndImportVersion(
                    projectDir: projectDir,
                    presetTitle: preset.title,
                    notes: "Preset: Burn Karaoke Captions (\(txResult.outputWords.count) words via \(txResult.engineUsed))",
                    token: token
                )

            case .runQACheck:
                updateProgress(token, title: preset.title, step: "Running 4-layer tools/video-qa…", progress: 0.45)
                let targetVersionID = activeEdited?.version
                let targetVideoPath = activeEdited?.renderedMP4Path ?? primaryURL.path
                let qaResult = try await runBlocking {
                    try engine.qaTake(
                        projectDir: projectDir,
                        version: targetVersionID ?? "raw",
                        videoPath: targetVideoPath,
                        skipSemantic: true,
                        skipFrames: true,
                        requireLayers: ["technical"]
                    )
                }
                try checkNotCancelled(token)
                appendLog("QA finished: \(qaResult.verdict) (exit \(qaResult.exitCode)) — \(URL(fileURLWithPath: qaResult.reportJSONPath).lastPathComponent)")

                if let activeEdited {
                    let updatedVersion = EditedTakeVersion(
                        id: activeEdited.id,
                        sourceTakePath: activeEdited.sourceTakePath,
                        version: activeEdited.version,
                        renderedMP4Path: activeEdited.renderedMP4Path,
                        projectDirPath: activeEdited.projectDirPath,
                        qaVerdict: qaResult.verdict,
                        qaReportPath: qaResult.reportJSONPath,
                        reviewURL: activeEdited.reviewURL,
                        notes: activeEdited.notes,
                        createdAt: activeEdited.createdAt
                    )
                    _ = historyStore.recordEditedVersion(updatedVersion, registerInHistory: false)
                    _ = try? engine.recordImportedVersion(
                        projectDir: projectDir,
                        version: TakeEditedVersionRecord(
                            version: activeEdited.version,
                            mp4: activeEdited.renderedMP4Path,
                            qa_verdict: qaResult.verdict,
                            qa_report: qaResult.reportJSONPath,
                            review_url: activeEdited.reviewURL,
                            notes: activeEdited.notes
                        )
                    )
                    reloadVersions()
                } else {
                    lastRawTakeQAResult = (qaResult.verdict, qaResult.reportJSONPath)
                }
                jobState = .completed("QA verdict: \(qaResult.verdict)")
            }
        } catch is CancellationError {
            if jobToken == token {
                jobState = .cancelled("Edit cancelled. Raw take is unchanged.")
            }
        } catch {
            if jobToken == token {
                appendLog("Error: \(error.localizedDescription)")
                jobState = .failed(error.localizedDescription)
            }
        }
    }

    private func renderAndImportVersion(
        projectDir: URL,
        presetTitle: String,
        notes: String,
        token: UUID
    ) async throws {
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL

        updateProgress(token, title: presetTitle, step: "Rendering with HyperFrames…", progress: 0.65)
        let renderResult = try await runBlocking {
            try engine.renderTake(projectDir: projectDir, version: nil, quality: "standard", dryRun: false)
        }
        try checkNotCancelled(token)
        appendLog("Rendered \(renderResult.version): \(URL(fileURLWithPath: renderResult.outputMP4Path).lastPathComponent)")

        // Best-effort offline technical QA if tools/video-qa is installed
        var qaVerdict: String? = nil
        var qaReportPath: String? = nil
        if runtime.resolve(.videoQA).isAvailable {
            updateProgress(token, title: presetTitle, step: "Running automated video-qa…", progress: 0.85)
            if let qa = try? await runBlocking({
                try engine.qaTake(
                    projectDir: projectDir,
                    version: renderResult.version,
                    videoPath: renderResult.outputMP4Path,
                    skipSemantic: true,
                    skipFrames: true,
                    requireLayers: ["technical"]
                )
            }) {
                qaVerdict = qa.verdict
                qaReportPath = qa.reportJSONPath
                appendLog("QA verdict for \(renderResult.version): \(qa.verdict)")
            }
        }

        try checkNotCancelled(token)
        updateProgress(token, title: presetTitle, step: "Registering version \(renderResult.version)…", progress: 0.95)

        let versionRecord = EditedTakeVersion(
            sourceTakePath: primaryURL.path,
            version: renderResult.version,
            renderedMP4Path: renderResult.outputMP4Path,
            projectDirPath: projectDir.path,
            qaVerdict: qaVerdict,
            qaReportPath: qaReportPath,
            reviewURL: nil,
            notes: notes
        )
        _ = historyStore.recordEditedVersion(versionRecord, registerInHistory: true)
        _ = try engine.recordImportedVersion(
            projectDir: projectDir,
            version: TakeEditedVersionRecord(
                version: renderResult.version,
                mp4: renderResult.outputMP4Path,
                qa_verdict: qaVerdict,
                qa_report: qaReportPath,
                notes: notes
            )
        )

        reloadVersions()
        selectVersion(.editedVersion(renderResult.version), rawFallback: primaryURL)
        refreshStudioWorkspaceState()
        appendLog("Switched playback to \(renderResult.version). Raw take untouched.")
        let verdictSuffix = qaVerdict.map { " · QA: \($0)" } ?? ""
        jobState = .completed("Created \(renderResult.version)\(verdictSuffix)")
    }

    // MARK: - Agent Edit Handoff Flow

    /// Prepares the take sidecar, saves custom instructions, optionally selects the take on LocalStudioBridge,
    /// copies a structured MCP prompt to the pasteboard, or runs a custom local agent edit command.
    public func startAgentEditHandoff(
        enableBridgeAndSelect: Bool = true,
        copyPromptToPasteboard: Bool = true,
        localAgentCommand: [String]? = nil
    ) {
        guard !jobState.isRunning else { return }
        let token = UUID()
        jobToken = token
        cancellableExecutor?.resetCancellation()
        jobLogs.removeAll()
        jobState = .running(title: "Agent Edit Handoff", step: "Initializing HyperFrames project…", progress: 0.15)
        appendLog("Preparing agent edit workflow for \(bundle.primaryVideoURL.lastPathComponent)")

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executeAgentHandoff(
                enableBridgeAndSelect: enableBridgeAndSelect,
                copyPromptToPasteboard: copyPromptToPasteboard,
                localAgentCommand: localAgentCommand,
                token: token
            )
        }
    }

    public func runAgentEditHandoffAndWait(
        enableBridgeAndSelect: Bool = false,
        copyPromptToPasteboard: Bool = false,
        localAgentCommand: [String]? = nil
    ) async {
        startAgentEditHandoff(
            enableBridgeAndSelect: enableBridgeAndSelect,
            copyPromptToPasteboard: copyPromptToPasteboard,
            localAgentCommand: localAgentCommand
        )
        await activeTask?.value
    }

    private func executeAgentHandoff(
        enableBridgeAndSelect: Bool,
        copyPromptToPasteboard: Bool,
        localAgentCommand: [String]?,
        token: UUID
    ) async {
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        let notes = self.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            try checkNotCancelled(token)
            let (state, _) = try await runBlocking {
                try engine.initEditProject(takeURL: primaryURL)
            }
            let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
            activeProjectDir = projectDir

            // Persist user's instructions into the sidecar so agents & MCP clients can read them directly
            let instructionsURL = projectDir.appendingPathComponent("agent-instructions.md")
            let instructionsBody = notes.isEmpty
                ? "Polish pacing, framing, and karaoke captions using HyperFrames and verify with tools/video-qa."
                : notes
            try instructionsBody.write(to: instructionsURL, atomically: true, encoding: .utf8)
            appendLog("Saved edit instructions to \(instructionsURL.lastPathComponent).")

            // Ensure .handoff.json exists with latest edit notes for MCP selection
            if (try? TakeHandoffStore.read(for: primaryURL, verifyMediaStamp: true)) == nil {
                let freshHandoff = try TakeHandoffStore.buildHandoff(
                    for: primaryURL,
                    bundle: bundle,
                    script: "",
                    editNotes: instructionsBody
                )
                try TakeHandoffStore.write(freshHandoff, for: primaryURL)
            }

            if enableBridgeAndSelect {
                updateProgress(token, title: "Agent Edit Handoff", step: "Selecting take in Local MCP Bridge…", progress: 0.45)
                if !LocalStudioBridge.shared.enabled {
                    LocalStudioBridge.shared.enable()
                }
                if LocalStudioBridge.shared.enabled {
                    try? await LocalStudioBridge.shared.selectTake(primaryURL)
                    appendLog("Take selected on Catch Local MCP Bridge.")
                }
            }

            let prompt = """
            Edit the selected Catch take using the catch-studio MCP tools:
            - Take: \(primaryURL.lastPathComponent)
            - Project sidecar: \(projectDir.path)
            - Instructions: \(instructionsBody)
            Workflow: call `selected_take` -> `init_edit_project` -> `transcribe_take` -> apply requested cuts/framing/zooms/callouts/captions/motion graphics -> `render_take` -> `qa_take` -> `import_edited_take`.
            """
            lastMCPPrompt = prompt
            if copyPromptToPasteboard {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                appendLog("Copied MCP agent editing prompt to clipboard.")
            }

            // Optional local CLI agent runner (when supplied)
            if let command = localAgentCommand, let executable = command.first {
                updateProgress(token, title: "Agent Edit Handoff", step: "Running local edit CLI…", progress: 0.65)
                let cliArgs = Array(command.dropFirst())
                let exec = self.cancellableExecutor ?? CancellableProcessExecutor()
                let env = runtime.subprocessEnvironment().merging([
                    "CATCH_TAKE_PATH": primaryURL.path,
                    "CATCH_PROJECT_DIR": projectDir.path,
                    "CATCH_INSTRUCTIONS_PATH": instructionsURL.path
                ]) { _, new in new }

                let output = await runBlockingNoThrow {
                    exec.execute(
                        executable: executable,
                        arguments: cliArgs,
                        workingDirectory: projectDir,
                        environment: env,
                        timeoutSeconds: 300
                    )
                }
                try checkNotCancelled(token)
                guard let output, output.exitCode == 0 else {
                    throw CatchEditError.commandFailed("Local agent command failed: \(output?.combinedOutput.prefix(400) ?? "cancelled or timed out")")
                }
                if !output.stdout.isEmpty {
                    appendLog(String(output.stdout.prefix(400)))
                }

                // Auto-detect and import any new render MP4 created in renders/
                let importedVersion = try autoImportLatestUnregisteredRender(in: projectDir, notes: instructionsBody)
                if let importedVersion {
                    reloadVersions()
                    selectVersion(.editedVersion(importedVersion.version), rawFallback: primaryURL)
                    appendLog("Imported and selected \(importedVersion.version).")
                    jobState = .completed("Agent edit complete — switched to \(importedVersion.version).")
                    return
                }
            }

            // Refresh versions in case an external MCP client already imported one
            reloadVersions()
            jobState = .completed(copyPromptToPasteboard
                ? "Project ready & MCP prompt copied. Paste into Claude Code, Codex or Gemini CLI to edit."
                : "Project ready for agent editing at \(projectDir.lastPathComponent).")
        } catch is CancellationError {
            if jobToken == token {
                jobState = .cancelled("Agent handoff cancelled. Raw take is unchanged.")
            }
        } catch {
            if jobToken == token {
                appendLog("Error: \(error.localizedDescription)")
                jobState = .failed(error.localizedDescription)
            }
        }
    }

    internal func autoImportLatestUnregisteredRender(in projectDir: URL, notes: String) throws -> EditedTakeVersion? {
        let rendersDir = CatchEditEngine.rendersDirURL(in: projectDir)
        let files = ((try? FileManager.default.contentsOfDirectory(at: rendersDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension.lowercased() == "mp4" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let knownPaths = Set(historyStore.editedVersions(forSourceTakePath: bundle.primaryVideoURL.path).map(\.renderedMP4Path))
        guard let newest = files.last(where: { !knownPaths.contains($0.standardizedFileURL.path) }) else {
            return nil
        }
        let versionID = newest.deletingPathExtension().lastPathComponent
        let record = EditedTakeVersion(
            sourceTakePath: bundle.primaryVideoURL.path,
            version: versionID,
            renderedMP4Path: newest.standardizedFileURL.path,
            projectDirPath: projectDir.path,
            notes: notes
        )
        let (saved, _) = historyStore.recordEditedVersion(record, registerInHistory: true)
        _ = try? engine.recordImportedVersion(
            projectDir: projectDir,
            version: TakeEditedVersionRecord(version: versionID, mp4: newest.standardizedFileURL.path, notes: notes)
        )
        return saved
    }

    // MARK: - Frame-Accurate Comments & HyperFrames Actions

    private var frameMarkersFileURL: URL {
        let dir = activeProjectDir ?? CatchEditEngine.defaultProjectDirectory(for: bundle.primaryVideoURL)
        return dir.appendingPathComponent("frame-markers.json")
    }

    public func reloadFrameMarkers() {
        let url = frameMarkersFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([HyperFramesFrameMarker].self, from: data) {
            frameMarkers = decoded.sorted { $0.timeSeconds < $1.timeSeconds }
        }
    }

    private func persistFrameMarkers() {
        let url = frameMarkersFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(frameMarkers) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func removeFrameMarker(_ id: UUID) {
        frameMarkers.removeAll { $0.id == id }
        persistFrameMarkers()
    }

    @discardableResult
    public func addFrameAction(
        kind: HyperFramesFrameActionKind,
        at timeSeconds: Double,
        endTime: Double? = nil,
        fps: Double = 30.0,
        text: String
    ) -> Task<HyperFramesFrameMarker?, Never> {
        let task = Task { @MainActor [weak self] () -> HyperFramesFrameMarker? in
            guard let self else { return nil }
            return await self.performAddFrameAction(
                kind: kind,
                at: timeSeconds,
                endTime: endTime,
                fps: fps,
                text: text
            )
        }
        return task
    }

    @discardableResult
    public func performAddFrameAction(
        kind: HyperFramesFrameActionKind,
        at timeSeconds: Double,
        endTime: Double? = nil,
        fps: Double = 30.0,
        text: String
    ) async -> HyperFramesFrameMarker? {
        let safeFPS = max(1.0, fps.isFinite ? fps : 30.0)
        let safeTime = max(0.0, timeSeconds.isFinite ? timeSeconds : 0.0)
        let frameIndex = Int((safeTime * safeFPS).rounded())
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)

        let effectiveText: String
        switch kind {
        case .comment:
            guard !trimmedText.isEmpty else {
                jobState = .failed("Enter a comment or note to attach at this frame.")
                return nil
            }
            effectiveText = trimmedText
        case .callout:
            effectiveText = trimmedText.isEmpty ? "Key moment" : trimmedText
        case .zoom:
            effectiveText = trimmedText.isEmpty ? "1.35× punch-in" : trimmedText
        case .cutRange:
            effectiveText = trimmedText.isEmpty ? "Cut range" : trimmedText
        }

        let markerEnd: Double?
        switch kind {
        case .comment:
            markerEnd = nil
        case .callout:
            markerEnd = safeTime + 2.5
        case .zoom:
            markerEnd = safeTime + 2.0
        case .cutRange:
            let resolvedEnd = endTime ?? (safeTime + 1.0)
            guard resolvedEnd > safeTime + 0.05 else {
                jobState = .failed("Set an End time after Start before cutting a range.")
                return nil
            }
            markerEnd = resolvedEnd
        }

        let marker = HyperFramesFrameMarker(
            timeSeconds: safeTime,
            endSeconds: markerEnd,
            frame: frameIndex,
            kind: kind,
            text: effectiveText
        )

        if kind == .comment {
            let line = "[\(marker.badgeLabel)] \(effectiveText)"
            if customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                customInstructions = line
            } else {
                customInstructions += "\n" + line
            }
            frameMarkers.append(marker)
            frameMarkers.sort { $0.timeSeconds < $1.timeSeconds }
            persistFrameMarkers()
            appendLog("Added frame comment: \(line)")
            jobState = .completed("Saved comment at \(marker.badgeLabel)")
            return marker
        }

        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        do {
            let projectDirPath: String = try await runBlocking {
                let (state, _) = try engine.initEditProject(takeURL: primaryURL)
                let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                let dur = max(state.sourceDuration, safeTime + 2.5)
                switch kind {
                case .comment:
                    break
                case .callout:
                    let endVal = min(dur, safeTime + 2.5)
                    _ = try engine.addCallout(
                        projectDir: projectDir,
                        callout: CatchCalloutOverlay(
                            start: safeTime,
                            end: max(safeTime + 0.25, endVal),
                            text: effectiveText
                        )
                    )
                case .zoom:
                    let endVal = min(dur, safeTime + 2.0)
                    _ = try engine.addZoom(
                        projectDir: projectDir,
                        zoom: CatchZoomEvent(
                            start: safeTime,
                            end: max(safeTime + 0.25, endVal),
                            targetX: 0.5,
                            targetY: 0.45,
                            scale: 1.35
                        )
                    )
                case .cutRange:
                    let cutEnd = markerEnd ?? (safeTime + 1.0)
                    _ = try engine.cutByTranscript(
                        projectDir: projectDir,
                        removeRanges: [(start: safeTime, end: cutEnd, reason: effectiveText)]
                    )
                }
                return projectDir.path
            }
            activeProjectDir = URL(fileURLWithPath: projectDirPath, isDirectory: true)
            frameMarkers.append(marker)
            frameMarkers.sort { $0.timeSeconds < $1.timeSeconds }
            persistFrameMarkers()
            appendLog("Applied \(kind.title) at \(marker.badgeLabel): \(effectiveText)")
            jobState = .completed("\(kind.title) added at \(marker.badgeLabel) — render via a preset or Agent to export.")
            return marker
        } catch {
            appendLog("Frame action failed: \(error.localizedDescription)")
            jobState = .failed(error.localizedDescription)
            return nil
        }
    }

    // MARK: - Open QA Report & Local Review Canvas

    public func openQAReport() {
        guard let path = activeQAReportPath else { return }
        let jsonURL = URL(fileURLWithPath: path)
        let mdURL = jsonURL.deletingPathExtension().appendingPathExtension("md")
        let target = FileManager.default.fileExists(atPath: mdURL.path) ? mdURL : jsonURL
        NSWorkspace.shared.open(target)
    }

    public func openReviewCanvas() {
        if let remoteStr = activeEditedVersion?.reviewURL,
           remoteStr.hasPrefix("https://"),
           let remoteURL = URL(string: remoteStr) {
            NSWorkspace.shared.open(remoteURL)
            return
        }
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        let versionID = activeEditedVersion?.version
        Task {
            do {
                let result = try await runBlocking {
                    let (state, _) = try engine.initEditProject(takeURL: primaryURL)
                    let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                    return try engine.prepareLocalReviewCanvas(projectDir: dir, version: versionID, port: 0, startServer: true)
                }
                if let urlString = result.url, let url = URL(string: urlString) {
                    lastReviewCanvasURL = url
                    appendLog("Opened local review canvas: \(urlString)")
                    NSWorkspace.shared.open(url)
                }
            } catch {
                appendLog("Could not open review canvas: \(error.localizedDescription)")
                jobState = .failed(error.localizedDescription)
            }
        }
    }

    public func openHyperFramesStudio(brandKitSlug: String? = nil) {
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        let selectedKit = brandKitSlug.flatMap { BrandKitStore.shared.loadKit(idOrSlug: $0) }
        jobState = .running(title: "HyperFrames Studio", step: "Starting local Studio timeline…", progress: 0.35)
        appendLog("Launching HyperFrames Studio for \(primaryURL.lastPathComponent)…")

        Task {
            do {
                let session = try await runBlocking { () -> CatchEditEngine.HyperFramesStudioSession in
                    let (state, _) = try engine.initEditProject(takeURL: primaryURL)
                    let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                    // Load existing captions sidecar into transcript.output.json if available so captions show in Studio
                    if !FileManager.default.fileExists(atPath: CatchEditEngine.sourceTranscriptURL(in: dir).path) {
                        _ = try? engine.transcribeTake(projectDir: dir, engine: "captions_sidecar")
                    }
                    if let kit = selectedKit, state.brandKitID == nil {
                        _ = try? engine.applyBrandKit(kit, projectDir: dir, aspectRatio: state.framing.aspectRatio, cropMode: kit.cropMode)
                    }
                    return try engine.launchHyperFramesStudio(projectDir: dir)
                }
                activeProjectDir = URL(fileURLWithPath: session.projectDirPath, isDirectory: true)
                appendLog("HyperFrames Studio running at \(session.studioURL)")
                jobState = .completed("HyperFrames Studio open (\(session.serverURL))")

                HyperFramesStudioWindowController.shared.show(
                    title: primaryURL.deletingPathExtension().lastPathComponent,
                    session: session,
                    engine: engine,
                    onRenderAndImport: { [weak self] in
                        self?.renderCurrentCompositionAndImport()
                    }
                )
            } catch {
                appendLog("Could not start HyperFrames Studio: \(error.localizedDescription)")
                jobState = .failed(error.localizedDescription)
            }
        }
    }

    public func renderCurrentCompositionAndImport() {
        guard !jobState.isRunning else { return }
        let token = UUID()
        jobToken = token
        cancellableExecutor?.resetCancellation()
        jobState = .running(title: "HyperFrames Studio", step: "Rendering edited composition…", progress: 0.25)

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (state, _) = try await runBlocking {
                    try self.engine.initEditProject(takeURL: self.bundle.primaryVideoURL)
                }
                let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                self.activeProjectDir = projectDir
                try await self.renderAndImportVersion(
                    projectDir: projectDir,
                    presetTitle: "HyperFrames Studio",
                    notes: "Rendered from HyperFrames Studio",
                    token: token
                )
            } catch is CancellationError {
                if self.jobToken == token {
                    self.jobState = .cancelled("Render cancelled. Raw take is unchanged.")
                }
            } catch {
                if self.jobToken == token {
                    self.appendLog("Studio render failed: \(error.localizedDescription)")
                    self.jobState = .failed(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Concurrency Helpers

    internal func checkNotCancelled(_ token: UUID) throws {
        if Task.isCancelled || jobToken != token || (cancellableExecutor?.isCancelled == true) {
            throw CancellationError()
        }
    }

    internal func updateProgress(_ token: UUID, title: String, step: String, progress: Double) {
        guard jobToken == token else { return }
        jobState = .running(title: title, step: step, progress: progress)
    }

    internal func runBlocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    internal func runBlockingNoThrow<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }
}
