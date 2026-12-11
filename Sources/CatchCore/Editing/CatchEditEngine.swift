import AVFoundation
import Foundation

public enum CatchEditError: LocalizedError, Equatable {
    case invalidTake(String)
    case projectNotInitialized(String)
    case invalidArguments(String)
    case nonDestructiveViolation(String)
    case missingRuntimeTool(String)
    case commandFailed(String)
    /// The selected audio source has no audio stream (e.g. video-only footage).
    case noAudioTrack(String)
    /// A transcriber ran successfully but heard only silence / non-speech markers.
    case noSpeechDetected(String)

    public var errorDescription: String? {
        switch self {
        case .noAudioTrack(let msg): return msg
        case .noSpeechDetected(let msg): return msg
        case .invalidTake(let msg): return msg
        case .projectNotInitialized(let msg): return msg
        case .invalidArguments(let msg): return msg
        case .nonDestructiveViolation(let msg): return msg
        case .missingRuntimeTool(let msg): return msg
        case .commandFailed(let msg): return msg
        }
    }
}

public protocol EditCommandExecutor: Sendable {
    func execute(
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) -> RuntimeProbeOutput?
}

public struct ProcessEditCommandExecutor: EditCommandExecutor {
    public init() {}

    public func execute(
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) -> RuntimeProbeOutput? {
        let prober = SystemRuntimeCommandProber(timeoutSeconds: timeoutSeconds)
        return prober.run(
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment
        )
    }
}

/// Manages versioned, non-destructive HyperFrames + `editor.py` sidecar projects for Catch takes.
public final class CatchEditEngine: @unchecked Sendable {
    public let runtime: VideoEditingRuntime
    private let executor: EditCommandExecutor
    private let lock = NSLock()
    private var activeReviewServers: [String: (process: Process, port: Int, url: String)] = [:]
    private var activeStudioProjectDirs: Set<String> = []

    public init(
        runtime: VideoEditingRuntime = LocalMacVideoEditingRuntime.shared,
        executor: EditCommandExecutor = ProcessEditCommandExecutor()
    ) {
        self.runtime = runtime
        self.executor = executor
    }

    deinit {
        stopAllReviewServers()
    }

    public func stopAllReviewServers() {
        lock.lock()
        let servers = activeReviewServers.values
        activeReviewServers.removeAll()
        lock.unlock()
        for entry in servers where entry.process.isRunning {
            entry.process.terminate()
        }
        stopAllHyperFramesStudios()
    }

    public func stopAllHyperFramesStudios() {
        lock.lock()
        let dirs = Array(activeStudioProjectDirs)
        activeStudioProjectDirs.removeAll()
        lock.unlock()
        for dir in dirs {
            stopHyperFramesStudio(compositionDir: URL(fileURLWithPath: dir, isDirectory: true))
        }
    }

    // MARK: - Path Conventions

    public static func takeBaseName(for primaryVideoURL: URL) -> String {
        let stem = primaryVideoURL.deletingPathExtension().lastPathComponent
        for suffix in ["-screen", "-camera", "-composite"] {
            if stem.hasSuffix(suffix) {
                return String(stem.dropLast(suffix.count))
            }
        }
        return stem
    }

    public static func defaultProjectDirectory(for primaryVideoURL: URL) -> URL {
        let base = takeBaseName(for: primaryVideoURL)
        return primaryVideoURL
            .deletingLastPathComponent()
            .appendingPathComponent("\(base).catch-edit", isDirectory: true)
            .standardizedFileURL
    }

    public static func stateFileURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("catch-edit-state.json")
    }

    public static func edlFileURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("edl.json")
    }

    public static func sourceTranscriptURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("transcript.source.json")
    }

    public static func outputTranscriptURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("transcript.output.json")
    }

    public static func compositionDirURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("composition", isDirectory: true)
    }

    public static func rendersDirURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("renders", isDirectory: true)
    }

    public static func qaDirURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("qa", isDirectory: true)
    }

    public static func reviewDirURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("review", isDirectory: true)
    }

    // MARK: - 1. init_edit_project

    public func initEditProject(
        takeURL: URL,
        lane: String = "hyperframes",
        fps: Double? = nil,
        width: Int? = nil,
        height: Int? = nil,
        name: String? = nil
    ) throws -> (state: CatchEditProjectState, created: Bool) {
        let stdTake = takeURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: stdTake.path) else {
            throw CatchEditError.invalidTake("Take file does not exist: \(stdTake.lastPathComponent)")
        }

        let projectDir = Self.defaultProjectDirectory(for: stdTake)
        let stateURL = Self.stateFileURL(in: projectDir)
        if FileManager.default.fileExists(atPath: stateURL.path),
           (try? loadState(in: projectDir)) != nil {
            // Existing projects keep their state, but a defaulted (non-override) frame rate is
            // repaired from verified source metadata so NTSC sources stop exporting as 30/FALSE.
            let repaired = try repairSourceFrameRateIfNeeded(projectDir: projectDir)
            return (repaired, false)
        }

        let fm = FileManager.default
        for sub in [projectDir, Self.compositionDirURL(in: projectDir), Self.rendersDirURL(in: projectDir), Self.qaDirURL(in: projectDir), Self.reviewDirURL(in: projectDir)] {
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        }

        let bundle = TakeReviewWindowController.discoverBundle(for: stdTake)
        let handoff = try? TakeHandoffStore.read(for: stdTake, verifyMediaStamp: false)

        let probed = probePrimaryVideo(at: stdTake)
        let resolvedWidth = max(2, ((width ?? handoff?.streams?.screen?.width ?? probed.width ?? 1920) / 2) * 2)
        let resolvedHeight = max(2, ((height ?? handoff?.streams?.screen?.height ?? probed.height ?? 1080) / 2) * 2)
        let detectedFPS = Self.detectSourceFrameRate(handoff: handoff, probedFPS: probed.fps)
        let resolvedFPS: Double
        let fpsSource: String
        if let override = fps, override.isFinite, override > 0 {
            resolvedFPS = Self.canonicalFrameRate(max(15.0, min(60.0, override)))
            fpsSource = "override"
        } else if let detectedFPS {
            resolvedFPS = detectedFPS
            fpsSource = "source"
        } else {
            resolvedFPS = 30.0
            fpsSource = "default"
        }
        let resolvedDuration = max(0.1, handoff?.timing?.duration_seconds ?? probed.duration ?? 10.0)
        let takeName = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? Self.takeBaseName(for: stdTake)

        let streams = CatchEditStreamPaths(
            primary: stdTake.path,
            composite: bundle.compositePreviewURL?.path,
            screen: bundle.screenVideoURL?.path ?? (bundle.cameraVideoURL == nil ? stdTake.path : nil),
            camera: bundle.cameraVideoURL?.path,
            mic: bundle.microphoneStemURL?.path,
            systemAudio: bundle.systemAudioStemURL?.path
        )

        let defaultLayout: String
        if streams.screen != nil && streams.camera != nil {
            defaultLayout = "screen_with_pip"
        } else if streams.camera != nil {
            defaultLayout = "camera_only"
        } else {
            defaultLayout = "screen_only"
        }

        var state = CatchEditProjectState(
            takeID: handoff?.take_id ?? UUID().uuidString,
            name: takeName,
            lane: lane,
            sourceTakePath: stdTake.path,
            projectDir: projectDir.path,
            fps: resolvedFPS,
            width: resolvedWidth,
            height: resolvedHeight,
            sourceDuration: resolvedDuration,
            streams: streams,
            framing: CatchFramingConfig(defaultLayout: defaultLayout)
        )
        state.fpsSource = fpsSource

        // Initialize durable `editor.py` project.json when Python + toolkit are available
        initializeEditorPyProject(projectDir: projectDir, name: takeName, streams: streams)

        let initialEDL = CatchEDLFile(fps: resolvedFPS, sourceDuration: resolvedDuration, cuts: [])
        try saveEDL(initialEDL, in: projectDir)
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: initialEDL, in: projectDir)

        try? TakeHandoffStore.linkEditProject(for: stdTake, projectDirName: projectDir.lastPathComponent)
        return (state, true)
    }

    /// Re-derives the source frame rate for projects whose `fps` was never explicitly requested
    /// (legacy defaulted 30 fps, or a stale source probe). Intentional overrides are never retimed.
    /// EDL cuts are stored in source seconds, so only the declared rate changes.
    @discardableResult
    public func repairSourceFrameRateIfNeeded(projectDir: URL) throws -> CatchEditProjectState {
        var state = try loadState(in: projectDir)
        guard state.fpsSource != "override" else { return state }
        let takeURL = URL(fileURLWithPath: state.sourceTakePath)
        let handoff = try? TakeHandoffStore.read(for: takeURL, verifyMediaStamp: false)
        let videoPath = state.streams.screen ?? state.streams.composite ?? state.streams.camera ?? state.streams.primary
        let probedFPS = probePrimaryVideo(at: URL(fileURLWithPath: videoPath)).fps
            ?? probePrimaryVideo(at: takeURL).fps
        guard let detected = Self.detectSourceFrameRate(handoff: handoff, probedFPS: probedFPS) else {
            return state
        }
        if Self.frameRatesEquivalent(state.fps, detected) && state.fpsSource == "source" {
            return state
        }
        state.fps = detected
        state.fpsSource = "source"
        state.updatedAt = Date()
        try saveState(state, in: projectDir)
        if let edl = try? loadOrCreateEDL(state: state, in: projectDir), !Self.frameRatesEquivalent(edl.fps, detected) {
            let repairedEDL = CatchEDLFile(fps: detected, sourceDuration: edl.source_duration, cuts: edl.cuts)
            try saveEDL(repairedEDL, in: projectDir)
        }
        return state
    }

    /// Maps near-NTSC rates (23.976 / 29.97 / 59.94, including 2-decimal handoff values) onto their
    /// exact rational value so every consumer (EDL, plan, CSV, XMEML) shares one timing basis.
    public static func canonicalFrameRate(_ raw: Double) -> Double {
        guard raw.isFinite, raw > 0 else { return 30.0 }
        let tb = XMEMLTimebase(fps: raw)
        if tb.ntsc { return tb.effectiveFPS }
        return (raw * 1000).rounded() / 1000
    }

    public static func frameRatesEquivalent(_ a: Double, _ b: Double) -> Bool {
        XMEMLTimebase(fps: a) == XMEMLTimebase(fps: b) && abs(a - b) < 0.01
    }

    static func detectSourceFrameRate(handoff: TakeHandoff?, probedFPS: Double?) -> Double? {
        let candidates: [Double?] = [
            handoff?.streams?.screen?.fps,
            handoff?.streams?.camera?.fps,
            probedFPS
        ]
        for case let raw? in candidates where raw.isFinite && raw >= 1 && raw <= 240 {
            return canonicalFrameRate(raw)
        }
        return nil
    }

    // MARK: - 2. transcribe_take

    public func transcribeTake(
        projectDir: URL,
        engine: String = "auto",
        language: String = "en",
        force: Bool = false,
        externalTranscriptPath: String? = nil
    ) throws -> (transcript: CatchTranscriptDocument, outputWords: [TranscriptWord], engineUsed: String) {
        let state = try loadState(in: projectDir)
        let sourceTranscriptPath = Self.sourceTranscriptURL(in: projectDir)

        let transcript: CatchTranscriptDocument
        if let rawExternal = externalTranscriptPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawExternal.isEmpty {
            let extURL = try ExternalMediaImporter.validateSafeFileURL(rawExternal)
            guard FileManager.default.fileExists(atPath: extURL.path) else {
                throw CatchEditError.invalidArguments("External transcript file not found: \(extURL.lastPathComponent)")
            }
            let audioSource = state.streams.mic ?? state.streams.screen ?? state.streams.camera ?? state.streams.primary
            transcript = try ExternalMediaImporter.parseTranscriptFile(
                at: extURL,
                durationSeconds: max(1.0, state.sourceDuration),
                sourceAudioPath: audioSource,
                language: language
            )
            try writeJSON(transcript, to: sourceTranscriptPath)
        } else if !force, let existing = try? loadTranscript(at: sourceTranscriptPath) {
            transcript = existing
        } else {
            let audioSource = state.streams.mic ?? state.streams.screen ?? state.streams.camera ?? state.streams.primary
            transcript = try generateSourceTranscript(
                projectDir: projectDir,
                audioSourcePath: audioSource,
                primaryTakeURL: URL(fileURLWithPath: state.sourceTakePath),
                requestedEngine: engine,
                language: language
            )
            try writeJSON(transcript, to: sourceTranscriptPath)
        }

        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        let outputWords = try remapTranscript(transcript: transcript, edl: edl, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)
        return (transcript, outputWords, transcript.engine)
    }

    // MARK: - 3. cut_by_transcript

    public func cutByTranscript(
        projectDir: URL,
        removeRanges: [(start: Double, end: Double, reason: String?)],
        removePhrases: [String] = [],
        removeWordIndices: [Int] = [],
        fps: Double? = nil
    ) throws -> (edl: CatchEDLFile, outputWordsCount: Int, remappedEvents: Int) {
        var state = try loadState(in: projectDir)
        let effectiveFPS = fps.map { max(1.0, $0) } ?? state.fps
        let edl = try loadOrCreateEDL(state: state, in: projectDir)

        var newCuts: [CatchEDLCut] = []
        for range in removeRanges {
            guard range.start.isFinite, range.end.isFinite, range.end > range.start, range.start >= 0 else {
                throw CatchEditError.invalidArguments("Cut range must satisfy 0 <= start < end.")
            }
            newCuts.append(CatchEDLCut(start: range.start, end: range.end, origin: "manual", reason: range.reason))
        }

        let sourceTranscript = try? loadTranscript(at: Self.sourceTranscriptURL(in: projectDir))
        if !removeWordIndices.isEmpty || !removePhrases.isEmpty {
            guard let words = sourceTranscript?.words, !words.isEmpty else {
                throw CatchEditError.invalidArguments("Transcript is required before cutting by phrases or word indices. Run transcribe_take first.")
            }
            for idx in removeWordIndices {
                guard idx >= 0, idx < words.count else {
                    throw CatchEditError.invalidArguments("Word index \(idx) out of range (0..<\(words.count)).")
                }
                let w = words[idx]
                if w.end > w.start {
                    newCuts.append(CatchEDLCut(start: w.start, end: w.end, origin: "manual", reason: "word:\(w.text)"))
                }
            }
            for phrase in removePhrases {
                let targetWords = Self.normalizeWords(phrase)
                guard !targetWords.isEmpty else { continue }
                let matched = Self.findPhraseRanges(wordsToMatch: targetWords, in: words)
                for (s, e) in matched {
                    newCuts.append(CatchEDLCut(start: s, end: e, origin: "retake", reason: "phrase:\(phrase)"))
                }
            }
        }

        guard !newCuts.isEmpty else {
            throw CatchEditError.invalidArguments("No valid cut ranges, word indices, or matching phrases were found.")
        }

        let updatedEDL = CatchEDLFile(
            fps: effectiveFPS,
            sourceDuration: max(state.sourceDuration, edl.source_duration),
            cuts: edl.cuts + newCuts
        )
        try saveEDL(updatedEDL, in: projectDir)

        var outputWordsCount = 0
        if let sourceTranscript {
            let remapped = try remapTranscript(transcript: sourceTranscript, edl: updatedEDL, in: projectDir)
            outputWordsCount = remapped.count
        }

        let remappedCount = remapDeclarativeEvents(state: &state, edl: updatedEDL)
        state.fps = effectiveFPS
        state.updatedAt = Date()
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: updatedEDL, in: projectDir)
        return (updatedEDL, outputWordsCount, remappedCount)
    }

    // MARK: - 4. tighten_pauses

    public func tightenPauses(
        projectDir: URL,
        maxPauseSeconds: Double = 0.35,
        keepPauseSeconds: Double = 0.14,
        noiseDB: Double = -38.0,
        removeFillers: Bool = true,
        fillerWords: [String] = ["um", "uh", "erm", "hmm"],
        fps: Double? = nil
    ) throws -> (edl: CatchEDLFile, addedCuts: Int, totalRemovedSeconds: Double, outputWordsCount: Int) {
        guard maxPauseSeconds > keepPauseSeconds, keepPauseSeconds >= 0.05 else {
            throw CatchEditError.invalidArguments("max_pause_seconds must exceed keep_pause_seconds (>= 0.05).")
        }
        var state = try loadState(in: projectDir)
        let effectiveFPS = fps.map { max(1.0, $0) } ?? state.fps
        let existingEDL = try loadOrCreateEDL(state: state, in: projectDir)
        let onsetMargin = 1.0 / effectiveFPS

        var detectedCuts: [CatchEDLCut] = []

        // 1. Detect hard silences via FFmpeg silencedetect when available
        let audioSource = state.streams.mic ?? state.streams.screen ?? state.streams.camera ?? state.streams.primary
        if let ffmpeg = runtime.resolve(.ffmpeg).path, runtime.resolve(.ffmpeg).isAvailable {
            let output = executor.execute(
                executable: ffmpeg,
                arguments: [
                    "-hide_banner", "-i", audioSource,
                    "-af", String(format: "silencedetect=noise=%.1fdB:d=%.2f", noiseDB, maxPauseSeconds),
                    "-f", "null", "-"
                ],
                workingDirectory: projectDir,
                environment: runtime.subprocessEnvironment(),
                timeoutSeconds: 30
            )
            if let text = output?.combinedOutput {
                for (silStart, silEnd) in Self.parseFFmpegSilenceDetect(text) {
                    let gap = silEnd - silStart
                    if gap > maxPauseSeconds {
                        let cutStart = silStart + keepPauseSeconds
                        let cutEnd = silEnd - onsetMargin
                        if cutEnd - cutStart >= (1.0 / effectiveFPS) {
                            detectedCuts.append(CatchEDLCut(start: cutStart, end: cutEnd, origin: "silence", reason: "ffmpeg_silence"))
                        }
                    }
                }
            }
        }

        // 2. Also inspect word-level transcript for long inter-word pauses & optional filler words
        let sourceTranscript = try? loadTranscript(at: Self.sourceTranscriptURL(in: projectDir))
        if let words = sourceTranscript?.words, !words.isEmpty {
            for i in 1..<words.count {
                let prev = words[i - 1]
                let curr = words[i]
                let gap = curr.start - prev.end
                if gap > maxPauseSeconds {
                    let cutStart = prev.end + keepPauseSeconds
                    let cutEnd = curr.start - onsetMargin
                    if cutEnd - cutStart >= (1.0 / effectiveFPS) {
                        detectedCuts.append(CatchEDLCut(start: cutStart, end: cutEnd, origin: "silence", reason: "transcript_pause"))
                    }
                }
            }
            if removeFillers {
                let fillerSet = Set(fillerWords.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) })
                for word in words {
                    let normalized = word.text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
                    if fillerSet.contains(normalized), word.end > word.start {
                        detectedCuts.append(CatchEDLCut(start: word.start, end: word.end, origin: "filler", reason: "filler:\(normalized)"))
                    }
                }
            }
        }

        let updatedEDL = CatchEDLFile(
            fps: effectiveFPS,
            sourceDuration: max(state.sourceDuration, existingEDL.source_duration),
            cuts: existingEDL.cuts + detectedCuts
        )
        try saveEDL(updatedEDL, in: projectDir)

        var outputWordsCount = 0
        if let sourceTranscript {
            let remapped = try remapTranscript(transcript: sourceTranscript, edl: updatedEDL, in: projectDir)
            outputWordsCount = remapped.count
        }
        _ = remapDeclarativeEvents(state: &state, edl: updatedEDL)
        state.fps = effectiveFPS
        state.updatedAt = Date()
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: updatedEDL, in: projectDir)

        let totalRemoved = updatedEDL.cuts.reduce(0.0) { $0 + ($1.end - $1.start) }
        return (updatedEDL, detectedCuts.count, (totalRemoved * 1000).rounded() / 1000, outputWordsCount)
    }

    // MARK: - 5. set_layout_and_framing

    public func setLayoutAndFraming(
        projectDir: URL,
        background: CatchBackgroundStyle? = nil,
        padding: Double? = nil,
        cornerRadius: Double? = nil,
        shadow: Bool? = nil,
        aspectRatio: String? = nil,
        defaultLayout: String? = nil,
        cropMode: String? = nil,
        segments: [CatchLayoutSegment]? = nil
    ) throws -> CatchEditProjectState {
        var state = try loadState(in: projectDir)
        if let aspectRatio {
            guard CatchFramingConfig.validAspectRatios.contains(aspectRatio) else {
                throw CatchEditError.invalidArguments("Unsupported aspect_ratio '\(aspectRatio)'. Use 16:9, 9:16, 1:1, or 4:5.")
            }
            state.framing.aspectRatio = aspectRatio
            let dims = Self.dimensions(forAspectRatio: aspectRatio)
            state.width = dims.width
            state.height = dims.height
        }
        if let defaultLayout {
            guard CatchFramingConfig.validLayouts.contains(defaultLayout) else {
                throw CatchEditError.invalidArguments("Unsupported default_layout '\(defaultLayout)'.")
            }
            state.framing.defaultLayout = defaultLayout
        }
        if let cropMode {
            guard CatchFramingConfig.validCropModes.contains(cropMode) else {
                throw CatchEditError.invalidArguments("Unsupported crop_mode '\(cropMode)'. Use zoom_to_speaker, blur_pad, or center_fill.")
            }
            state.framing.cropMode = cropMode
        }
        if let background { state.framing.background = background }
        if let padding {
            guard padding >= 0, padding <= 300 else {
                throw CatchEditError.invalidArguments("padding must be between 0 and 300.")
            }
            state.framing.padding = padding
        }
        if let cornerRadius {
            guard cornerRadius >= 0, cornerRadius <= 120 else {
                throw CatchEditError.invalidArguments("corner_radius must be between 0 and 120.")
            }
            state.framing.cornerRadius = cornerRadius
        }
        if let shadow { state.framing.shadow = shadow }

        if let segments {
            for seg in segments {
                guard CatchFramingConfig.validLayouts.contains(seg.layout) else {
                    throw CatchEditError.invalidArguments("Unsupported segment layout '\(seg.layout)'.")
                }
                guard seg.start >= 0, seg.end > seg.start else {
                    throw CatchEditError.invalidArguments("Layout segment must have 0 <= start < end.")
                }
            }
            state.layoutSegments = segments.sorted { $0.start < $1.start }
        }

        state.updatedAt = Date()
        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)
        return state
    }

    public func applyBrandKit(
        _ kit: BrandKit,
        projectDir: URL,
        aspectRatio: String? = nil,
        cropMode: String? = nil
    ) throws -> CatchEditProjectState {
        var state = try loadState(in: projectDir)
        let ratio = aspectRatio ?? kit.defaultAspectRatio
        guard CatchFramingConfig.validAspectRatios.contains(ratio) else {
            throw CatchEditError.invalidArguments("Unsupported aspect_ratio '\(ratio)'.")
        }
        let resolvedCrop = cropMode ?? kit.cropMode
        guard CatchFramingConfig.validCropModes.contains(resolvedCrop) else {
            throw CatchEditError.invalidArguments("Unsupported crop_mode '\(resolvedCrop)'.")
        }

        let dims = Self.dimensions(forAspectRatio: ratio)
        let safeZone = kit.safeZone(for: ratio)
        state.brandKitID = kit.slug
        state.width = dims.width
        state.height = dims.height
        state.framing.aspectRatio = ratio
        state.framing.cropMode = resolvedCrop
        state.framing.background = kit.background
        state.framing.padding = kit.padding
        state.framing.cornerRadius = kit.cornerRadius
        state.framing.shadow = kit.shadow
        state.captions = kit.captionConfig
        state.brandOverlay = CatchBrandOverlayConfig(
            primaryColor: kit.primaryColor,
            accentColor: kit.accentColor,
            textColor: kit.textColor,
            hookHeadlineFontSize: kit.hookHeadlineFontSize,
            logoPath: kit.logoPath,
            logoPosition: kit.logoPosition,
            fontFilePaths: kit.fontFilePaths.isEmpty ? nil : kit.fontFilePaths,
            safeZoneTop: safeZone.top,
            safeZoneBottom: safeZone.bottom,
            safeZoneLeft: safeZone.left,
            safeZoneRight: safeZone.right
        )
        state.updatedAt = Date()
        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)
        return state
    }

    // MARK: - 6. add_zoom

    public func addZoom(projectDir: URL, zoom: CatchZoomEvent) throws -> CatchEditProjectState {
        guard zoom.start >= 0, zoom.end > zoom.start else {
            throw CatchEditError.invalidArguments("Zoom must satisfy 0 <= start < end.")
        }
        guard zoom.targetX >= 0, zoom.targetX <= 1, zoom.targetY >= 0, zoom.targetY <= 1 else {
            throw CatchEditError.invalidArguments("target_x and target_y must be normalized between 0 and 1.")
        }
        guard zoom.scale >= 1.05, zoom.scale <= 4.0 else {
            throw CatchEditError.invalidArguments("Zoom scale must be between 1.05 and 4.0.")
        }
        var state = try loadState(in: projectDir)
        state.zooms.removeAll { $0.id == zoom.id }
        state.zooms.append(zoom)
        state.zooms.sort { $0.start < $1.start }
        state.updatedAt = Date()
        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)
        return state
    }

    // MARK: - 7. add_callout

    public func addCallout(projectDir: URL, callout: CatchCalloutOverlay) throws -> CatchEditProjectState {
        guard callout.start >= 0, callout.end > callout.start else {
            throw CatchEditError.invalidArguments("Callout must satisfy 0 <= start < end.")
        }
        guard !callout.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CatchEditError.invalidArguments("Callout text must not be empty.")
        }
        guard CatchCalloutOverlay.validStyles.contains(callout.style) else {
            throw CatchEditError.invalidArguments("Unsupported callout style '\(callout.style)'.")
        }
        guard callout.x >= 0, callout.x <= 1, callout.y >= 0, callout.y <= 1 else {
            throw CatchEditError.invalidArguments("Callout x and y must be normalized between 0 and 1.")
        }
        var state = try loadState(in: projectDir)
        state.callouts.removeAll { $0.id == callout.id }
        state.callouts.append(callout)
        state.callouts.sort { $0.start < $1.start }
        state.updatedAt = Date()
        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)
        return state
    }

    // MARK: - 8. set_captions

    public func setCaptions(projectDir: URL, config: CatchCaptionConfig) throws -> CatchEditProjectState {
        guard CatchCaptionConfig.validStyles.contains(config.style) else {
            throw CatchEditError.invalidArguments("Unsupported caption style '\(config.style)'.")
        }
        guard CatchCaptionConfig.validPositions.contains(config.position) else {
            throw CatchEditError.invalidArguments("Unsupported caption position '\(config.position)'.")
        }
        guard config.fontSize >= 12, config.fontSize <= 140 else {
            throw CatchEditError.invalidArguments("font_size must be between 12 and 140.")
        }
        guard config.maxWordsPerLine >= 1, config.maxWordsPerLine <= 16 else {
            throw CatchEditError.invalidArguments("max_words_per_line must be between 1 and 16.")
        }
        var state = try loadState(in: projectDir)
        state.captions = config
        state.updatedAt = Date()
        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)
        return state
    }

    // MARK: - 9. add_motion_graphics

    public func addMotionGraphics(projectDir: URL, scene: CatchMotionGraphicScene) throws -> CatchEditProjectState {
        guard scene.start >= 0, scene.end > scene.start else {
            throw CatchEditError.invalidArguments("Motion graphics scene must satisfy 0 <= start < end.")
        }
        guard CatchMotionGraphicScene.validTemplates.contains(scene.template) else {
            throw CatchEditError.invalidArguments("Unsupported motion graphics template '\(scene.template)'.")
        }
        if scene.template == "custom_html", (scene.html?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            throw CatchEditError.invalidArguments("custom_html motion graphics require non-empty html.")
        }
        var state = try loadState(in: projectDir)
        state.motionGraphics.removeAll { $0.id == scene.id }
        state.motionGraphics.append(scene)
        state.motionGraphics.sort { $0.start < $1.start }
        state.updatedAt = Date()
        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        try saveState(state, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)
        return state
    }

    // MARK: - 10. render_take

    public struct RenderResult: Sendable {
        public let version: String
        public let outputMP4Path: String
        public let compositionHTMLPath: String
        public let command: [String]
        public let dryRun: Bool
        public let durationSeconds: Double?
    }

    public func renderTake(
        projectDir: URL,
        version requestedVersion: String? = nil,
        quality: String = "standard",
        dryRun: Bool = false
    ) throws -> RenderResult {
        let validQualities: Set<String> = ["draft", "standard", "high"]
        guard validQualities.contains(quality) else {
            throw CatchEditError.invalidArguments("quality must be draft, standard, or high.")
        }
        let state = try loadState(in: projectDir)
        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)

        let version = try allocateRenderVersion(requested: requestedVersion, in: projectDir)
        let rendersDir = Self.rendersDirURL(in: projectDir)
        try FileManager.default.createDirectory(at: rendersDir, withIntermediateDirectories: true)
        let outputURL = rendersDir.appendingPathComponent("\(version).mp4").standardizedFileURL

        try assertNonDestructiveOutput(outputURL, against: state)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            throw CatchEditError.nonDestructiveViolation("Render version '\(version)' already exists. Choose a new version ID.")
        }

        let hf = runtime.resolve(.hyperframes)
        guard hf.isAvailable, let hfExec = hf.path else {
            throw CatchEditError.missingRuntimeTool("HyperFrames CLI (or Node.js 20+ with npx) is not installed. Run the Runtime Doctor in Catch Settings.")
        }

        let compDir = Self.compositionDirURL(in: projectDir)
        let htmlPath = compDir.appendingPathComponent("index.html").path
        var args = hf.commandArguments(appending: [
            "render",
            compDir.path,
            "--output", outputURL.path,
            "--quality", quality
        ])
        if quality == "draft" {
            args.append(contentsOf: ["--fps", String(Int(min(30, state.fps)))])
        }
        let fullCommand = [hfExec] + args

        if dryRun {
            return RenderResult(
                version: version,
                outputMP4Path: outputURL.path,
                compositionHTMLPath: htmlPath,
                command: fullCommand,
                dryRun: true,
                durationSeconds: edl.output_duration
            )
        }

        guard let proc = executor.execute(
            executable: hfExec,
            arguments: args,
            workingDirectory: projectDir,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 300
        ) else {
            throw CatchEditError.commandFailed("HyperFrames render timed out or failed to launch.")
        }
        guard proc.exitCode == 0, FileManager.default.fileExists(atPath: outputURL.path) else {
            let detail = proc.combinedOutput.prefix(600)
            throw CatchEditError.commandFailed("HyperFrames render exited \(proc.exitCode): \(detail)")
        }

        // Register render version in `editor.py` project.json when available
        registerRenderWithEditorPy(projectDir: projectDir, videoPath: outputURL.path, version: version)

        let probed = probePrimaryVideo(at: outputURL)
        return RenderResult(
            version: version,
            outputMP4Path: outputURL.path,
            compositionHTMLPath: htmlPath,
            command: fullCommand,
            dryRun: false,
            durationSeconds: probed.duration ?? edl.output_duration
        )
    }

    // MARK: - 11. qa_take

    public struct QAResult: @unchecked Sendable {
        public let version: String
        public let verdict: String
        public let exitCode: Int32
        public let reportJSONPath: String
        public let reportMarkdownPath: String
        public let inspectDirPath: String
        public let report: [String: Any]
    }

    public func qaTake(
        projectDir: URL,
        version requestedVersion: String? = nil,
        videoPath explicitVideoPath: String? = nil,
        skipSemantic: Bool = true,
        skipFrames: Bool = true,
        requireLayers: [String] = ["technical"]
    ) throws -> QAResult {
        let state = try loadState(in: projectDir)
        let resolvedVersion: String
        let targetVideo: URL
        if let explicitVideoPath, !explicitVideoPath.isEmpty {
            targetVideo = URL(fileURLWithPath: explicitVideoPath).standardizedFileURL
            resolvedVersion = requestedVersion ?? targetVideo.deletingPathExtension().lastPathComponent
        } else {
            let version = try resolveExistingRenderVersion(requested: requestedVersion, in: projectDir)
            resolvedVersion = version
            targetVideo = Self.rendersDirURL(in: projectDir).appendingPathComponent("\(version).mp4")
        }
        guard FileManager.default.fileExists(atPath: targetVideo.path) else {
            throw CatchEditError.invalidArguments("Rendered video not found for QA: \(targetVideo.lastPathComponent)")
        }

        let qaTool = runtime.resolve(.videoQA)
        guard qaTool.isAvailable, let qaDir = qaTool.path else {
            throw CatchEditError.missingRuntimeTool("tools/video-qa is not installed or missing node_modules. Run `npm --prefix Tools/video-editor-agent/tools/video-qa ci`.")
        }
        let node = runtime.resolve(.node)
        guard node.isAvailable, let nodePath = node.path else {
            throw CatchEditError.missingRuntimeTool("Node.js 20+ is required to run video-qa.")
        }

        let outDir = Self.qaDirURL(in: projectDir).appendingPathComponent(resolvedVersion, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let tsxBin = URL(fileURLWithPath: qaDir).appendingPathComponent("node_modules/.bin/tsx").path
        let qaCli = URL(fileURLWithPath: qaDir).appendingPathComponent("cli/qa-video.ts").path
        let executable: String
        var args: [String]
        if FileManager.default.isExecutableFile(atPath: tsxBin) {
            executable = tsxBin
            args = [qaCli]
        } else {
            executable = nodePath
            args = ["--import", "tsx", qaCli]
        }

        args.append(contentsOf: [
            "--lane", "hyperframes",
            "--video", targetVideo.path,
            "--source", state.sourceTakePath,
            "--out", outDir.path,
            "--json"
        ])
        let qaEdlPath = Self.compositionDirURL(in: projectDir).appendingPathComponent("qa-edl.json").path
        let rawEdlPath = Self.edlFileURL(in: projectDir).path
        if FileManager.default.fileExists(atPath: qaEdlPath) {
            args.append(contentsOf: ["--edl", qaEdlPath])
        } else if FileManager.default.fileExists(atPath: rawEdlPath) {
            args.append(contentsOf: ["--edl", rawEdlPath])
        }
        let placementPath = Self.compositionDirURL(in: projectDir).appendingPathComponent("manifest.json").path
        if FileManager.default.fileExists(atPath: placementPath) {
            args.append(contentsOf: ["--placement", placementPath])
        }
        let outputWordsPath = Self.outputTranscriptURL(in: projectDir).path
        if FileManager.default.fileExists(atPath: outputWordsPath) {
            args.append(contentsOf: ["--words", outputWordsPath, "--words-are-output"])
        }
        let qaSourceWordsPath = Self.compositionDirURL(in: projectDir).appendingPathComponent("qa-source-words.json").path
        if FileManager.default.fileExists(atPath: qaSourceWordsPath) {
            args.append(contentsOf: ["--source-words", qaSourceWordsPath])
        }
        if skipSemantic { args.append("--skip-semantic") }
        if skipFrames { args.append("--skip-frames") }
        if !requireLayers.isEmpty {
            args.append(contentsOf: ["--require-layers", requireLayers.joined(separator: ",")])
        }

        var env = runtime.subprocessEnvironment()
        env["INIT_CWD"] = projectDir.path

        guard let proc = executor.execute(
            executable: executable,
            arguments: args,
            workingDirectory: URL(fileURLWithPath: qaDir, isDirectory: true),
            environment: env,
            timeoutSeconds: 180
        ) else {
            throw CatchEditError.commandFailed("video-qa timed out or failed to launch.")
        }

        let reportJSONURL = outDir.appendingPathComponent("qa-report.json")
        let reportMDURL = outDir.appendingPathComponent("qa-report.md")
        let inspectDirURL = outDir.appendingPathComponent("inspect", isDirectory: true)

        var parsedReport: [String: Any] = [:]
        if let data = try? Data(contentsOf: reportJSONURL),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            parsedReport = obj
        } else if let data = proc.stdout.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            parsedReport = obj
            try? data.write(to: reportJSONURL, options: .atomic)
        }

        let verdict: String
        if let v = parsedReport["verdict"] as? String {
            verdict = v
        } else {
            switch proc.exitCode {
            case 0: verdict = "PASS"
            case 1: verdict = "PASS_WITH_WARNINGS"
            default: verdict = "FAIL"
            }
        }
        if parsedReport.isEmpty && proc.exitCode != 0 {
            throw CatchEditError.commandFailed("video-qa failed (exit \(proc.exitCode)): \(proc.combinedOutput.prefix(600))")
        }

        return QAResult(
            version: resolvedVersion,
            verdict: verdict,
            exitCode: proc.exitCode,
            reportJSONPath: reportJSONURL.path,
            reportMarkdownPath: reportMDURL.path,
            inspectDirPath: inspectDirURL.path,
            report: parsedReport
        )
    }

    // MARK: - 12. Local Review Canvas & here.now Handoff

    public struct ReviewCanvasResult: Sendable {
        public let reviewDirPath: String
        public let indexHTMLPath: String
        public let url: String?
        public let port: Int?
        public let mode: String
    }

    public func prepareLocalReviewCanvas(
        projectDir: URL,
        version: String? = nil,
        port: Int = 0,
        startServer: Bool = true
    ) throws -> ReviewCanvasResult {
        let state = try loadState(in: projectDir)
        let reviewDir = Self.reviewDirURL(in: projectDir)
        try FileManager.default.createDirectory(at: reviewDir, withIntermediateDirectories: true)

        // Copy or link target video into review/ for clean directory-confined serving
        let selectedVersion = version ?? state.versions.last?.version ?? "source"
        let targetVideoPath: String
        if let version, let match = state.versions.first(where: { $0.version == version }) {
            targetVideoPath = match.mp4
        } else if let latest = state.versions.last {
            targetVideoPath = latest.mp4
        } else {
            targetVideoPath = state.streams.composite ?? state.sourceTakePath
        }

        let targetURL = URL(fileURLWithPath: targetVideoPath)
        let reviewVideoName = "preview-\(selectedVersion).mp4"
        let reviewVideoURL = reviewDir.appendingPathComponent(reviewVideoName)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try? FileManager.default.removeItem(at: reviewVideoURL)
            try? FileManager.default.copyItem(at: targetURL, to: reviewVideoURL)
        }

        let manifestObj: [String: Any] = [
            "name": state.name,
            "take_id": state.takeID,
            "active_version": selectedVersion,
            "video": reviewVideoName,
            "versions": state.versions.map { v in
                [
                    "version": v.version,
                    "mp4": v.mp4,
                    "qa_verdict": v.qa_verdict ?? "UNKNOWN",
                    "review_url": v.review_url ?? ""
                ]
            }
        ]
        if let mData = try? JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted, .sortedKeys]) {
            try mData.write(to: reviewDir.appendingPathComponent("review-manifest.json"), options: .atomic)
        }

        let escapedName = Self.escapeHTML(state.name)
        let escapedVersion = Self.escapeHTML(selectedVersion)
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width,initial-scale=1" />
          <title>Catch Review — \(escapedName) (\(escapedVersion))</title>
          <style>
            body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #0b0f19; color: #f8fafc; display: flex; flex-direction: column; align-items: center; padding: 24px; }
            .card { max-width: 1040px; width: 100%; background: #111827; border: 1px solid #1f2937; border-radius: 14px; padding: 20px; }
            video { width: 100%; border-radius: 10px; background: #000; }
            .meta { display: flex; justify-content: space-between; align-items: center; margin-bottom: 12px; }
            .badge { background: #1d4ed8; color: #fff; font-size: 12px; font-weight: 600; padding: 4px 10px; border-radius: 999px; }
          </style>
        </head>
        <body>
          <div class="card">
            <div class="meta">
              <h2>\(escapedName)</h2>
              <span class="badge">\(escapedVersion)</span>
            </div>
            <video controls playsinline src="\(reviewVideoName)"></video>
          </div>
        </body>
        </html>
        """
        let indexURL = reviewDir.appendingPathComponent("index.html")
        try html.write(to: indexURL, atomically: true, encoding: .utf8)

        guard startServer else {
            return ReviewCanvasResult(
                reviewDirPath: reviewDir.path,
                indexHTMLPath: indexURL.path,
                url: nil,
                port: nil,
                mode: "local_canvas"
            )
        }

        // Reuse existing server if still running for this projectDir
        let key = reviewDir.path
        lock.lock()
        if let existing = activeReviewServers[key], existing.process.isRunning {
            lock.unlock()
            return ReviewCanvasResult(
                reviewDirPath: reviewDir.path,
                indexHTMLPath: indexURL.path,
                url: existing.url,
                port: existing.port,
                mode: "local_canvas"
            )
        }
        lock.unlock()

        let py = runtime.resolve(.python3)
        let toolkit = runtime.resolve(.toolkit)
        guard py.isAvailable, let pyPath = py.path, toolkit.isAvailable, let tkPath = toolkit.path else {
            throw CatchEditError.missingRuntimeTool("Python 3.10+ and Tools/video-editor-agent are required to launch serve-review.py.")
        }
        let serverScript = URL(fileURLWithPath: tkPath).appendingPathComponent("scripts/serve-review.py").path
        guard FileManager.default.fileExists(atPath: serverScript) else {
            throw CatchEditError.missingRuntimeTool("scripts/serve-review.py not found in toolkit.")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: pyPath)
        process.arguments = ["-u", serverScript, "--directory", reviewDir.path, "--port", String(max(0, min(65535, port)))]
        process.environment = runtime.subprocessEnvironment()
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        try process.run()

        // Non-blocking poll on stdout fd so we never block on serve_forever()
        var serverURL: String?
        let fd = outPipe.fileHandleForReading.fileDescriptor
        let deadline = Date().addingTimeInterval(4.0)
        var buffer = Data()
        var readBuf = [UInt8](repeating: 0, count: 512)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 100)
            if ready > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                let n = Darwin.read(fd, &readBuf, readBuf.count)
                if n > 0 {
                    buffer.append(contentsOf: readBuf.prefix(n))
                    if let text = String(data: buffer, encoding: .utf8),
                       let line = text.split(separator: "\n").first(where: { $0.contains("http://127.0.0.1:") }),
                       let range = line.range(of: "http://127.0.0.1:[0-9]+/", options: .regularExpression) {
                        serverURL = String(line[range])
                        break
                    }
                } else {
                    break
                }
            } else if ready < 0 && errno != EINTR {
                break
            } else if !process.isRunning {
                break
            }
        }

        guard let finalURL = serverURL,
              let parsedPort = URL(string: finalURL)?.port else {
            if process.isRunning { process.terminate() }
            throw CatchEditError.commandFailed("serve-review.py did not report a listening URL.")
        }

        lock.lock()
        activeReviewServers[key] = (process, parsedPort, finalURL)
        lock.unlock()

        return ReviewCanvasResult(
            reviewDirPath: reviewDir.path,
            indexHTMLPath: indexURL.path,
            url: finalURL,
            port: parsedPort,
            mode: "local_canvas"
        )
    }

    // MARK: - 12b. Embedded HyperFrames Studio (`hyperframes preview`)

    public struct HyperFramesStudioSession: Equatable, Sendable {
        public let projectDirPath: String
        public let compositionDirPath: String
        public let serverURL: String
        public let studioURL: String
        public let port: Int
        public let pid: Int?
    }

    /// Launches the real local HyperFrames Studio server (`hyperframes preview --background --no-open --json`)
    /// for a take's `.catch-edit/composition/` directory so Catch can embed it in a native Studio window
    /// or open it in the browser with full multi-track timeline, filmstrips, layers, inspector, and export.
    public func launchHyperFramesStudio(projectDir: URL) throws -> HyperFramesStudioSession {
        let state = try loadState(in: projectDir)
        let edl = try loadOrCreateEDL(state: state, in: projectDir)
        try regenerateComposition(state: state, edl: edl, in: projectDir)

        let hf = runtime.resolve(.hyperframes)
        guard hf.isAvailable, let hfExec = hf.path else {
            throw CatchEditError.missingRuntimeTool("HyperFrames CLI is not installed. Run Runtime Doctor in Catch Settings.")
        }

        let compDir = Self.compositionDirURL(in: projectDir)
        let args = hf.commandArguments(appending: [
            "preview",
            compDir.path,
            "--background",
            "--no-open",
            "--json"
        ])

        guard let proc = executor.execute(
            executable: hfExec,
            arguments: args,
            workingDirectory: compDir,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 30
        ) else {
            throw CatchEditError.commandFailed("HyperFrames Studio timed out or failed to start.")
        }
        guard proc.exitCode == 0 else {
            throw CatchEditError.commandFailed("HyperFrames Studio exited \(proc.exitCode): \(proc.combinedOutput.prefix(500))")
        }

        guard let session = Self.parseHyperFramesPreviewStartJSON(
            proc.stdout,
            projectDirPath: projectDir.path,
            compositionDirPath: compDir.path
        ) else {
            throw CatchEditError.commandFailed("Could not parse HyperFrames Studio URL from output: \(proc.stdout.prefix(400))")
        }

        lock.lock()
        activeStudioProjectDirs.insert(compDir.path)
        lock.unlock()
        return session
    }

    public func stopHyperFramesStudio(compositionDir: URL) {
        let hf = runtime.resolve(.hyperframes)
        guard hf.isAvailable, let hfExec = hf.path else { return }
        let args = hf.commandArguments(appending: ["preview", compositionDir.path, "--stop", "--json"])
        _ = executor.execute(
            executable: hfExec,
            arguments: args,
            workingDirectory: compositionDir,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 10
        )
        lock.lock()
        activeStudioProjectDirs.remove(compositionDir.path)
        lock.unlock()
    }

    public static func parseHyperFramesPreviewStartJSON(
        _ stdout: String,
        projectDirPath: String,
        compositionDirPath: String
    ) -> HyperFramesStudioSession? {
        // Find the JSON object line (ignoring any banner text if present)
        let candidateLines = stdout.split(separator: "\n").map(String.init).reversed()
        for line in candidateLines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"),
                  let data = trimmed.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = json["result"] as? [String: Any] else {
                continue
            }
            let serverURL = (result["serverUrl"] as? String) ?? (result["url"] as? String)
            let studioURL = (result["studioUrl"] as? String) ?? serverURL
            guard let finalServer = serverURL, let finalStudio = studioURL else { continue }
            let port = (result["port"] as? Int) ?? URL(string: finalServer)?.port ?? 3002
            let pid = result["pid"] as? Int
            return HyperFramesStudioSession(
                projectDirPath: projectDirPath,
                compositionDirPath: compositionDirPath,
                serverURL: finalServer,
                studioURL: finalStudio,
                port: port,
                pid: pid
            )
        }
        return nil
    }

    // MARK: - Non-Destructive Safety & Import

    public func assertNonDestructiveOutput(_ candidateURL: URL, against state: CatchEditProjectState) throws {
        let candidate = candidateURL.standardizedFileURL.path
        let protected = [
            state.sourceTakePath,
            state.streams.primary,
            state.streams.composite,
            state.streams.screen,
            state.streams.camera,
            state.streams.mic,
            state.streams.systemAudio
        ].compactMap { $0 }.map { URL(fileURLWithPath: $0).standardizedFileURL.path }

        if protected.contains(candidate) {
            throw CatchEditError.nonDestructiveViolation("Refusing to overwrite raw source recording: \(candidateURL.lastPathComponent)")
        }
    }

    public func recordImportedVersion(
        projectDir: URL,
        version: TakeEditedVersionRecord
    ) throws -> CatchEditProjectState {
        var state = try loadState(in: projectDir)
        let renderedURL = URL(fileURLWithPath: version.mp4).standardizedFileURL
        try assertNonDestructiveOutput(renderedURL, against: state)
        state.versions.removeAll { $0.version == version.version }
        state.versions.append(version)
        state.updatedAt = Date()
        try saveState(state, in: projectDir)
        try? TakeHandoffStore.linkEditProject(
            for: URL(fileURLWithPath: state.sourceTakePath),
            projectDirName: projectDir.lastPathComponent,
            versionRecord: version
        )
        return state
    }

    // MARK: - State & EDL I/O

    public func loadState(in projectDir: URL) throws -> CatchEditProjectState {
        let url = Self.stateFileURL(in: projectDir)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CatchEditError.projectNotInitialized("Edit project is not initialized at \(projectDir.lastPathComponent). Call init_edit_project first.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CatchEditProjectState.self, from: Data(contentsOf: url))
    }

    public func saveState(_ state: CatchEditProjectState, in projectDir: URL) throws {
        try writeJSON(state, to: Self.stateFileURL(in: projectDir))
    }

    public func loadOrCreateEDL(state: CatchEditProjectState, in projectDir: URL) throws -> CatchEDLFile {
        let url = Self.edlFileURL(in: projectDir)
        if FileManager.default.fileExists(atPath: url.path) {
            return try JSONDecoder().decode(CatchEDLFile.self, from: Data(contentsOf: url))
        }
        let edl = CatchEDLFile(fps: state.fps, sourceDuration: state.sourceDuration, cuts: [])
        try saveEDL(edl, in: projectDir)
        return edl
    }

    public func saveEDL(_ edl: CatchEDLFile, in projectDir: URL) throws {
        try writeJSON(edl, to: Self.edlFileURL(in: projectDir))
    }

    public func loadTranscript(at url: URL) throws -> CatchTranscriptDocument {
        try JSONDecoder().decode(CatchTranscriptDocument.self, from: Data(contentsOf: url))
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    // MARK: - Composition, Placement Manifest & Storyboard Generation

    public func regenerateComposition(
        state: CatchEditProjectState,
        edl: CatchEDLFile,
        in projectDir: URL
    ) throws {
        let compDir = Self.compositionDirURL(in: projectDir)
        try FileManager.default.createDirectory(at: compDir, withIntermediateDirectories: true)

        let duration = max(0.1, edl.output_duration > 0 ? edl.output_duration : state.sourceDuration)
        let outputWords = (try? JSONDecoder().decode([TranscriptWord].self, from: Data(contentsOf: Self.outputTranscriptURL(in: projectDir)))) ?? []

        // 1. hyperframes.json & meta.json (required for full HyperFrames Studio preview & autoProxy)
        let hfConfig: [String: Any] = [
            "$schema": "https://hyperframes.heygen.com/schema/hyperframes.json",
            "registry": "https://raw.githubusercontent.com/heygen-com/hyperframes/main/registry",
            "paths": [
                "blocks": "compositions",
                "components": "compositions/components",
                "assets": "assets"
            ],
            "media": [
                "autoProxy": true
            ]
        ]
        if let hfData = try? JSONSerialization.data(withJSONObject: hfConfig, options: [.prettyPrinted, .sortedKeys]) {
            try? hfData.write(to: compDir.appendingPathComponent("hyperframes.json"), options: .atomic)
        }
        let metaObj: [String: Any] = [
            "title": state.name,
            "width": state.width,
            "height": state.height,
            "fps": state.fps
        ]
        if let metaData = try? JSONSerialization.data(withJSONObject: metaObj, options: [.prettyPrinted, .sortedKeys]) {
            try? metaData.write(to: compDir.appendingPathComponent("meta.json"), options: .atomic)
        }

        // 1b. composition.json
        var streamDict: [String: Any] = ["primary": state.streams.primary]
        if let screen = state.streams.screen { streamDict["screen"] = screen }
        if let camera = state.streams.camera { streamDict["camera"] = camera }
        if let mic = state.streams.mic { streamDict["mic"] = mic }
        if let sys = state.streams.systemAudio { streamDict["system_audio"] = sys }

        let compConfig: [String: Any] = [
            "schemaVersion": 1,
            "id": state.takeID,
            "name": state.name,
            "width": state.width,
            "height": state.height,
            "fps": state.fps,
            "duration": duration,
            "streams": streamDict,
            "framing": [
                "background_type": state.framing.background.type,
                "background_value": state.framing.background.value,
                "padding": state.framing.padding,
                "corner_radius": state.framing.cornerRadius,
                "shadow": state.framing.shadow,
                "aspect_ratio": state.framing.aspectRatio,
                "default_layout": state.framing.defaultLayout,
                "crop_mode": state.framing.cropMode ?? "center_fill"
            ],
            "brand_kit_id": state.brandKitID ?? "",
            "layout_segments_count": state.layoutSegments.count,
            "zooms_count": state.zooms.count,
            "callouts_count": state.callouts.count,
            "captions_enabled": state.captions.enabled,
            "motion_graphics_count": state.motionGraphics.count
        ]
        if let compData = try? JSONSerialization.data(withJSONObject: compConfig, options: [.prettyPrinted, .sortedKeys]) {
            try compData.write(to: compDir.appendingPathComponent("composition.json"), options: .atomic)
        }

        // 2. manifest.json (HyperFrames placement manifest for tools/video-qa --lane hyperframes)
        var placements: [[String: Any]] = []
        for callout in state.callouts {
            placements.append([
                "id": callout.id,
                "label": callout.text,
                "start": callout.start,
                "end": callout.end,
                "dur": max(0.05, callout.end - callout.start),
                "kind": "graphic",
                "track": "callouts",
                "text": callout.text
            ])
        }
        for mg in state.motionGraphics {
            placements.append([
                "id": mg.id,
                "label": mg.title ?? mg.template,
                "start": mg.start,
                "end": mg.end,
                "dur": max(0.05, mg.end - mg.start),
                "kind": "card",
                "track": "motion_graphics",
                "text": [mg.title, mg.subtitle].compactMap { $0 }.joined(separator: " — ")
            ])
        }
        if state.captions.enabled && !outputWords.isEmpty {
            let captionLines = Self.groupCaptionLines(words: outputWords, maxWordsPerLine: state.captions.maxWordsPerLine)
            for (idx, line) in captionLines.enumerated() {
                placements.append([
                    "id": "caption-\(idx)",
                    "label": line.text,
                    "start": line.start,
                    "end": line.end,
                    "dur": max(0.05, line.end - line.start),
                    "kind": "caption",
                    "track": "captions",
                    "text": line.text
                ])
            }
        }
        let manifestData = try JSONSerialization.data(withJSONObject: placements, options: [.prettyPrinted, .sortedKeys])
        try manifestData.write(to: compDir.appendingPathComponent("manifest.json"), options: .atomic)

        // 3. storyboard.json (for tools/video-qa qa:storyboard)
        var storyboardElements: [[String: Any]] = []
        for callout in state.callouts {
            storyboardElements.append(["id": callout.id, "start": callout.start, "end": callout.end])
        }
        for mg in state.motionGraphics {
            storyboardElements.append(["id": mg.id, "start": mg.start, "end": mg.end])
        }
        let storyboard: [String: Any] = ["version": 1, "elements": storyboardElements]
        let sbData = try JSONSerialization.data(withJSONObject: storyboard, options: [.prettyPrinted, .sortedKeys])
        try sbData.write(to: compDir.appendingPathComponent("storyboard.json"), options: .atomic)

        // 3b. qa-edl.json (windows schema consumed by tools/video-qa --lane hyperframes)
        let keptWindows = Self.buildKeptWindows(from: edl, sourceDuration: max(state.sourceDuration, duration))
        let qaEdlWindows: [[String: Any]] = keptWindows.enumerated().map { idx, win in
            var dict: [String: Any] = [
                "id": "w\(idx)",
                "raw_start": win.rawStart,
                "raw_end": win.rawEnd,
                "master_start": win.masterStart,
                "master_end": win.masterEnd
            ]
            if let origin = win.origin {
                dict["origin"] = origin
            }
            return dict
        }
        let qaEdlObj: [String: Any] = [
            "fps": edl.fps > 0 ? edl.fps : state.fps,
            "windows": qaEdlWindows
        ]
        if let qaEdlData = try? JSONSerialization.data(withJSONObject: qaEdlObj, options: [.prettyPrinted, .sortedKeys]) {
            try qaEdlData.write(to: compDir.appendingPathComponent("qa-edl.json"), options: .atomic)
        }

        // 3b-ii. qa-source-words.json (flat array of source-time words for tools/video-qa Layer 2)
        if let sourceDoc = try? loadTranscript(at: Self.sourceTranscriptURL(in: projectDir)),
           !sourceDoc.words.isEmpty {
            try? writeJSON(sourceDoc.words, to: compDir.appendingPathComponent("qa-source-words.json"))
        }

        // 3c. Stage composition-local media (applying EDL cuts via FFmpeg when cuts exist)
        let stagedMedia = try stageCompositionMedia(
            state: state,
            edl: edl,
            windows: keptWindows,
            compDir: compDir
        )

        // 4. index.html (HyperFrames v0.10+ deterministic composition)
        let bgCSS: String
        if state.framing.background.type == "gradient", let stops = state.framing.background.gradient, stops.count >= 2 {
            bgCSS = "linear-gradient(135deg, \(stops.joined(separator: ", ")))"
        } else {
            bgCSS = state.framing.background.value
        }
        let shadowCSS = state.framing.shadow ? "0 24px 64px rgba(0,0,0,0.45)" : "none"
        let durStr = String(format: "%.3f", duration)

        var overlayHTML = ""
        for callout in state.callouts {
            let dur = max(0.05, callout.end - callout.start)
            let leftPct = String(format: "%.2f%%", callout.x * 100.0)
            let topPct = String(format: "%.2f%%", callout.y * 100.0)
            overlayHTML += """
              <div id="\(Self.escapeHTML(callout.id))" class="clip catch-callout style-\(Self.escapeHTML(callout.style))" data-start="\(callout.start)" data-duration="\(dur)" data-track-index="4" style="left:\(leftPct);top:\(topPct);--accent:\(Self.escapeHTML(callout.accentColor));">\(Self.escapeHTML(callout.text))</div>\n
            """
        }
        for mg in state.motionGraphics {
            let dur = max(0.05, mg.end - mg.start)
            let takeoverClass = mg.takeover ? " takeover" : ""
            let inner: String
            if mg.template == "custom_html", let rawHTML = mg.html {
                inner = rawHTML
            } else {
                let titleHTML = mg.title.map { "<h1>\(Self.escapeHTML($0))</h1>" } ?? ""
                let subHTML = mg.subtitle.map { "<p>\(Self.escapeHTML($0))</p>" } ?? ""
                inner = "\(titleHTML)\(subHTML)"
            }
            overlayHTML += """
              <section id="\(Self.escapeHTML(mg.id))" class="clip catch-mg template-\(Self.escapeHTML(mg.template))\(takeoverClass)" data-start="\(mg.start)" data-duration="\(dur)" data-track-index="6">\(inner)</section>\n
            """
        }

        let stateJSON = String(decoding: (try? JSONEncoder().encode(state)) ?? Data("{}".utf8), as: UTF8.self)
            .replacingOccurrences(of: "</script>", with: "<\\/script>")
        let wordsJSON = String(decoding: (try? JSONEncoder().encode(outputWords)) ?? Data("[]".utf8), as: UTF8.self)
            .replacingOccurrences(of: "</script>", with: "<\\/script>")

        let screenTag = stagedMedia.screenRel.map {
            "<video id=\"stream-screen\" data-track=\"screen\" src=\"\(Self.escapeHTML($0))\" muted playsinline data-start=\"0\" data-duration=\"\(durStr)\" data-track-index=\"1\"></video>"
        } ?? ""
        let cameraTag = stagedMedia.cameraRel.map {
            "<video id=\"stream-camera\" data-track=\"camera\" src=\"\(Self.escapeHTML($0))\" muted playsinline data-start=\"0\" data-duration=\"\(durStr)\" data-track-index=\"2\"></video>"
        } ?? ""
        let audioTag = stagedMedia.audioRel.map {
            "<audio id=\"stream-audio\" src=\"\(Self.escapeHTML($0))\" data-start=\"0\" data-duration=\"\(durStr)\" data-track-index=\"10\" data-volume=\"1\"></audio>"
        } ?? ""

        let effectiveCropMode = state.framing.cropMode ?? "center_fill"
        let backdropSourceRel = stagedMedia.screenRel ?? stagedMedia.cameraRel
        let backdropTag: String = (effectiveCropMode == "blur_pad" && backdropSourceRel != nil)
            ? "<video id=\"stream-backdrop\" data-track=\"backdrop\" src=\"\(Self.escapeHTML(backdropSourceRel!))\" muted playsinline data-start=\"0\" data-duration=\"\(durStr)\" data-track-index=\"0\"></video>"
            : ""

        // Stage optional Brand Kit logo watermark inside composition/media/
        var logoTag = ""
        if let rawLogoPath = state.brandOverlay?.logoPath,
           !rawLogoPath.isEmpty,
           FileManager.default.fileExists(atPath: rawLogoPath) {
            let logoSrc = URL(fileURLWithPath: rawLogoPath)
            let ext = logoSrc.pathExtension.isEmpty ? "png" : logoSrc.pathExtension
            let mediaDir = compDir.appendingPathComponent("media", isDirectory: true)
            try? FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
            let logoDest = mediaDir.appendingPathComponent("brand-logo.\(ext)")
            try? FileManager.default.removeItem(at: logoDest)
            if (try? FileManager.default.copyItem(at: logoSrc, to: logoDest)) != nil {
                let pos = state.brandOverlay?.logoPosition ?? "top_right"
                logoTag = "<img id=\"brand-logo\" class=\"brand-logo pos-\(Self.escapeHTML(pos))\" src=\"media/brand-logo.\(Self.escapeHTML(ext))\" alt=\"Brand Logo\" />"
            }
        }

        // Stage optional custom Brand Kit font files into composition/media/fonts/ and emit @font-face CSS
        var customFontCSS = ""
        if let fontPaths = state.brandOverlay?.fontFilePaths, !fontPaths.isEmpty {
            let fontsDir = compDir.appendingPathComponent("media/fonts", isDirectory: true)
            try? FileManager.default.createDirectory(at: fontsDir, withIntermediateDirectories: true)
            let primaryFamily = state.captions.fontFamily.split(separator: ",").first.map {
                String($0).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            } ?? "BrandCustomFont"
            let escapedFamily = primaryFamily.replacingOccurrences(of: "'", with: "\\'")
            var fontRules: [String] = []
            for path in fontPaths where FileManager.default.fileExists(atPath: path) {
                let src = URL(fileURLWithPath: path)
                let dst = fontsDir.appendingPathComponent(src.lastPathComponent)
                try? FileManager.default.removeItem(at: dst)
                if (try? FileManager.default.copyItem(at: src, to: dst)) != nil {
                    let ext = src.pathExtension.lowercased()
                    let fmt = ext == "otf" ? "opentype" : (ext == "woff2" ? "woff2" : (ext == "woff" ? "woff" : "truetype"))
                    let stemLower = src.deletingPathExtension().lastPathComponent.lowercased()
                    let weight: String
                    if stemLower.contains("black") || stemLower.contains("heavy") { weight = "900" }
                    else if stemLower.contains("extrabold") || stemLower.contains("ultrabold") { weight = "800" }
                    else if stemLower.contains("bold") { weight = "700" }
                    else if stemLower.contains("semibold") || stemLower.contains("demibold") { weight = "600" }
                    else if stemLower.contains("medium") { weight = "500" }
                    else if stemLower.contains("light") { weight = "300" }
                    else { weight = "400" }
                    let style = stemLower.contains("italic") ? "italic" : "normal"
                    let relPath = "media/fonts/\(src.lastPathComponent)"
                    fontRules.append("@font-face { font-family: '\(escapedFamily)'; src: url('\(Self.escapeHTML(relPath))') format('\(fmt)'); font-weight: \(weight); font-style: \(style); font-display: swap; }")
                }
            }
            customFontCSS = fontRules.joined(separator: "\n            ")
        }

        let safeTopPct = Int(((state.brandOverlay?.safeZoneTop ?? (state.framing.aspectRatio == "9:16" ? 0.14 : 0.06)) * 100.0).rounded())
        let safeBottomPct = Int(((state.brandOverlay?.safeZoneBottom ?? (state.framing.aspectRatio == "9:16" ? 0.26 : 0.07)) * 100.0).rounded())
        let safeSidePct = Int(((state.brandOverlay?.safeZoneLeft ?? 0.06) * 100.0).rounded())
        let captionBottomCSS: String
        switch state.captions.position {
        case "top":
            captionBottomCSS = "top: \(max(7, safeTopPct + 2))%;"
        case "center":
            captionBottomCSS = "top: 50%; transform: translateY(-50%);"
        default:
            captionBottomCSS = state.framing.aspectRatio == "9:16"
                ? "bottom: \(max(12, safeBottomPct + 2))%;"
                : "bottom: 7%;"
        }
        let brandPrimary = Self.escapeHTML(state.brandOverlay?.primaryColor ?? "#0D44E8")
        let brandText = Self.escapeHTML(state.brandOverlay?.textColor ?? "#FFFFFF")
        let hookFontSize = Int((state.brandOverlay?.hookHeadlineFontSize ?? 56).rounded())

        let compID = Self.escapeHTML(state.takeID)
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <title>\(Self.escapeHTML(state.name))</title>
          <style>
            \(customFontCSS)
            * { box-sizing: border-box; }
            html, body { margin: 0; padding: 0; width: \(state.width)px; height: \(state.height)px; overflow: hidden; background: \(bgCSS); font-family: \(state.captions.fontFamily); -webkit-font-smoothing: antialiased; }
            #stage { position: relative; width: \(state.width)px; height: \(state.height)px; padding: \(state.framing.padding)px; display: flex; align-items: center; justify-content: center; overflow: hidden; }
            .media-frame { position: relative; width: 100%; height: 100%; border-radius: \(state.framing.cornerRadius)px; overflow: hidden; box-shadow: \(shadowCSS); background: #05070c; }
            .media-zoom-layer { position: relative; width: 100%; height: 100%; transform-origin: 50% 50%; will-change: transform; }
            video { width: 100%; height: 100%; object-fit: cover; display: block; }
            #stream-backdrop { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; filter: blur(26px) brightness(0.55) saturate(1.15); transform: scale(1.12); z-index: 0; }
            #stream-screen { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; z-index: 2; }
            #stream-camera { position: absolute; right: 28px; bottom: 28px; width: 22%; height: auto; aspect-ratio: 16 / 9; border-radius: 18px; border: 3px solid rgba(255,255,255,0.32); box-shadow: 0 12px 32px rgba(0,0,0,0.45); object-fit: cover; z-index: 3; }
            #stage[data-crop-mode="zoom_to_speaker"] #stream-screen,
            #stage[data-crop-mode="zoom_to_speaker"][data-layout="camera_only"] #stream-camera { object-fit: cover; object-position: 50% 35%; transform: scale(1.06); }
            #stage[data-crop-mode="blur_pad"] #stream-screen,
            #stage[data-crop-mode="blur_pad"][data-layout="camera_only"] #stream-camera { object-fit: contain; width: 100%; height: 100%; background: transparent; filter: drop-shadow(0 20px 44px rgba(0,0,0,0.6)); }
            #stage[data-crop-mode="center_fill"] #stream-screen { object-fit: cover; object-position: 50% 50%; }
            #stage[data-layout="screen_only"]:has(#stream-screen) #stream-camera { opacity: 0; visibility: hidden; }
            #stage[data-layout="camera_only"]:has(#stream-camera) #stream-screen { opacity: 0; visibility: hidden; }
            #stage[data-layout="camera_only"] #stream-camera { inset: 0; right: auto; bottom: auto; width: 100%; height: 100%; aspect-ratio: auto; border: none; border-radius: 0; box-shadow: none; }
            #stage[data-layout="split_horizontal"] #stream-screen { width: 66%; left: 0; right: auto; }
            #stage[data-layout="split_horizontal"] #stream-camera { left: 66%; right: 0; top: 0; bottom: 0; width: 34%; height: 100%; aspect-ratio: auto; border: none; border-left: 3px solid rgba(255,255,255,0.22); border-radius: 0; box-shadow: none; }
            #stage[data-layout="split_vertical"] #stream-screen { height: 60%; top: 0; bottom: auto; }
            #stage[data-layout="split_vertical"] #stream-camera { left: 0; right: 0; top: 60%; bottom: 0; width: 100%; height: 40%; aspect-ratio: auto; border: none; border-top: 3px solid rgba(255,255,255,0.22); border-radius: 0; box-shadow: none; }
            .brand-logo { position: absolute; max-width: 140px; max-height: 72px; object-fit: contain; z-index: 16; filter: drop-shadow(0 4px 14px rgba(0,0,0,0.5)); }
            .brand-logo.pos-top_right { top: \(max(4, safeTopPct))%; right: \(max(4, safeSidePct))%; }
            .brand-logo.pos-top_left { top: \(max(4, safeTopPct))%; left: \(max(4, safeSidePct))%; }
            .brand-logo.pos-bottom_right { bottom: \(max(6, safeBottomPct))%; right: \(max(4, safeSidePct))%; }
            .brand-logo.pos-bottom_left { bottom: \(max(6, safeBottomPct))%; left: \(max(4, safeSidePct))%; }
            .catch-callout { position: absolute; transform: translate(-50%, -50%); background: var(--accent, \(brandPrimary)); color: \(brandText); padding: 12px 22px; border-radius: 999px; font-weight: 800; font-size: 30px; max-width: 86%; text-align: center; box-shadow: 0 10px 28px rgba(0,0,0,0.42); opacity: 0; visibility: hidden; z-index: 12; }
            .catch-callout.style-card { border-radius: 18px; padding: 18px 28px; font-size: \(min(64, max(32, hookFontSize)))px; line-height: 1.15; border: 2px solid rgba(255,255,255,0.22); }
            .catch-mg { position: absolute; inset: 0; display: flex; flex-direction: column; align-items: center; justify-content: center; text-align: center; color: \(brandText); padding: 48px; opacity: 0; visibility: hidden; z-index: 20; }
            .catch-mg.takeover { background: \(bgCSS); }
            .catch-mg h1 { font-size: \(hookFontSize)px; margin: 0 0 14px; }
            .catch-mg p { font-size: 32px; margin: 0; opacity: 0.85; }
            #captions { position: absolute; left: \(max(6, safeSidePct))%; right: \(max(6, safeSidePct))%; text-align: center; font-size: \(state.captions.fontSize)px; font-weight: 800; line-height: 1.2; color: \(brandText); z-index: 15; pointer-events: none; \(captionBottomCSS) }
            .caption-pill { display: inline-block; padding: 10px 20px; border-radius: 14px; background: rgba(6, 10, 20, 0.78); box-shadow: 0 8px 28px rgba(0,0,0,0.45); text-shadow: 0 2px 8px rgba(0,0,0,0.7); }
            .caption-word { display: inline-block; margin: 0 0.14em; color: rgba(255,255,255,0.88); }
            .caption-word.active { color: \(Self.escapeHTML(state.captions.highlightColor)); transform: scale(1.04); }
            .caption-word.spoken { color: #ffffff; }
          </style>
        </head>
        <body>
          <div id="stage" data-composition-id="\(compID)" data-start="0" data-duration="\(durStr)" data-fps="\(state.fps)" data-width="\(state.width)" data-height="\(state.height)" data-default-layout="\(Self.escapeHTML(state.framing.defaultLayout))" data-layout="\(Self.escapeHTML(state.framing.defaultLayout))" data-crop-mode="\(Self.escapeHTML(effectiveCropMode))">
            <div class="media-frame">
              <div class="media-zoom-layer" id="media-zoom-layer">
                \(backdropTag)
                \(screenTag)
                \(cameraTag)
              </div>
            </div>
            \(audioTag)
            \(logoTag)
            \(overlayHTML)
            \(state.captions.enabled ? "<div id=\"captions\" data-style=\"\(Self.escapeHTML(state.captions.style))\" data-highlight=\"\(Self.escapeHTML(state.captions.highlightColor))\" data-track-index=\"5\"></div>" : "")
          </div>
          <script id="catch-edit-state" type="application/json">\(stateJSON)</script>
          <script id="catch-words" type="application/json">\(wordsJSON)</script>
          <script>
            (function () {
              var stage = document.getElementById("stage");
              var zoomLayer = document.getElementById("media-zoom-layer");
              var captionsEl = document.getElementById("captions");
              var state = {};
              var words = [];
              try { state = JSON.parse(document.getElementById("catch-edit-state").textContent || "{}"); } catch (e) {}
              try { words = JSON.parse(document.getElementById("catch-words").textContent || "[]"); } catch (e) {}

              var totalDur = parseFloat(stage.getAttribute("data-duration") || "1") || 1;
              var maxWords = Math.max(1, (state.captions && state.captions.maxWordsPerLine) || 6);
              var captionLines = [];
              for (var i = 0; i < words.length; i += maxWords) {
                var chunk = words.slice(i, i + maxWords);
                if (!chunk.length) continue;
                captionLines.push({
                  start: chunk[0].start,
                  end: chunk[chunk.length - 1].end,
                  words: chunk
                });
              }

              var timedEls = Array.prototype.slice.call(document.querySelectorAll(".catch-callout, .catch-mg"));
              var currentTime = 0;

              function easeInOut(u) {
                var c = Math.max(0, Math.min(1, u));
                return c < 0.5 ? 2 * c * c : 1 - Math.pow(-2 * c + 2, 2) / 2;
              }

              function renderAt(t) {
                currentTime = Math.max(0, Math.min(totalDur, Number.isFinite(t) ? t : 0));

                // 1. Active layout
                var activeLayout = (state.framing && state.framing.defaultLayout) || "screen_with_pip";
                var segs = state.layoutSegments || [];
                for (var s = 0; s < segs.length; s++) {
                  if (currentTime >= segs[s].start && currentTime <= segs[s].end) {
                    activeLayout = segs[s].layout;
                  }
                }
                stage.setAttribute("data-layout", activeLayout);

                // 2. Active zoom
                var zooms = state.zooms || [];
                var transform = "scale(1)";
                var origin = "50% 50%";
                for (var z = 0; z < zooms.length; z++) {
                  var zm = zooms[z];
                  if (currentTime >= zm.start && currentTime <= zm.end) {
                    var easeIn = Math.max(0.05, zm.easeIn || 0.25);
                    var easeOut = Math.max(0.05, zm.easeOut || 0.25);
                    var factor = 1;
                    if (currentTime < zm.start + easeIn) {
                      factor = easeInOut((currentTime - zm.start) / easeIn);
                    } else if (currentTime > zm.end - easeOut) {
                      factor = easeInOut((zm.end - currentTime) / easeOut);
                    }
                    var scale = 1 + ((zm.scale || 1.35) - 1) * factor;
                    var zx = zm.targetX != null ? zm.targetX : (zm.x != null ? zm.x : 0.5);
                    var zy = zm.targetY != null ? zm.targetY : (zm.y != null ? zm.y : 0.5);
                    origin = (zx * 100).toFixed(2) + "% " + (zy * 100).toFixed(2) + "%";
                    transform = "scale(" + scale.toFixed(4) + ")";
                    break;
                  }
                }
                if (zoomLayer) {
                  zoomLayer.style.transformOrigin = origin;
                  zoomLayer.style.transform = transform;
                }

                // 3. Timed callouts & motion graphics
                for (var k = 0; k < timedEls.length; k++) {
                  var el = timedEls[k];
                  var st = parseFloat(el.getAttribute("data-start") || "0");
                  var du = parseFloat(el.getAttribute("data-duration") || "0");
                  var visible = currentTime >= st && currentTime <= st + du;
                  el.style.visibility = visible ? "visible" : "hidden";
                  el.style.opacity = visible ? "1" : "0";
                }

                // 4. Karaoke captions
                if (captionsEl && state.captions && state.captions.enabled) {
                  var activeLine = null;
                  for (var c = 0; c < captionLines.length; c++) {
                    var ln = captionLines[c];
                    if (currentTime >= ln.start - 0.05 && currentTime <= ln.end + 0.12) {
                      activeLine = ln;
                      break;
                    }
                  }
                  if (!activeLine) {
                    captionsEl.innerHTML = "";
                  } else {
                    var isKaraoke = (state.captions.style || "karaoke") === "karaoke";
                    var html = '<span class="caption-pill">';
                    for (var w = 0; w < activeLine.words.length; w++) {
                      var wd = activeLine.words[w];
                      var cls = "caption-word";
                      if (isKaraoke) {
                        if (currentTime >= wd.start && currentTime <= wd.end + 0.04) cls += " active";
                        else if (currentTime > wd.end) cls += " spoken";
                      }
                      var safe = String(wd.text || wd.word || "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
                      html += '<span class="' + cls + '">' + safe + "</span>";
                    }
                    html += "</span>";
                    captionsEl.innerHTML = html;
                  }
                }
              }

              var timeline = {
                pause: function () { return timeline; },
                paused: function () { return true; },
                duration: function () { return totalDur; },
                totalDuration: function () { return totalDur; },
                time: function (t) { if (arguments.length) { renderAt(t); return timeline; } return currentTime; },
                seek: function (t) { renderAt(t); return timeline; },
                getChildren: function () { return []; },
                globalTime: function (t) { return t || 0; }
              };

              renderAt(0);
              window.__timelines = window.__timelines || {};
              window.__timelines["\(compID)"] = timeline;
            })();
          </script>
        </body>
        </html>
        """
        try html.write(to: compDir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    // MARK: - Kept EDL Windows & Composition-Local Media Staging

    private struct KeptEDLWindow {
        let rawStart: Double
        let rawEnd: Double
        let masterStart: Double
        let masterEnd: Double
        let origin: String?
    }

    private struct StagedCompositionMedia {
        let screenRel: String?
        let cameraRel: String?
        let audioRel: String?
    }

    private static func buildKeptWindows(from edl: CatchEDLFile, sourceDuration: Double) -> [KeptEDLWindow] {
        let total = max(0.1, sourceDuration)
        let sortedCuts = edl.cuts
            .map { cut -> (start: Double, end: Double, reason: String) in
                (max(0, min(total, cut.start)), max(0, min(total, cut.end)), cut.reason ?? "")
            }
            .filter { $0.end - $0.start > 0.01 }
            .sorted { $0.start < $1.start }

        var windows: [KeptEDLWindow] = []
        var cursor: Double = 0
        var masterCursor: Double = 0
        var prevOrigin: String?

        for cut in sortedCuts {
            let start = max(cursor, cut.start)
            if start - cursor >= 0.02 {
                let dur = start - cursor
                windows.append(KeptEDLWindow(
                    rawStart: cursor,
                    rawEnd: start,
                    masterStart: masterCursor,
                    masterEnd: masterCursor + dur,
                    origin: prevOrigin
                ))
                masterCursor += dur
            }
            cursor = max(cursor, cut.end)
            prevOrigin = cut.reason.lowercased().contains("silence") ? "silence" : "manual"
        }
        if total - cursor >= 0.02 {
            let dur = total - cursor
            windows.append(KeptEDLWindow(
                rawStart: cursor,
                rawEnd: total,
                masterStart: masterCursor,
                masterEnd: masterCursor + dur,
                origin: prevOrigin
            ))
        }
        if windows.isEmpty {
            windows.append(KeptEDLWindow(
                rawStart: 0,
                rawEnd: total,
                masterStart: 0,
                masterEnd: total,
                origin: nil
            ))
        }
        return windows
    }

    private func stageCompositionMedia(
        state: CatchEditProjectState,
        edl: CatchEDLFile,
        windows: [KeptEDLWindow],
        compDir: URL
    ) throws -> StagedCompositionMedia {
        let mediaDir = compDir.appendingPathComponent("media", isDirectory: true)
        try? FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        let isCameraOnlySource = state.streams.screen == nil
            && state.streams.composite == nil
            && state.streams.camera != nil
        let screenSourcePath: String? = isCameraOnlySource
            ? nil
            : (state.streams.screen ?? state.streams.composite ?? state.streams.primary)
        let cameraSourcePath: String? = {
            guard let cam = state.streams.camera else { return nil }
            if let scr = screenSourcePath, cam == scr { return nil }
            return cam
        }()
        let micSourcePath = state.streams.mic

        let screenURL = screenSourcePath.map { URL(fileURLWithPath: $0) }
        let cameraURL = cameraSourcePath.map { URL(fileURLWithPath: $0) }
        let micURL = micSourcePath.map { URL(fileURLWithPath: $0) }

        let screenExists = screenURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let cameraExists = cameraURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let micExists = micURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false

        let screenHasAudio = screenURL.map { screenExists && mediaHasTrack(at: $0, mediaType: .audio) } ?? false
        let cameraHasAudio = cameraURL.map { cameraExists && mediaHasTrack(at: $0, mediaType: .audio) } ?? false
        let hasCuts = !edl.cuts.isEmpty && windows.count > 0 && !(windows.count == 1 && windows[0].rawStart == 0 && abs(windows[0].rawEnd - max(state.sourceDuration, 0.1)) < 0.05)

        let screenDestName = "screen.mp4"
        let cameraDestName = "camera.mp4"
        let extractedAudioName = "audio.m4a"
        let micDestName = micExists ? (hasCuts ? "audio.m4a" : "audio.\(micURL!.pathExtension.isEmpty ? "wav" : micURL!.pathExtension)") : nil

        let screenDest = mediaDir.appendingPathComponent(screenDestName)
        let cameraDest = mediaDir.appendingPathComponent(cameraDestName)
        let micDest = micDestName.map { mediaDir.appendingPathComponent($0) }
        let extractedAudioDest = mediaDir.appendingPathComponent(extractedAudioName)

        // Signature check so repeated declarative edits don't re-copy or re-encode unchanged media.
        let sigFile = mediaDir.appendingPathComponent(".media-signature.json")
        let signature = Self.computeMediaSignature(
            screenURL: screenExists ? screenURL : nil,
            cameraURL: cameraExists ? cameraURL : nil,
            micURL: micExists ? micURL : nil,
            edl: edl,
            fps: state.fps
        )
        let existingSig = try? String(contentsOf: sigFile, encoding: .utf8)
        let expectedFilesPresent = (!screenExists || FileManager.default.fileExists(atPath: screenDest.path))
            && (!cameraExists || FileManager.default.fileExists(atPath: cameraDest.path))
            && (!micExists || (micDest.map { FileManager.default.fileExists(atPath: $0.path) } ?? false))

        // Projects staged before zero-copy referencing hold full duplicates of uncut sources; relink them.
        let holdsUncutDuplicate: Bool = {
            guard !hasCuts else { return false }
            let pairs: [(URL?, Bool, URL?)] = [(screenURL, screenExists, screenDest), (cameraURL, cameraExists, cameraDest), (micURL, micExists, micDest)]
            return pairs.contains { src, exists, dst in
                guard exists, let src, let dst, FileManager.default.fileExists(atPath: dst.path) else { return false }
                return !Self.isSameFile(src, dst)
            }
        }()

        if existingSig != signature || !expectedFilesPresent || holdsUncutDuplicate {
            let ffmpeg = runtime.resolve(.ffmpeg)
            let fpsInt = max(1, Int(round(state.fps)))

            if let scrSrc = screenURL, screenExists {
                try stageSingleStream(
                    source: scrSrc,
                    destination: screenDest,
                    windows: windows,
                    hasCuts: hasCuts,
                    includeVideo: true,
                    includeAudio: screenHasAudio && !micExists,
                    fps: fpsInt,
                    ffmpegPath: ffmpeg.isAvailable ? ffmpeg.path : nil
                )
            }
            if let camSrc = cameraURL, cameraExists {
                try stageSingleStream(
                    source: camSrc,
                    destination: cameraDest,
                    windows: windows,
                    hasCuts: hasCuts,
                    includeVideo: true,
                    includeAudio: cameraHasAudio && !micExists && !screenHasAudio,
                    fps: fpsInt,
                    ffmpegPath: ffmpeg.isAvailable ? ffmpeg.path : nil
                )
            }
            if let micSrc = micURL, micExists, let micOut = micDest {
                try stageSingleStream(
                    source: micSrc,
                    destination: micOut,
                    windows: windows,
                    hasCuts: hasCuts,
                    includeVideo: false,
                    includeAudio: true,
                    fps: fpsInt,
                    ffmpegPath: ffmpeg.isAvailable ? ffmpeg.path : nil
                )
            } else if ffmpeg.isAvailable, let ffmpegPath = ffmpeg.path {
                // Stage a lightweight 48 kHz audio-only stream alongside staged video so
                // Chromium (<video muted> + <audio>) never contends on two demuxers for a large 4K MP4.
                let audioCarrier: URL? = screenHasAudio ? screenDest : (cameraHasAudio ? cameraDest : nil)
                if let carrier = audioCarrier, mediaHasTrack(at: carrier, mediaType: .audio) {
                    _ = extractLightweightAudioTrack(
                        ffmpeg: ffmpegPath,
                        source: carrier,
                        destination: extractedAudioDest
                    )
                }
            }
            try? signature.write(to: sigFile, atomically: true, encoding: .utf8)
        }

        let screenRel: String? = screenExists ? "media/\(screenDestName)" : state.streams.screen.map { Self.relativePath(from: compDir, to: URL(fileURLWithPath: $0)) }
        let cameraRel: String? = cameraExists ? "media/\(cameraDestName)" : cameraSourcePath.map { Self.relativePath(from: compDir, to: URL(fileURLWithPath: $0)) }
        let audioRel: String?
        if let micName = micDestName, micExists {
            audioRel = "media/\(micName)"
        } else if (screenHasAudio || cameraHasAudio), FileManager.default.fileExists(atPath: extractedAudioDest.path) {
            audioRel = "media/\(extractedAudioName)"
        } else if screenHasAudio {
            audioRel = "media/\(screenDestName)"
        } else if cameraHasAudio {
            audioRel = "media/\(cameraDestName)"
        } else {
            audioRel = nil
        }

        return StagedCompositionMedia(screenRel: screenRel, cameraRel: cameraRel, audioRel: audioRel)
    }

    private func stageSingleStream(
        source: URL,
        destination: URL,
        windows: [KeptEDLWindow],
        hasCuts: Bool,
        includeVideo: Bool,
        includeAudio: Bool,
        fps: Int,
        ffmpegPath: String?
    ) throws {
        let isRealMedia = mediaHasTrack(at: source, mediaType: includeVideo ? .video : .audio)
        if hasCuts, isRealMedia {
            // A required cut transform must never silently fall back to the uncut source:
            // previously removed material would reappear in the staged edit.
            guard let ffmpeg = ffmpegPath, !windows.isEmpty else {
                throw CatchEditError.missingRuntimeTool("FFmpeg is required to apply the EDL cuts to \(source.lastPathComponent). The last staged edit was kept unchanged.")
            }
            guard runFFmpegTrimConcat(
                ffmpeg: ffmpeg,
                source: source,
                destination: destination,
                windows: windows,
                includeVideo: includeVideo,
                includeAudio: includeAudio,
                fps: fps
            ) else {
                throw CatchEditError.commandFailed("Cut render failed for \(source.lastPathComponent). The uncut source was not staged and the last staged edit was kept unchanged.")
            }
            return
        }
        try Self.referenceSourceWithoutDuplicating(source, at: destination)
    }

    /// Places an uncut source at `destination` without duplicating its bytes: a hard link (same inode,
    /// so HyperFrames' realpath containment check still passes) or, across volumes, an APFS clone.
    /// Staged outputs are only ever replaced by unlink + move, never written in place, so the
    /// external original can't be modified through the link.
    static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        var sa = stat(), sb = stat()
        guard stat(a.path, &sa) == 0, stat(b.path, &sb) == 0 else { return false }
        return sa.st_ino == sb.st_ino && sa.st_dev == sb.st_dev
    }

    static func referenceSourceWithoutDuplicating(_ source: URL, at destination: URL) throws {
        let fm = FileManager.default
        if isSameFile(source, destination) { return }
        try? fm.removeItem(at: destination)
        do {
            try fm.linkItem(at: source, to: destination)
        } catch {
            // Different volume: FileManager.copyItem clones on APFS (no extra data blocks).
            try fm.copyItem(at: source, to: destination)
        }
    }

    /// Builds the FFmpeg arguments for EDL trim+concat staging.
    /// Enforces CFR (`fps=<fps>`), zero B-frames (`-bf 0`) to prevent negative-DTS decode lag,
    /// and 48 kHz sample-anchored audio (`aresample=48000:async=1:first_pts=0` + `-ar 48000`)
    /// so `loudnorm` never upsamples audio to 96/192 kHz or drifts from video.
    static func buildTrimConcatFFmpegArguments(
        sourcePath: String,
        outputPath: String,
        windows: [(rawStart: Double, rawEnd: Double)],
        includeVideo: Bool,
        includeAudio: Bool,
        fps: Int
    ) -> [String] {
        let safeFPS = max(1, fps)
        var filterParts: [String] = []
        var concatInputs: [String] = []

        for (i, w) in windows.enumerated() {
            let s = String(format: "%.6f", w.rawStart)
            let e = String(format: "%.6f", w.rawEnd)
            if includeVideo {
                filterParts.append("[0:v]trim=start=\(s):end=\(e),setpts=PTS-STARTPTS[v\(i)]")
                concatInputs.append("[v\(i)]")
            }
            if includeAudio {
                filterParts.append("[0:a]atrim=start=\(s):end=\(e),asetpts=PTS-STARTPTS[a\(i)]")
                concatInputs.append("[a\(i)]")
            }
        }
        let vFlag = includeVideo ? 1 : 0
        let aFlag = includeAudio ? 1 : 0
        let outLabels = (includeVideo ? "[outv_raw]" : "") + (includeAudio ? "[outa]" : "")
        filterParts.append("\(concatInputs.joined())concat=n=\(windows.count):v=\(vFlag):a=\(aFlag)\(outLabels)")
        if includeVideo {
            filterParts.append("[outv_raw]fps=\(safeFPS),setpts=PTS-STARTPTS[outv]")
        }
        if includeAudio {
            filterParts.append("[outa]loudnorm=I=-14:TP=-1.5:LRA=11,aresample=48000:async=1:first_pts=0[outanorm]")
        }

        var args = ["-y", "-i", sourcePath, "-filter_complex", filterParts.joined(separator: ";")]
        if includeVideo {
            args.append(contentsOf: [
                "-map", "[outv]",
                "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
                "-bf", "0",
                "-g", String(safeFPS), "-keyint_min", String(safeFPS),
                "-pix_fmt", "yuv420p"
            ])
        } else {
            args.append("-vn")
        }
        if includeAudio {
            args.append(contentsOf: ["-map", "[outanorm]", "-c:a", "aac", "-ar", "48000", "-b:a", "192k"])
        } else {
            args.append("-an")
        }
        args.append(contentsOf: ["-movflags", "+faststart", outputPath])
        return args
    }

    private func runFFmpegTrimConcat(
        ffmpeg: String,
        source: URL,
        destination: URL,
        windows: [KeptEDLWindow],
        includeVideo: Bool,
        includeAudio: Bool,
        fps: Int
    ) -> Bool {
        let tempDest = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).tmp.\(destination.pathExtension)")
        try? FileManager.default.removeItem(at: tempDest)

        let args = Self.buildTrimConcatFFmpegArguments(
            sourcePath: source.path,
            outputPath: tempDest.path,
            windows: windows.map { ($0.rawStart, $0.rawEnd) },
            includeVideo: includeVideo,
            includeAudio: includeAudio,
            fps: fps
        )

        guard let proc = executor.execute(
            executable: ffmpeg,
            arguments: args,
            workingDirectory: nil,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 180
        ), proc.exitCode == 0, FileManager.default.fileExists(atPath: tempDest.path) else {
            try? FileManager.default.removeItem(at: tempDest)
            return false
        }
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: tempDest, to: destination)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tempDest)
            return false
        }
    }

    private func extractLightweightAudioTrack(
        ffmpeg: String,
        source: URL,
        destination: URL
    ) -> Bool {
        let tempDest = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).tmp.m4a")
        try? FileManager.default.removeItem(at: tempDest)
        let args = [
            "-y", "-hide_banner", "-loglevel", "error",
            "-i", source.path,
            "-vn",
            "-c:a", "aac", "-ar", "48000", "-b:a", "192k",
            "-movflags", "+faststart",
            tempDest.path
        ]
        guard let proc = executor.execute(
            executable: ffmpeg,
            arguments: args,
            workingDirectory: nil,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 60
        ), proc.exitCode == 0, FileManager.default.fileExists(atPath: tempDest.path) else {
            try? FileManager.default.removeItem(at: tempDest)
            return false
        }
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: tempDest, to: destination)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tempDest)
            return false
        }
    }

    private func mediaHasTrack(at url: URL, mediaType: AVMediaType) -> Bool {
        let asset = AVURLAsset(url: url)
        return !asset.tracks(withMediaType: mediaType).isEmpty
    }

    private static func computeMediaSignature(
        screenURL: URL?,
        cameraURL: URL?,
        micURL: URL?,
        edl: CatchEDLFile,
        fps: Double
    ) -> String {
        func stamp(_ url: URL?) -> String {
            guard let url else { return "none" }
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(url.path):\(size):\(Int64(mtime * 1000))"
        }
        let cutsSig = edl.cuts.map { String(format: "%.3f-%.3f", $0.start, $0.end) }.joined(separator: ",")
        return "v4|\(fps)|\(stamp(screenURL))|\(stamp(cameraURL))|\(stamp(micURL))|\(cutsSig)"
    }

    // MARK: - Toolkit Bridge Helpers (editor.py & remap-transcript.py)

    private func initializeEditorPyProject(projectDir: URL, name: String, streams: CatchEditStreamPaths) {
        let py = runtime.resolve(.python3)
        let toolkit = runtime.resolve(.toolkit)
        guard py.isAvailable, let pyPath = py.path, toolkit.isAvailable, let tkPath = toolkit.path else { return }
        let editorPy = URL(fileURLWithPath: tkPath).appendingPathComponent("tools/editor/editor.py").path
        guard FileManager.default.fileExists(atPath: editorPy) else { return }
        let projectJSON = projectDir.appendingPathComponent("project.json")
        guard !FileManager.default.fileExists(atPath: projectJSON.path) else { return }

        var args = [editorPy, "project", "init", projectDir.path, "--name", name, "--lane", "branded-ad-edit"]
        let sources = [streams.screen, streams.camera, streams.mic, streams.systemAudio].compactMap { $0 }
        let uniqueSources = sources.isEmpty ? [streams.primary] : Array(NSOrderedSet(array: sources)) as? [String] ?? [streams.primary]
        for src in uniqueSources where FileManager.default.fileExists(atPath: src) {
            args.append(contentsOf: ["--source", src])
        }
        _ = executor.execute(
            executable: pyPath,
            arguments: args,
            workingDirectory: projectDir,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 15
        )
    }

    private func registerRenderWithEditorPy(projectDir: URL, videoPath: String, version: String) {
        let py = runtime.resolve(.python3)
        let toolkit = runtime.resolve(.toolkit)
        guard py.isAvailable, let pyPath = py.path, toolkit.isAvailable, let tkPath = toolkit.path else { return }
        let editorPy = URL(fileURLWithPath: tkPath).appendingPathComponent("tools/editor/editor.py").path
        guard FileManager.default.fileExists(atPath: editorPy),
              FileManager.default.fileExists(atPath: projectDir.appendingPathComponent("project.json").path) else { return }
        _ = executor.execute(
            executable: pyPath,
            arguments: [editorPy, "project", "render", projectDir.path, videoPath, "--version", version],
            workingDirectory: projectDir,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 15
        )
    }

    private func remapTranscript(
        transcript: CatchTranscriptDocument,
        edl: CatchEDLFile,
        in projectDir: URL
    ) throws -> [TranscriptWord] {
        let outputURL = Self.outputTranscriptURL(in: projectDir)
        if edl.cuts.isEmpty {
            try writeJSON(transcript.words, to: outputURL)
            return transcript.words
        }

        // Prefer toolkit's `edl-tighten/scripts/remap-transcript.py` when Python + toolkit are available
        let py = runtime.resolve(.python3)
        let toolkit = runtime.resolve(.toolkit)
        if py.isAvailable, let pyPath = py.path, toolkit.isAvailable, let tkPath = toolkit.path {
            let remapScript = URL(fileURLWithPath: tkPath)
                .appendingPathComponent(".claude/skills/edl-tighten/scripts/remap-transcript.py").path
            if FileManager.default.fileExists(atPath: remapScript) {
                let rawWordsURL = projectDir.appendingPathComponent(".words.source.tmp.json")
                defer { try? FileManager.default.removeItem(at: rawWordsURL) }
                try writeJSON(transcript.words, to: rawWordsURL)
                let proc = executor.execute(
                    executable: pyPath,
                    arguments: [
                        remapScript,
                        rawWordsURL.path,
                        "--cuts", Self.edlFileURL(in: projectDir).path,
                        "--fps", String(edl.fps),
                        "-o", outputURL.path
                    ],
                    workingDirectory: projectDir,
                    environment: runtime.subprocessEnvironment(),
                    timeoutSeconds: 20
                )
                if proc?.exitCode == 0,
                   let data = try? Data(contentsOf: outputURL),
                   let remapped = try? JSONDecoder().decode([TranscriptWord].self, from: data) {
                    return remapped
                }
            }
        }

        // Exact pure-Swift fallback matching remap-transcript.py semantics
        var remapped: [TranscriptWord] = []
        for w in transcript.words {
            let fullyCut = edl.cuts.contains { $0.start - 1e-6 <= w.start && w.end <= $0.end + 1e-6 }
            if fullyCut { continue }
            let ns = edl.mapSourceTimeToOutput(w.start)
            let ne = max(ns, edl.mapSourceTimeToOutput(w.end))
            remapped.append(TranscriptWord(text: w.text, start: ns, end: ne, confidence: w.confidence))
        }
        try writeJSON(remapped, to: outputURL)
        return remapped
    }

    private func remapDeclarativeEvents(state: inout CatchEditProjectState, edl: CatchEDLFile) -> Int {
        guard !edl.cuts.isEmpty else { return 0 }
        var count = 0
        state.layoutSegments = state.layoutSegments.compactMap { seg in
            let ns = edl.mapSourceTimeToOutput(seg.start)
            let ne = edl.mapSourceTimeToOutput(seg.end)
            guard ne > ns + 1e-4 else { return nil }
            var copy = seg; copy.start = ns; copy.end = ne; count += 1; return copy
        }
        state.zooms = state.zooms.compactMap { zoom in
            let ns = edl.mapSourceTimeToOutput(zoom.start)
            let ne = edl.mapSourceTimeToOutput(zoom.end)
            guard ne > ns + 1e-4 else { return nil }
            var copy = zoom; copy.start = ns; copy.end = ne; count += 1; return copy
        }
        state.callouts = state.callouts.compactMap { callout in
            let ns = edl.mapSourceTimeToOutput(callout.start)
            let ne = edl.mapSourceTimeToOutput(callout.end)
            guard ne > ns + 1e-4 else { return nil }
            var copy = callout; copy.start = ns; copy.end = ne; count += 1; return copy
        }
        state.motionGraphics = state.motionGraphics.compactMap { mg in
            let ns = edl.mapSourceTimeToOutput(mg.start)
            let ne = edl.mapSourceTimeToOutput(mg.end)
            guard ne > ns + 1e-4 else { return nil }
            var copy = mg; copy.start = ns; copy.end = ne; count += 1; return copy
        }
        return count
    }

    private func generateSourceTranscript(
        projectDir: URL,
        audioSourcePath: String,
        primaryTakeURL: URL,
        requestedEngine: String,
        language: String
    ) throws -> CatchTranscriptDocument {
        let validEngines: Set<String> = ["auto", "hyperframes", "whisper", "captions_sidecar"]
        guard validEngines.contains(requestedEngine) else {
            throw CatchEditError.invalidArguments("engine must be auto, hyperframes, whisper, or captions_sidecar.")
        }

        // 1. Explicit or fallback Catch captions sidecar (.catch-captions.json)
        if requestedEngine == "captions_sidecar" {
            if let cues = TakeCaptions.load(for: primaryTakeURL), !cues.isEmpty {
                return CatchTranscriptDocument(
                    engine: "captions_sidecar",
                    language: language,
                    sourceAudioPath: audioSourcePath,
                    words: Self.expandCuesToWords(cues)
                )
            }
            throw CatchEditError.invalidArguments("No Catch captions sidecar found for \(primaryTakeURL.lastPathComponent).")
        }

        // 1b. Unsuitable input is not a missing toolchain: video-only media can't be transcribed.
        let audioURL = URL(fileURLWithPath: audioSourcePath)
        if Self.isReadableMediaWithoutAudio(audioURL) {
            if requestedEngine == "auto", let cues = TakeCaptions.load(for: primaryTakeURL), !cues.isEmpty {
                return CatchTranscriptDocument(
                    engine: "captions_sidecar",
                    language: language,
                    sourceAudioPath: audioSourcePath,
                    words: Self.expandCuesToWords(cues)
                )
            }
            throw CatchEditError.noAudioTrack("\(audioURL.lastPathComponent) has no audio track, so there is nothing to transcribe. Attach a transcript (SRT, VTT, TXT or JSON), or choose media that has an audio track.")
        }
        var engineRanWithoutSpeech = false

        // 2. Try `npx hyperframes transcribe` when requested or in auto mode
        if requestedEngine == "hyperframes" || requestedEngine == "auto" {
            let hf = runtime.resolve(.hyperframes)
            if hf.isAvailable, let hfPath = hf.path {
                let outFile = projectDir.appendingPathComponent(".hf-transcribe.tmp.json")
                defer { try? FileManager.default.removeItem(at: outFile) }
                let args = hf.commandArguments(appending: ["transcribe", audioSourcePath, "--output", outFile.path])
                if let proc = executor.execute(
                    executable: hfPath,
                    arguments: args,
                    workingDirectory: projectDir,
                    environment: runtime.subprocessEnvironment(),
                    timeoutSeconds: 180
                ), proc.exitCode == 0 {
                    if let data = (try? Data(contentsOf: outFile)) ?? proc.stdout.data(using: .utf8) {
                        if let parsed = Self.parseWhisperWords(from: data), !parsed.isEmpty {
                            return CatchTranscriptDocument(
                                engine: "hyperframes",
                                language: language,
                                sourceAudioPath: audioSourcePath,
                                words: parsed
                            )
                        }
                        if (try? JSONSerialization.jsonObject(with: data)) != nil { engineRanWithoutSpeech = true }
                    }
                }
                if requestedEngine == "hyperframes" {
                    throw CatchEditError.commandFailed("hyperframes transcribe did not produce word timestamps.")
                }
            } else if requestedEngine == "hyperframes" {
                throw CatchEditError.missingRuntimeTool("HyperFrames CLI is unavailable.")
            }
        }

        // 3. Try local `whisper-cli` when requested or in auto mode (auto-discovering local ggml models if WHISPER_MODEL is unset)
        if requestedEngine == "whisper" || requestedEngine == "auto" {
            let whisper = runtime.resolve(.whisper)
            let env = runtime.subprocessEnvironment()
            let modelPath = Self.resolveWhisperModelPath(environment: env)
            if whisper.isAvailable, whisper.source != .npxFallback, let whisperPath = whisper.path, let modelPath, FileManager.default.fileExists(atPath: modelPath) {
                let wavTemp = projectDir.appendingPathComponent(".whisper-input-16k.wav")
                let prefix = projectDir.appendingPathComponent(".whisper-out.tmp")
                let jsonOut = URL(fileURLWithPath: prefix.path + ".json")
                defer {
                    try? FileManager.default.removeItem(at: wavTemp)
                    try? FileManager.default.removeItem(at: jsonOut)
                }

                // whisper-cli requires 16kHz mono PCM WAV; extract non-destructively via ffmpeg when input isn't already WAV
                var whisperInputPath = audioSourcePath
                let inputExt = URL(fileURLWithPath: audioSourcePath).pathExtension.lowercased()
                if inputExt != "wav", let ffmpegPath = runtime.resolve(.ffmpeg).path {
                    let extractProc = executor.execute(
                        executable: ffmpegPath,
                        arguments: [
                            "-hide_banner", "-loglevel", "error", "-y",
                            "-i", audioSourcePath,
                            "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
                            wavTemp.path
                        ],
                        workingDirectory: projectDir,
                        environment: env,
                        timeoutSeconds: 180
                    )
                    if extractProc?.exitCode == 0 && FileManager.default.fileExists(atPath: wavTemp.path) {
                        whisperInputPath = wavTemp.path
                    }
                }

                let args = ["-m", modelPath, "-f", whisperInputPath, "-l", language, "-ojf", "-of", prefix.path]
                if let proc = executor.execute(
                    executable: whisperPath,
                    arguments: args,
                    workingDirectory: projectDir,
                    environment: env,
                    timeoutSeconds: 300
                ), proc.exitCode == 0, let data = try? Data(contentsOf: jsonOut) {
                    if let parsed = Self.parseWhisperWords(from: data), !parsed.isEmpty {
                        return CatchTranscriptDocument(
                            engine: "whisper-cli",
                            language: language,
                            sourceAudioPath: audioSourcePath,
                            words: parsed
                        )
                    }
                    if (try? JSONSerialization.jsonObject(with: data)) != nil { engineRanWithoutSpeech = true }
                }
                if requestedEngine == "whisper" {
                    throw CatchEditError.commandFailed("whisper-cli did not produce word timestamps.")
                }
            } else if requestedEngine == "whisper" {
                throw CatchEditError.missingRuntimeTool("whisper-cli and WHISPER_MODEL are required when engine='whisper'.")
            }
        }

        // 4. Auto fallback to existing Catch captions sidecar if present
        if let cues = TakeCaptions.load(for: primaryTakeURL), !cues.isEmpty {
            return CatchTranscriptDocument(
                engine: "captions_sidecar",
                language: language,
                sourceAudioPath: audioSourcePath,
                words: Self.expandCuesToWords(cues)
            )
        }

        if engineRanWithoutSpeech {
            throw CatchEditError.noSpeechDetected("No speech was detected in \(audioURL.lastPathComponent). If this episode does have dialogue, attach a transcript (SRT, VTT, TXT or JSON).")
        }
        throw CatchEditError.missingRuntimeTool("No transcription engine produced output. Install whisper-cli + WHISPER_MODEL, configure HyperFrames, or generate Catch captions first.")
    }

    /// True only when AVFoundation can read the container's tracks and none of them is audio,
    /// so unreadable containers (e.g. MKV) still fall through to the transcribers.
    static func isReadableMediaWithoutAudio(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let asset = AVURLAsset(url: url)
        let tracks = asset.tracks
        guard !tracks.isEmpty else { return false }
        return !tracks.contains { $0.mediaType == .audio }
    }

    // MARK: - Non-Speech Filtering

    private static let nonSpeechKeywords: Set<String> = [
        "BLANKAUDIO", "BLANK", "SILENCE", "MUSIC", "NOISE", "INAUDIBLE", "APPLAUSE",
        "LAUGHTER", "LAUGHS", "SOUND", "NOSPEECH", "BACKGROUNDNOISE", "STATIC", "BEEP", "SILENT"
    ]

    /// True for whole non-speech annotations such as `[BLANK_AUDIO]`, `(silence)`, `*music*` or `♪`.
    public static func isNonSpeechMarker(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return true }
        let musicSymbols = "♪♫♬♩".unicodeScalars
        if t.unicodeScalars.contains(where: { musicSymbols.contains($0) }),
           t.unicodeScalars.allSatisfy({ musicSymbols.contains($0) || CharacterSet.whitespaces.contains($0) }) {
            return true
        }
        let pairs: [(Character, Character)] = [("[", "]"), ("(", ")"), ("*", "*"), ("<", ">")]
        for (open, close) in pairs where t.first == open && t.last == close && t.count >= 2 {
            return true
        }
        let letters = t.uppercased().filter { $0.isLetter }
        return nonSpeechKeywords.contains(letters) && t.contains("_")
    }

    /// Removes non-speech markers from timed words, including markers whisper.cpp splits across
    /// several tokens (`[`, `BL`, `ANK`, `_`, `AUD`, `IO`, `]`).
    public static func speechWords(_ words: [TranscriptWord]) -> [TranscriptWord] {
        var result: [TranscriptWord] = []
        var depth = 0
        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let opens = text.filter { $0 == "[" || $0 == "(" }.count
            let closes = text.filter { $0 == "]" || $0 == ")" }.count
            if depth > 0 || opens > closes {
                depth = max(0, depth + opens - closes)
                continue
            }
            if isNonSpeechMarker(text) { continue }
            result.append(word)
        }
        return result
    }

    /// Strips bracketed / parenthesised annotations from a segment's text and reports whether speech remains.
    static func segmentHasSpeech(_ text: String) -> Bool {
        var stripped = ""
        var depth = 0
        for ch in text {
            if ch == "[" || ch == "(" { depth += 1; continue }
            if ch == "]" || ch == ")" { depth = max(0, depth - 1); continue }
            if depth == 0 { stripped.append(ch) }
        }
        let remaining = stripped.split { $0.isWhitespace }.map(String.init).filter { !isNonSpeechMarker($0) }
        return !remaining.isEmpty
    }

    // MARK: - Parsing & Utility Helpers

    static func expandCuesToWords(_ cues: [CaptionCue]) -> [TranscriptWord] {
        var words: [TranscriptWord] = []
        for cue in cues {
            let tokens = cue.text.split { $0.isWhitespace || $0.isNewline }.map(String.init)
            guard !tokens.isEmpty else { continue }
            let totalDuration = max(0.05, cue.end - cue.start)
            let step = totalDuration / Double(tokens.count)
            for (idx, token) in tokens.enumerated() {
                let s = ((cue.start + Double(idx) * step) * 1000).rounded() / 1000
                let e = ((cue.start + Double(idx + 1) * step) * 1000).rounded() / 1000
                words.append(TranscriptWord(text: token, start: s, end: max(s + 0.01, e)))
            }
        }
        return words
    }

    public static func resolveWhisperModelPath(environment: [String: String]) -> String? {
        let fm = FileManager.default
        if let explicit = environment["WHISPER_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty,
           fm.fileExists(atPath: explicit) {
            return explicit
        }
        let home = NSHomeDirectory()
        let searchDirs = [
            "\(home)/.cache/hyperframes/whisper/models",
            "\(home)/.cache/whisper",
            "\(home)/Library/Application Support/Catch/WhisperModels",
            "/opt/homebrew/share/whisper-cpp/models",
            "/usr/local/share/whisper-cpp/models"
        ]
        let preferredNames = [
            "ggml-small.en.bin",
            "ggml-small.bin",
            "ggml-base.en.bin",
            "ggml-base.bin",
            "ggml-medium.en.bin",
            "ggml-medium.bin",
            "ggml-tiny.en.bin",
            "ggml-tiny.bin"
        ]
        for dir in searchDirs {
            for name in preferredNames {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if fm.fileExists(atPath: candidate) {
                    return candidate
                }
            }
            if let entries = try? fm.contentsOfDirectory(atPath: dir),
               let anyModel = entries.sorted().first(where: { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") }) {
                return (dir as NSString).appendingPathComponent(anyModel)
            }
        }
        return nil
    }

    /// Parses timed words from any supported transcript JSON, dropping silence / non-speech markers.
    public static func parseWhisperWords(from data: Data) -> [TranscriptWord]? {
        guard let raw = parseWhisperWordsIncludingMarkers(from: data) else { return nil }
        let speech = speechWords(raw)
        return speech.isEmpty ? nil : speech
    }

    static func parseWhisperWordsIncludingMarkers(from data: Data) -> [TranscriptWord]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let arr = json as? [[String: Any]] {
            // Supports both word-level arrays and Catch `.catch-captions.json` cue arrays
            var words: [TranscriptWord] = []
            for item in arr {
                guard let text = (item["text"] as? String ?? item["word"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty,
                      let start = numericDouble(item["start"]),
                      let end = endTime(item) else { continue }
                if text.contains(" ") {
                    words.append(contentsOf: expandCuesToWords([CaptionCue(start: start, end: max(start + 0.05, end), text: text)]))
                } else {
                    words.append(TranscriptWord(text: text, start: start, end: max(start + 0.01, end)))
                }
            }
            return words.isEmpty ? nil : words
        }
        if let obj = json as? [String: Any] {
            if let wordsArr = obj["words"] as? [[String: Any]] {
                let parsed = wordsArr.compactMap { item -> TranscriptWord? in
                    guard let text = (item["text"] as? String ?? item["word"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty,
                          let start = numericDouble(item["start"]),
                          let end = endTime(item) else { return nil }
                    return TranscriptWord(text: text, start: start, end: max(start + 0.01, end))
                }
                if !parsed.isEmpty { return parsed }
            }
            // OpenAI Whisper / WhisperX / Descript / Premiere `segments` array
            if let segments = obj["segments"] as? [[String: Any]] {
                var words: [TranscriptWord] = []
                for seg in segments {
                    if let segWords = seg["words"] as? [[String: Any]], !segWords.isEmpty {
                        for item in segWords {
                            guard let text = (item["text"] as? String ?? item["word"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                                  !text.isEmpty,
                                  let start = numericDouble(item["start"]),
                                  let end = endTime(item) else { continue }
                            words.append(TranscriptWord(text: text, start: start, end: max(start + 0.01, end)))
                        }
                    } else if let text = (seg["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !text.isEmpty,
                              let start = numericDouble(seg["start"]),
                              let end = endTime(seg) {
                        words.append(contentsOf: expandCuesToWords([CaptionCue(start: start, end: max(start + 0.05, end), text: text)]))
                    }
                }
                if !words.isEmpty { return words }
            }
            // whisper.cpp `-ojf` `transcription` array
            if let segments = obj["transcription"] as? [[String: Any]] {
                var words: [TranscriptWord] = []
                for seg in segments {
                    if let segText = seg["text"] as? String, !segmentHasSpeech(segText) {
                        continue
                    }
                    if let tokens = seg["tokens"] as? [[String: Any]], !tokens.isEmpty {
                        for tok in tokens {
                            guard let raw = tok["text"] as? String else { continue }
                            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !t.isEmpty, !t.hasPrefix("[_"),
                                  let off = tok["offsets"] as? [String: Any],
                                  let from = numericDouble(off["from"]),
                                  let to = numericDouble(off["to"]) else { continue }
                            words.append(TranscriptWord(text: t, start: from / 1000.0, end: max((from / 1000.0) + 0.01, to / 1000.0)))
                        }
                    } else if let text = (seg["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !text.isEmpty,
                              let off = seg["offsets"] as? [String: Any],
                              let from = numericDouble(off["from"]),
                              let to = numericDouble(off["to"]) {
                        words.append(contentsOf: expandCuesToWords([CaptionCue(start: from / 1000.0, end: max((from / 1000.0) + 0.05, to / 1000.0), text: text)]))
                    }
                }
                if !words.isEmpty { return words }
            }
            // Generic `cues` array
            if let cuesArr = obj["cues"] as? [[String: Any]] {
                var words: [TranscriptWord] = []
                for cue in cuesArr {
                    guard let text = (cue["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty,
                          let start = numericDouble(cue["start"]),
                          let end = endTime(cue) else { continue }
                    words.append(contentsOf: expandCuesToWords([CaptionCue(start: start, end: max(start + 0.05, end), text: text)]))
                }
                if !words.isEmpty { return words }
            }
        }
        return nil
    }

    /// End time of a timed word/segment: `end`, or `start + duration` (Adobe Premiere Pro's
    /// transcript JSON times every word and segment with `start` + `duration` and has no `end`).
    private static func endTime(_ item: [String: Any]) -> Double? {
        if let end = numericDouble(item["end"]) { return end }
        guard let start = numericDouble(item["start"]),
              let duration = numericDouble(item["duration"]), duration.isFinite, duration >= 0 else { return nil }
        return start + duration
    }

    private static func numericDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    public static func parseFFmpegSilenceDetect(_ output: String) -> [(start: Double, end: Double)] {
        var ranges: [(Double, Double)] = []
        var pendingStart: Double?
        let startRegex = try? NSRegularExpression(pattern: #"silence_start:\s*([0-9]+(?:\.[0-9]+)?)"#)
        let endRegex = try? NSRegularExpression(pattern: #"silence_end:\s*([0-9]+(?:\.[0-9]+)?)"#)
        for line in output.split(separator: "\n").map(String.init) {
            let ns = NSRange(line.startIndex..., in: line)
            if let m = startRegex?.firstMatch(in: line, range: ns),
               let r = Range(m.range(at: 1), in: line),
               let val = Double(line[r]) {
                pendingStart = val
            } else if let m = endRegex?.firstMatch(in: line, range: ns),
                      let r = Range(m.range(at: 1), in: line),
                      let endVal = Double(line[r]),
                      let startVal = pendingStart {
                if endVal > startVal {
                    ranges.append((startVal, endVal))
                }
                pendingStart = nil
            }
        }
        return ranges
    }

    private static func normalizeWords(_ text: String) -> [String] {
        text.lowercased()
            .split { $0.isWhitespace || $0.isNewline }
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }

    private static func findPhraseRanges(wordsToMatch: [String], in words: [TranscriptWord]) -> [(Double, Double)] {
        guard !wordsToMatch.isEmpty, words.count >= wordsToMatch.count else { return [] }
        let normalized = words.map { $0.text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) }
        var matches: [(Double, Double)] = []
        var i = 0
        while i <= normalized.count - wordsToMatch.count {
            if Array(normalized[i..<(i + wordsToMatch.count)]) == wordsToMatch {
                let s = words[i].start
                let e = words[i + wordsToMatch.count - 1].end
                if e > s { matches.append((s, e)) }
                i += wordsToMatch.count
            } else {
                i += 1
            }
        }
        return matches
    }

    private static func groupCaptionLines(words: [TranscriptWord], maxWordsPerLine: Int) -> [(start: Double, end: Double, text: String)] {
        var lines: [(Double, Double, String)] = []
        let limit = max(1, maxWordsPerLine)
        var i = 0
        while i < words.count {
            let endIdx = min(words.count, i + limit)
            let slice = words[i..<endIdx]
            let text = slice.map(\.text).joined(separator: " ")
            if let first = slice.first, let last = slice.last {
                lines.append((first.start, max(first.start + 0.05, last.end), text))
            }
            i = endIdx
        }
        return lines
    }

    private static func dimensions(forAspectRatio ratio: String) -> (width: Int, height: Int) {
        switch ratio {
        case "9:16": return (1080, 1920)
        case "1:1": return (1080, 1080)
        case "4:5": return (1080, 1350)
        default: return (1920, 1080)
        }
    }

    private func allocateRenderVersion(requested: String?, in projectDir: URL) throws -> String {
        if let requested = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
            guard requested.count <= 80, requested.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
                throw CatchEditError.invalidArguments("Version must be a short filename-safe identifier.")
            }
            return requested
        }
        let rendersDir = Self.rendersDirURL(in: projectDir)
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: rendersDir.path)) ?? []
        var maxIndex = 0
        for name in existing where name.hasPrefix("v") && name.hasSuffix(".mp4") {
            let numStr = name.dropFirst().dropLast(4)
            if let num = Int(numStr) { maxIndex = max(maxIndex, num) }
        }
        return "v\(maxIndex + 1)"
    }

    private func resolveExistingRenderVersion(requested: String?, in projectDir: URL) throws -> String {
        if let requested = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            return requested
        }
        let rendersDir = Self.rendersDirURL(in: projectDir)
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: rendersDir.path)) ?? []
        let versions = existing.filter { $0.hasSuffix(".mp4") }.sorted()
        guard let latest = versions.last else {
            throw CatchEditError.invalidArguments("No rendered MP4 found in \(projectDir.lastPathComponent)/renders/. Run render_take first or supply video_path.")
        }
        return String(latest.dropLast(4))
    }

    private func probePrimaryVideo(at url: URL) -> (width: Int?, height: Int?, duration: Double?, fps: Double?) {
        let asset = AVURLAsset(url: url)
        let durSec = CMTimeGetSeconds(asset.duration)
        let duration: Double? = (durSec.isFinite && durSec > 0) ? durSec : nil
        if let track = asset.tracks(withMediaType: .video).first {
            let rect = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
            let w = Int(abs(rect.width).rounded())
            let h = Int(abs(rect.height).rounded())
            var fps: Double?
            let nominal = Double(track.nominalFrameRate)
            if nominal.isFinite && nominal > 0 {
                fps = nominal
            } else {
                let minDur = CMTimeGetSeconds(track.minFrameDuration)
                if minDur.isFinite && minDur > 0 { fps = 1.0 / minDur }
            }
            return (w > 0 ? w : nil, h > 0 ? h : nil, duration, fps)
        }
        return (nil, nil, duration, nil)
    }

    private static func relativePath(from baseDir: URL, to targetURL: URL) -> String {
        let baseComps = baseDir.standardizedFileURL.pathComponents
        let targetComps = targetURL.standardizedFileURL.pathComponents
        var common = 0
        while common < min(baseComps.count, targetComps.count), baseComps[common] == targetComps[common] {
            common += 1
        }
        let ups = Array(repeating: "..", count: baseComps.count - common)
        let downs = Array(targetComps[common...])
        return (ups + downs).joined(separator: "/")
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
