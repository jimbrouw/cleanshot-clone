import AVFoundation
import Foundation

public enum ClipPipelineError: LocalizedError, Equatable {
    case planNotFound(String)
    case noApprovedClips(String)
    case missingTranscript(String)
    case missingCutBrief([CutBriefQuestion])
    case invalidArguments(String)
    case commandFailed(String)
    case noSpeechDetected(String)

    public var errorDescription: String? {
        switch self {
        case .noSpeechDetected(let msg): return msg
        case .planNotFound(let msg): return msg
        case .noApprovedClips(let msg): return msg
        case .missingTranscript(let msg): return msg
        case .missingCutBrief(let questions):
            return "Cut Brief required before scoring (\(questions.count) open question\(questions.count == 1 ? "" : "s")). Save a Cut Brief or pass skipBrief: true."
        case .invalidArguments(let msg): return msg
        case .commandFailed(let msg): return msg
        }
    }
}

public final class ClipPipelineEngine: @unchecked Sendable {
    public let runtime: VideoEditingRuntime
    public let editEngine: CatchEditEngine
    public let brandKitStore: BrandKitStore
    private let executor: EditCommandExecutor

    public init(
        runtime: VideoEditingRuntime = LocalMacVideoEditingRuntime.shared,
        executor: EditCommandExecutor = ProcessEditCommandExecutor(),
        editEngine: CatchEditEngine? = nil,
        brandKitStore: BrandKitStore = .shared
    ) {
        self.runtime = runtime
        self.executor = executor
        self.editEngine = editEngine ?? CatchEditEngine(runtime: runtime, executor: executor)
        self.brandKitStore = brandKitStore
    }

    // MARK: - Sidecar Paths

    public static func clipsPlanURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("clips-plan.json")
    }

    public static func renderResultsURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("clips-render-results.json")
    }

    public static func clipsRootDirURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("clips", isDirectory: true)
    }

    public static func clipProjectDirURL(in projectDir: URL, clipID: String, aspectRatio: String) -> URL {
        let safeID = BrandKit.slugify(clipID)
        let suffix = aspectRatio == "9:16" ? "" : "-\(aspectRatio.replacingOccurrences(of: ":", with: "x"))"
        return clipsRootDirURL(in: projectDir).appendingPathComponent("\(safeID)\(suffix)", isDirectory: true)
    }

    // MARK: - Plan Persistence

    public func loadClipPlan(in projectDir: URL) throws -> EpisodeClipPlan {
        let url = Self.clipsPlanURL(in: projectDir)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ClipPipelineError.planNotFound("No clips-plan.json found in \(projectDir.lastPathComponent). Run score_episode_moments first.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(EpisodeClipPlan.self, from: Data(contentsOf: url))
    }

    public func saveClipPlan(_ plan: EpisodeClipPlan, in projectDir: URL) throws {
        var mutable = plan
        mutable.updatedAt = Date()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(mutable).write(to: Self.clipsPlanURL(in: projectDir), options: .atomic)
    }

    public func loadRenderSummary(in projectDir: URL) throws -> ClipBatchRenderSummary {
        let url = Self.renderResultsURL(in: projectDir)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ClipPipelineError.planNotFound("No rendered clips found yet. Run render_clip_batch first.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ClipBatchRenderSummary.self, from: Data(contentsOf: url))
    }

    /// Loads state + plan with one shared, verified source frame rate so XMEML, the Premiere CSV/MD
    /// and the EDL never disagree (e.g. a plan scored before the project's 29.97 rate was repaired).
    func loadFrameRateSyncedPlan(projectDir: URL) throws -> (CatchEditProjectState, EpisodeClipPlan) {
        let state = try editEngine.repairSourceFrameRateIfNeeded(projectDir: projectDir)
        var plan = try loadClipPlan(in: projectDir)
        if !CatchEditEngine.frameRatesEquivalent(plan.sourceFPS, state.fps) {
            plan.sourceFPS = state.fps
            try saveClipPlan(plan, in: projectDir)
        }
        return (state, plan)
    }

    // MARK: - 1. Local Offline Moment Scorer

    public func scoreMoments(
        projectDir: URL,
        targetCount: Int? = nil,
        minDuration: Double? = nil,
        maxDuration: Double? = nil,
        paddingMs: Double = 120.0,
        searchWindowMs: Double = 200.0,
        skipBrief: Bool = false
    ) throws -> EpisodeClipPlan {
        let state = try editEngine.repairSourceFrameRateIfNeeded(projectDir: projectDir)
        let sourceTranscriptURL = CatchEditEngine.sourceTranscriptURL(in: projectDir)
        let rawTranscript: CatchTranscriptDocument
        if let loaded = try? editEngine.loadTranscript(at: sourceTranscriptURL), !loaded.words.isEmpty {
            rawTranscript = loaded
        } else {
            let generated = try editEngine.transcribeTake(projectDir: projectDir, engine: "auto")
            rawTranscript = generated.transcript
        }

        guard !rawTranscript.words.isEmpty else {
            throw ClipPipelineError.missingTranscript("Transcript contains no timed words to score.")
        }
        // Detect absent speech before ranking: silence markers such as `[BLANK_AUDIO]` (even when a
        // transcriber split them into fragments) must never become an approved clip.
        var transcript = rawTranscript
        transcript.words = CatchEditEngine.speechWords(rawTranscript.words)
        guard !transcript.words.isEmpty else {
            throw ClipPipelineError.noSpeechDetected("No speech was detected in this episode, so there are no clip candidates. If it does have dialogue, attach a transcript (SRT, VTT, TXT or JSON).")
        }

        let memory = ProjectMemoryStore.load(in: projectDir)
        let activeBrief: CutBrief? = skipBrief ? nil : memory.cutBrief

        if activeBrief == nil && !skipBrief {
            let existingPlan = try? loadClipPlan(in: projectDir)
            let kitSlug = existingPlan?.brandKitID ?? state.brandKitID
            let brandKit = kitSlug.flatMap { brandKitStore.loadKit(idOrSlug: $0) }
            let questions = CutBriefQuestionGenerator.questions(
                memory: memory,
                transcript: transcript,
                brandKit: brandKit,
                sourceDuration: state.sourceDuration
            )
            throw ClipPipelineError.missingCutBrief(questions)
        }

        let resolvedTargetCount = targetCount ?? activeBrief?.targetClipCount ?? 6
        let resolvedMinDuration = minDuration ?? activeBrief?.minDuration ?? 20.0
        let resolvedMaxDuration = maxDuration ?? activeBrief?.maxDuration ?? 65.0

        guard resolvedTargetCount >= 1, resolvedTargetCount <= 20 else {
            throw ClipPipelineError.invalidArguments("target_count must be between 1 and 20.")
        }
        guard resolvedMinDuration >= 3.0, resolvedMaxDuration > resolvedMinDuration else {
            throw ClipPipelineError.invalidArguments("max_duration must exceed min_duration (>= 3.0s).")
        }

        let audioSourcePath = state.streams.mic ?? state.streams.screen ?? state.streams.camera ?? state.streams.primary
        let sourceURL = URL(fileURLWithPath: audioSourcePath)
        let energyProfile = computeAudioEnergyProfile(for: sourceURL, duration: state.sourceDuration)

        let sentences = Self.segmentIntoSentences(words: transcript.words)
        var rawCandidates = Self.evaluateCandidateWindows(
            sentences: sentences,
            minDuration: resolvedMinDuration,
            maxDuration: resolvedMaxDuration,
            energyProfile: energyProfile
        )

        // If the episode itself is shorter than minDuration (or spoken segments are slightly shorter),
        // gracefully fall back so short episodes / smoke tests still yield ranked candidates.
        if rawCandidates.isEmpty {
            let relaxedMin = max(4.0, min(resolvedMinDuration * 0.5, state.sourceDuration * 0.25))
            rawCandidates = Self.evaluateCandidateWindows(
                sentences: sentences,
                minDuration: relaxedMin,
                maxDuration: resolvedMaxDuration,
                energyProfile: energyProfile
            )
        }
        if rawCandidates.isEmpty, let first = transcript.words.first, let last = transcript.words.last {
            let text = transcript.words.map(\.text).joined(separator: " ")
            rawCandidates = [(
                start: first.start,
                end: last.end,
                score: 60.0,
                reasons: ["Full episode spoken segment"],
                hook: Self.extractHookHeadline(from: text),
                title: Self.extractTitle(from: text, index: 1)
            )]
        }

        // Brief-aware post-scoring adjustment (skipped entirely when skipBrief == true so output matches Step 1 byte-for-byte)
        var excludedByBriefCount: Int? = nil
        if let brief = activeBrief {
            let wrapped = rawCandidates.map {
                ScoredMomentCandidate(
                    start: $0.start,
                    end: $0.end,
                    score: $0.score,
                    reasons: $0.reasons,
                    hook: $0.hook,
                    title: $0.title
                )
            }
            let adjusted = CutBriefScoring.adjust(candidates: wrapped, brief: brief, words: transcript.words)
            excludedByBriefCount = adjusted.excludedCount
            rawCandidates = adjusted.candidates.map {
                (start: $0.start, end: $0.end, score: $0.score, reasons: $0.reasons, hook: $0.hook, title: $0.title)
            }
        }

        // Greedy non-overlapping selection ranked by score
        let ranked = rawCandidates.sorted {
            if abs($0.score - $1.score) > 1e-6 { return $0.score > $1.score }
            return $0.start < $1.start
        }
        var picked: [(start: Double, end: Double, score: Double, reasons: [String], hook: String, title: String)] = []
        for candidate in ranked {
            let overlaps = picked.contains { existing in
                let interStart = max(existing.start, candidate.start)
                let interEnd = min(existing.end, candidate.end)
                let overlap = max(0.0, interEnd - interStart)
                let minLen = max(0.1, min(existing.end - existing.start, candidate.end - candidate.start))
                return (overlap / minLen) > 0.15
            }
            if !overlaps {
                picked.append(candidate)
                if picked.count >= resolvedTargetCount { break }
            }
        }

        // Present in chronological episode order
        picked.sort { $0.start < $1.start }

        let existingPlan = try? loadClipPlan(in: projectDir)
        let clips: [ClipCandidate] = picked.enumerated().map { idx, item in
            let snapped = snapClipBoundaries(
                sourceURL: sourceURL,
                rawStart: item.start,
                rawEnd: item.end,
                sourceDuration: max(state.sourceDuration, item.end),
                paddingMs: paddingMs,
                searchWindowMs: searchWindowMs
            )
            let clipID = String(format: "clip-%02d", idx + 1)
            var reasons = item.reasons
            let snappedDuration = snapped.snappedEnd - snapped.snappedStart
            if snappedDuration + 1e-3 < resolvedMinDuration {
                reasons.append(String(format: "Short-episode exception: %.1fs is below the %.0fs minimum", snappedDuration, resolvedMinDuration))
            }
            return ClipCandidate(
                id: clipID,
                title: item.title,
                hookText: item.hook,
                rawStart: round3(item.start),
                rawEnd: round3(item.end),
                snappedStart: round3(snapped.snappedStart),
                snappedEnd: round3(snapped.snappedEnd),
                tightBoundaryWarning: snapped.tightBoundaryWarning,
                tightBoundaryNote: snapped.note,
                score: (item.score * 10).rounded() / 10,
                reasons: reasons,
                approved: true,
                cropMode: nil,
                aspectRatios: ["9:16"]
            )
        }

        let plan = EpisodeClipPlan(
            episodePath: state.sourceTakePath,
            brandKitID: existingPlan?.brandKitID ?? state.brandKitID,
            sourceFPS: state.fps,
            defaultPaddingMs: paddingMs,
            silenceSnapWindowMs: searchWindowMs,
            clips: clips,
            cutBriefHash: activeBrief?.hash,
            excludedByBriefCount: excludedByBriefCount
        )
        try saveClipPlan(plan, in: projectDir)

        if let brief = activeBrief {
            let excludedNote = (excludedByBriefCount ?? 0) > 0 ? ", \(excludedByBriefCount!) excluded" : ""
            _ = try? ProjectMemoryStore.appendDecision(
                clipID: nil,
                kind: .rescored,
                summary: "Scored \(clips.count) clip(s) using Cut Brief (\(brief.platform.rawValue), \(brief.tone.rawValue)\(excludedNote)).",
                source: .user,
                in: projectDir
            )
        } else if skipBrief && memory.cutBrief == nil {
            _ = try? ProjectMemoryStore.markCutBriefSkipped(in: projectDir)
        }

        return plan
    }

    // MARK: - 2. Waveform-Snapped Cut Boundaries

    public func snapClipBoundaries(
        sourceURL: URL,
        rawStart: Double,
        rawEnd: Double,
        sourceDuration: Double,
        paddingMs: Double = 120.0,
        searchWindowMs: Double = 200.0
    ) -> SnappedBoundaryResult {
        let total = max(rawEnd, sourceDuration)
        let padSec = max(0.0, paddingMs / 1000.0)
        let windowSec = max(0.04, searchWindowMs / 1000.0)

        let paddedStart = max(0.0, rawStart - padSec)
        let paddedEnd = min(total, rawEnd + padSec)

        // Probe silence intervals near start and end boundaries
        let startProbeFrom = max(0.0, paddedStart - windowSec)
        let startProbeTo = min(total, rawStart + 0.04)
        let endProbeFrom = max(0.0, rawEnd - 0.04)
        let endProbeTo = min(total, paddedEnd + windowSec)

        let startSilences = detectSilences(in: sourceURL, from: startProbeFrom, to: startProbeTo)
        let endSilences = detectSilences(in: sourceURL, from: endProbeFrom, to: endProbeTo)

        // Snap start: prefer a quiet gap immediately before rawStart so first word is never clipped
        let snappedStart: Double
        let tightStart: Bool
        if rawStart <= padSec + 0.02 {
            snappedStart = 0.0
            tightStart = false
        } else {
            let candidates = startSilences.filter { $0.start <= rawStart && $0.end >= startProbeFrom }
            if let best = candidates.max(by: { $0.end < $1.end }) {
                // Place cut inside the silence gap close to paddedStart, leaving at least 15ms before speech onset
                let upperBound = min(best.end - 0.015, rawStart)
                let lowerBound = max(startProbeFrom, best.start)
                if upperBound >= lowerBound {
                    snappedStart = max(lowerBound, min(upperBound, paddedStart))
                } else {
                    snappedStart = max(0.0, min(rawStart, (best.start + best.end) / 2.0))
                }
                tightStart = false
            } else {
                snappedStart = paddedStart
                tightStart = true
            }
        }

        // Snap end: prefer a quiet gap immediately after rawEnd so last word is never clipped
        let snappedEnd: Double
        let tightEnd: Bool
        if total - rawEnd <= padSec + 0.02 {
            snappedEnd = total
            tightEnd = false
        } else {
            let candidates = endSilences.filter { $0.end >= rawEnd && $0.start <= endProbeTo }
            if let best = candidates.min(by: { $0.start < $1.start }) {
                // Place cut inside the silence gap close to paddedEnd, after word release
                let lowerBound = max(rawEnd, best.start + 0.015)
                let upperBound = min(endProbeTo, best.end)
                if upperBound >= lowerBound {
                    snappedEnd = max(lowerBound, min(upperBound, paddedEnd))
                } else {
                    snappedEnd = min(total, max(rawEnd, (best.start + best.end) / 2.0))
                }
                tightEnd = false
            } else {
                snappedEnd = paddedEnd
                tightEnd = true
            }
        }

        let finalStart = max(0.0, min(snappedStart, rawStart))
        let finalEnd = min(total, max(snappedEnd, max(rawEnd, finalStart + 0.1)))
        return SnappedBoundaryResult(
            rawStart: rawStart,
            rawEnd: rawEnd,
            snappedStart: round3(finalStart),
            snappedEnd: round3(finalEnd),
            tightStart: tightStart,
            tightEnd: tightEnd
        )
    }

    // MARK: - 3. Update Clip Plan (Approve / Reject / Reorder / Adjust)

    public struct ClipPatch: Sendable {
        public var id: String
        public var title: String?
        public var hookText: String?
        public var rawStart: Double?
        public var rawEnd: Double?
        public var approved: Bool?
        public var cropMode: String?
        public var aspectRatios: [String]?

        public init(
            id: String,
            title: String? = nil,
            hookText: String? = nil,
            rawStart: Double? = nil,
            rawEnd: Double? = nil,
            approved: Bool? = nil,
            cropMode: String? = nil,
            aspectRatios: [String]? = nil
        ) {
            self.id = id
            self.title = title
            self.hookText = hookText
            self.rawStart = rawStart
            self.rawEnd = rawEnd
            self.approved = approved
            self.cropMode = cropMode
            self.aspectRatios = aspectRatios
        }
    }

    public func updateClipPlan(
        projectDir: URL,
        brandKitID: String? = nil,
        patches: [ClipPatch] = [],
        reorderIDs: [String]? = nil,
        approveAll: Bool? = nil,
        decisionSource: ProjectNoteSource = .user
    ) throws -> EpisodeClipPlan {
        var plan = try loadClipPlan(in: projectDir)
        let state = try editEngine.loadState(in: projectDir)
        let audioSourceURL = URL(fileURLWithPath: state.streams.mic ?? state.streams.screen ?? state.streams.camera ?? state.streams.primary)
        var pendingDecisions: [(clipID: String?, kind: ProjectDecisionKind, summary: String)] = []

        if let brandKitID {
            let trimmed = brandKitID.trimmingCharacters(in: .whitespacesAndNewlines)
            plan.brandKitID = trimmed.isEmpty ? nil : trimmed
        }
        if let approveAll {
            for idx in plan.clips.indices {
                plan.clips[idx].approved = approveAll
            }
            pendingDecisions.append((
                clipID: nil,
                kind: approveAll ? .approved : .rejected,
                summary: approveAll ? "Approved all \(plan.clips.count) clips." : "Rejected all \(plan.clips.count) clips."
            ))
        }

        for patch in patches {
            guard let idx = plan.clips.firstIndex(where: { $0.id == patch.id }) else {
                throw ClipPipelineError.invalidArguments("Clip ID '\(patch.id)' not found in clips-plan.json.")
            }
            var clip = plan.clips[idx]
            let prevApproved = clip.approved
            if let title = patch.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                clip.title = title
            }
            if let hook = patch.hookText?.trimmingCharacters(in: .whitespacesAndNewlines), !hook.isEmpty {
                clip.hookText = hook
            }
            if let approved = patch.approved {
                clip.approved = approved
                if approved != prevApproved {
                    pendingDecisions.append((
                        clipID: clip.id,
                        kind: approved ? .approved : .rejected,
                        summary: approved ? "Approved \(clip.id) (\(clip.title))." : "Rejected \(clip.id) (\(clip.title))."
                    ))
                }
            }
            if let crop = patch.cropMode {
                guard CatchFramingConfig.validCropModes.contains(crop) else {
                    throw ClipPipelineError.invalidArguments("Unsupported crop_mode '\(crop)'.")
                }
                clip.cropMode = crop
            }
            if let ratios = patch.aspectRatios, !ratios.isEmpty {
                for r in ratios where !CatchFramingConfig.validAspectRatios.contains(r) {
                    throw ClipPipelineError.invalidArguments("Unsupported aspect ratio '\(r)'.")
                }
                clip.aspectRatios = ratios
            }
            if patch.rawStart != nil || patch.rawEnd != nil {
                let newStart = patch.rawStart ?? clip.rawStart
                let newEnd = patch.rawEnd ?? clip.rawEnd
                guard newStart >= 0, newEnd > newStart + 0.5 else {
                    throw ClipPipelineError.invalidArguments("Clip bounds must satisfy 0 <= start < end - 0.5s.")
                }
                clip.rawStart = round3(newStart)
                clip.rawEnd = round3(newEnd)
                let snapped = snapClipBoundaries(
                    sourceURL: audioSourceURL,
                    rawStart: clip.rawStart,
                    rawEnd: clip.rawEnd,
                    sourceDuration: max(state.sourceDuration, clip.rawEnd),
                    paddingMs: plan.defaultPaddingMs,
                    searchWindowMs: plan.silenceSnapWindowMs
                )
                clip.snappedStart = snapped.snappedStart
                clip.snappedEnd = snapped.snappedEnd
                clip.tightBoundaryWarning = snapped.tightBoundaryWarning
                clip.tightBoundaryNote = snapped.note
                pendingDecisions.append((
                    clipID: clip.id,
                    kind: .bounds,
                    summary: String(format: "Adjusted %@ bounds to %.2fs–%.2fs (snapped %.2fs–%.2fs).", clip.id, clip.rawStart, clip.rawEnd, clip.snappedStart, clip.snappedEnd)
                ))
            }
            plan.clips[idx] = clip
        }

        if let reorderIDs, !reorderIDs.isEmpty {
            var ordered: [ClipCandidate] = []
            var remaining = plan.clips
            for id in reorderIDs {
                if let matchIdx = remaining.firstIndex(where: { $0.id == id }) {
                    ordered.append(remaining.remove(at: matchIdx))
                }
            }
            ordered.append(contentsOf: remaining)
            plan.clips = ordered
            pendingDecisions.append((
                clipID: nil,
                kind: .reorder,
                summary: "Reordered clips: \(ordered.map(\.id).joined(separator: ", "))."
            ))
        }

        try saveClipPlan(plan, in: projectDir)
        for dec in pendingDecisions {
            _ = try? ProjectMemoryStore.appendDecision(
                clipID: dec.clipID,
                kind: dec.kind,
                summary: dec.summary,
                source: decisionSource,
                in: projectDir
            )
        }
        return plan
    }

    // MARK: - 4. Render Approved Clips Batch + QA + Card Stills

    public func renderApprovedClips(
        projectDir: URL,
        brandKitID: String? = nil,
        allowDefaultBrand: Bool = false,
        quality: String = "standard",
        includeHorizontal: Bool = false,
        progressHandler: ((String, Double) -> Void)? = nil
    ) throws -> ClipBatchRenderSummary {
        var state = try editEngine.loadState(in: projectDir)
        var plan = try loadClipPlan(in: projectDir)

        // Enforce "No Brand, No Edit" safeguard
        let requestedKitID = brandKitID ?? plan.brandKitID ?? state.brandKitID
        let brandKit = try brandKitStore.requireBrandKit(
            idOrSlug: requestedKitID,
            allowDefaultBrand: allowDefaultBrand
        )

        let approvedClips = plan.clips.filter(\.approved)
        guard !approvedClips.isEmpty else {
            throw ClipPipelineError.noApprovedClips("No approved clips in clips-plan.json. Approve at least one clip before rendering.")
        }

        // Persist Brand Kit assignment on plan & episode state
        plan.brandKitID = brandKit.slug
        try saveClipPlan(plan, in: projectDir)
        state.brandKitID = brandKit.slug
        state.updatedAt = Date()
        try editEngine.saveState(state, in: projectDir)

        let sourceTranscript = (try? editEngine.loadTranscript(at: CatchEditEngine.sourceTranscriptURL(in: projectDir)))
        let sourceVideoPath = state.streams.screen ?? state.streams.composite ?? state.streams.camera ?? state.streams.primary
        let sourceAudioPath = state.streams.mic ?? sourceVideoPath

        // Build full work list (9:16 + optional 16:9)
        var tasks: [(clip: ClipCandidate, aspectRatio: String)] = []
        for clip in approvedClips {
            var ratios = clip.aspectRatios.isEmpty ? [brandKit.defaultAspectRatio] : clip.aspectRatios
            if includeHorizontal && !ratios.contains("16:9") {
                ratios.append("16:9")
            }
            for ratio in ratios {
                tasks.append((clip, ratio))
            }
        }

        var outcomes: [ClipRenderOutcome] = []
        for (idx, item) in tasks.enumerated() {
            let clip = item.clip
            let ratio = item.aspectRatio
            let fraction = Double(idx) / Double(max(1, tasks.count))
            progressHandler?("Rendering \(clip.id) (\(ratio))…", fraction)

            let outcome = try renderSingleClip(
                clip: clip,
                aspectRatio: ratio,
                episodeProjectDir: projectDir,
                episodeState: state,
                sourceVideoPath: sourceVideoPath,
                sourceAudioPath: sourceAudioPath,
                sourceWords: sourceTranscript?.words ?? [],
                brandKit: brandKit,
                quality: quality
            )
            outcomes.append(outcome)
        }
        progressHandler?("Finished rendering \(outcomes.count) clip(s).", 1.0)

        let summary = ClipBatchRenderSummary(
            brandKitID: brandKit.id,
            brandKitSlug: brandKit.slug,
            brandKitName: brandKit.name,
            outcomes: outcomes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(summary).write(to: Self.renderResultsURL(in: projectDir), options: .atomic)
        return summary
    }

    private func renderSingleClip(
        clip: ClipCandidate,
        aspectRatio: String,
        episodeProjectDir: URL,
        episodeState: CatchEditProjectState,
        sourceVideoPath: String,
        sourceAudioPath: String,
        sourceWords: [TranscriptWord],
        brandKit: BrandKit,
        quality: String
    ) throws -> ClipRenderOutcome {
        let clipDir = Self.clipProjectDirURL(in: episodeProjectDir, clipID: clip.id, aspectRatio: aspectRatio)
        let fm = FileManager.default
        if fm.fileExists(atPath: clipDir.path) {
            try fm.removeItem(at: clipDir)
        }
        for sub in [
            clipDir,
            CatchEditEngine.compositionDirURL(in: clipDir),
            CatchEditEngine.rendersDirURL(in: clipDir),
            CatchEditEngine.qaDirURL(in: clipDir),
            CatchEditEngine.reviewDirURL(in: clipDir)
        ] {
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        }

        let clipStart = max(0.0, clip.snappedStart)
        let clipEnd = max(clipStart + 0.5, clip.snappedEnd)
        let clipDuration = round3(clipEnd - clipStart)
        let effectiveCrop = clip.cropMode ?? brandKit.cropMode

        // 1. Extract trimmed clip segment with 15ms audio fades + optional ducked music bed
        let extractedClipURL = clipDir.appendingPathComponent("clip-source.mp4")
        try extractTrimmedClipMedia(
            sourceVideoPath: sourceVideoPath,
            sourceAudioPath: sourceAudioPath,
            start: clipStart,
            duration: clipDuration,
            fps: episodeState.fps,
            musicBedPath: brandKit.musicBedPath,
            musicGainDB: brandKit.musicGainDB,
            destinationURL: extractedClipURL
        )

        // 2. Remap clip-local words to [0, clipDuration] and write clip transcript + SRT/VTT
        let localWords = Self.sliceWords(sourceWords, start: clipStart, end: clipEnd)
        let localTranscript = CatchTranscriptDocument(
            engine: "clip_slice",
            language: "en",
            sourceAudioPath: extractedClipURL.path,
            words: localWords
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(localTranscript).write(to: CatchEditEngine.sourceTranscriptURL(in: clipDir), options: .atomic)
        try encoder.encode(localWords).write(to: CatchEditEngine.outputTranscriptURL(in: clipDir), options: .atomic)

        let srtURL = clipDir.appendingPathComponent("\(clip.id).srt")
        let vttURL = clipDir.appendingPathComponent("\(clip.id).vtt")
        try Self.formatSRT(words: localWords, maxWordsPerLine: brandKit.captionConfig.maxWordsPerLine)
            .write(to: srtURL, atomically: true, encoding: .utf8)
        try Self.formatVTT(words: localWords, maxWordsPerLine: brandKit.captionConfig.maxWordsPerLine)
            .write(to: vttURL, atomically: true, encoding: .utf8)

        // 3. Build isolated clip CatchEditProjectState + apply Brand Kit + 3s Hook Card
        let dims = aspectRatio == "9:16" ? (1080, 1920) : (aspectRatio == "1:1" ? (1080, 1080) : (aspectRatio == "4:5" ? (1080, 1350) : (1920, 1080)))
        let clipStreams = CatchEditStreamPaths(
            primary: extractedClipURL.path,
            screen: extractedClipURL.path
        )
        let clipState = CatchEditProjectState(
            takeID: "\(episodeState.takeID)-\(clip.id)-\(aspectRatio.replacingOccurrences(of: ":", with: "x"))",
            name: "\(episodeState.name) — \(clip.title)",
            lane: "hyperframes",
            sourceTakePath: extractedClipURL.path,
            projectDir: clipDir.path,
            fps: episodeState.fps,
            width: dims.0,
            height: dims.1,
            sourceDuration: clipDuration,
            streams: clipStreams,
            framing: CatchFramingConfig(aspectRatio: aspectRatio, defaultLayout: "screen_only", cropMode: effectiveCrop),
            captions: brandKit.captionConfig,
            brandKitID: brandKit.slug
        )
        let clipEDL = CatchEDLFile(fps: episodeState.fps, sourceDuration: clipDuration, cuts: [])
        try editEngine.saveEDL(clipEDL, in: clipDir)
        try editEngine.saveState(clipState, in: clipDir)

        _ = try editEngine.applyBrandKit(
            brandKit,
            projectDir: clipDir,
            aspectRatio: aspectRatio,
            cropMode: effectiveCrop
        )

        // Add 3-second hook title overlay inside safe zone
        if !clip.hookText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let safeZone = brandKit.safeZone(for: aspectRatio)
            let hookY = aspectRatio == "9:16" ? min(0.32, safeZone.top + 0.08) : 0.16
            let hookEnd = min(clipDuration, min(3.15, max(1.2, clipDuration * 0.45)))
            let hookCallout = CatchCalloutOverlay(
                id: "hook-card-\(clip.id)",
                start: 0.15,
                end: hookEnd,
                text: clip.hookText,
                style: "card",
                x: 0.5,
                y: hookY,
                accentColor: brandKit.primaryColor
            )
            _ = try editEngine.addCallout(projectDir: clipDir, callout: hookCallout)
        }

        // 4. Render via HyperFrames
        let renderResult = try editEngine.renderTake(
            projectDir: clipDir,
            version: "v1",
            quality: quality,
            dryRun: false
        )

        // 4b. Optionally stitch Brand Kit intro / outro video stings onto the rendered MP4
        let renderedMP4Path = renderResult.outputMP4Path
        var finalDuration = renderResult.durationSeconds ?? clipDuration
        if let stitchedDur = stitchBrandStingsIfConfigured(
            mainVideoPath: renderedMP4Path,
            introPath: brandKit.introPath,
            outroPath: brandKit.outroPath,
            width: dims.0,
            height: dims.1,
            fps: episodeState.fps
        ) {
            finalDuration = stitchedDur
        }

        // 5. Run automated QA (Layer 1 Technical + Layer 2 Transcript)
        var qaVerdict = "NOT_CHECKED"
        var qaReportPath: String? = nil
        var inspectDir = CatchEditEngine.qaDirURL(in: clipDir)
            .appendingPathComponent("v1/inspect", isDirectory: true)
        var errorMessage: String? = nil

        if runtime.resolve(.videoQA).isAvailable {
            do {
                let qa = try editEngine.qaTake(
                    projectDir: clipDir,
                    version: "v1",
                    videoPath: renderResult.outputMP4Path,
                    skipSemantic: true,
                    skipFrames: true,
                    requireLayers: ["technical", "transcript"]
                )
                qaVerdict = qa.verdict
                qaReportPath = qa.reportJSONPath
                inspectDir = URL(fileURLWithPath: qa.inspectDirPath, isDirectory: true)
            } catch {
                qaVerdict = "FAIL"
                errorMessage = error.localizedDescription
            }
        }

        // 6. Extract per-card / hook / caption verification PNG stills
        let stillPaths = extractVerificationStills(
            renderedMP4Path: renderedMP4Path,
            duration: finalDuration,
            inspectDir: inspectDir
        )

        let blocked = qaVerdict.uppercased() == "FAIL"
        return ClipRenderOutcome(
            clipID: clip.id,
            title: clip.title,
            hookText: clip.hookText,
            aspectRatio: aspectRatio,
            cropMode: effectiveCrop,
            mp4Path: renderedMP4Path,
            srtPath: srtURL.path,
            vttPath: vttURL.path,
            qaVerdict: qaVerdict,
            qaReportPath: qaReportPath,
            cardStillPaths: stillPaths,
            blockedByQA: blocked,
            sourceStart: clipStart,
            sourceEnd: clipEnd,
            durationSeconds: finalDuration,
            tightBoundaryWarning: clip.tightBoundaryWarning,
            errorMessage: errorMessage
        )
    }

    // MARK: - 5. Deliverables Bundle Exporter

    public func exportClipDeliverables(
        projectDir: URL,
        destinationDir: URL
    ) throws -> ClipDeliverablesBundle {
        let dest = try ExternalMediaImporter.validateSafeFileURL(destinationDir.path)
        let (state, plan) = try loadFrameRateSyncedPlan(projectDir: projectDir)
        let summary = try loadRenderSummary(in: projectDir)

        let fm = FileManager.default
        let stillsRoot = dest.appendingPathComponent("qa-stills", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        try fm.createDirectory(at: stillsRoot, withIntermediateDirectories: true)

        let episodeSlug = BrandKit.slugify(state.name)
        var exportedMP4s: [String] = []
        var exportedSRTs: [String] = []
        var exportedVTTs: [String] = []
        var exportedSRTClipIDs = Set<String>()
        var ledgerEntries: [ClipRevisionLedgerEntry] = []
        var mdRows: [String] = []
        var csvRows: [String] = [
            "clip_id,title,hook,aspect_ratio,crop_mode,source_in,source_out,duration_sec,qa_verdict,tight_boundary,output_file"
        ]

        var skippedBlocked = 0
        var exportedCount = 0

        for outcome in summary.outcomes {
            if outcome.blockedByQA {
                skippedBlocked += 1
                continue
            }
            guard fm.fileExists(atPath: outcome.mp4Path) else {
                skippedBlocked += 1
                continue
            }

            let ratioTag = outcome.aspectRatio.replacingOccurrences(of: ":", with: "x")
            let mp4FileName = "\(episodeSlug)-\(outcome.clipID)-\(ratioTag).mp4"
            let mp4Dest = dest.appendingPathComponent(mp4FileName)
            try? fm.removeItem(at: mp4Dest)
            try fm.copyItem(at: URL(fileURLWithPath: outcome.mp4Path), to: mp4Dest)
            exportedMP4s.append(mp4Dest.path)
            exportedCount += 1

            if exportedSRTClipIDs.insert(outcome.clipID).inserted {
                let srtDest = dest.appendingPathComponent("\(episodeSlug)-\(outcome.clipID).srt")
                let vttDest = dest.appendingPathComponent("\(episodeSlug)-\(outcome.clipID).vtt")
                if fm.fileExists(atPath: outcome.srtPath) {
                    try? fm.removeItem(at: srtDest)
                    try fm.copyItem(at: URL(fileURLWithPath: outcome.srtPath), to: srtDest)
                    exportedSRTs.append(srtDest.path)
                }
                if fm.fileExists(atPath: outcome.vttPath) {
                    try? fm.removeItem(at: vttDest)
                    try fm.copyItem(at: URL(fileURLWithPath: outcome.vttPath), to: vttDest)
                    exportedVTTs.append(vttDest.path)
                }
            }

            // Copy QA evidence stills
            var copiedStills: [String] = []
            if !outcome.cardStillPaths.isEmpty {
                let clipStillsDir = stillsRoot.appendingPathComponent("\(outcome.clipID)-\(ratioTag)", isDirectory: true)
                try fm.createDirectory(at: clipStillsDir, withIntermediateDirectories: true)
                for stillPath in outcome.cardStillPaths where fm.fileExists(atPath: stillPath) {
                    let srcStill = URL(fileURLWithPath: stillPath)
                    let dstStill = clipStillsDir.appendingPathComponent(srcStill.lastPathComponent)
                    try? fm.removeItem(at: dstStill)
                    try? fm.copyItem(at: srcStill, to: dstStill)
                    copiedStills.append("qa-stills/\(outcome.clipID)-\(ratioTag)/\(srcStill.lastPathComponent)")
                }
            }

            let tcIn = Self.formatPremiereTimecode(outcome.sourceStart, fps: plan.sourceFPS)
            let tcOut = Self.formatPremiereTimecode(outcome.sourceEnd, fps: plan.sourceFPS)
            let dur = outcome.durationSeconds ?? max(0, outcome.sourceEnd - outcome.sourceStart)
            let tightText = outcome.tightBoundaryWarning ? "tight — check audio" : "clean"

            mdRows.append("| `\(outcome.clipID)` | \(Self.escapeMarkdownCell(outcome.title)) | \(Self.escapeMarkdownCell(outcome.hookText)) | `\(tcIn)` | `\(tcOut)` | \(String(format: "%.1fs", dur)) | \(outcome.aspectRatio) (`\(outcome.cropMode)`) | **\(outcome.qaVerdict)** | \(tightText) | `\(mp4FileName)` |")

            csvRows.append([
                Self.escapeCSV(outcome.clipID),
                Self.escapeCSV(outcome.title),
                Self.escapeCSV(outcome.hookText),
                Self.escapeCSV(outcome.aspectRatio),
                Self.escapeCSV(outcome.cropMode),
                Self.escapeCSV(tcIn),
                Self.escapeCSV(tcOut),
                String(format: "%.2f", dur),
                Self.escapeCSV(outcome.qaVerdict),
                Self.escapeCSV(tightText),
                Self.escapeCSV(mp4FileName)
            ].joined(separator: ","))

            ledgerEntries.append(ClipRevisionLedgerEntry(
                clipID: outcome.clipID,
                aspectRatio: outcome.aspectRatio,
                version: "v1",
                qaVerdict: outcome.qaVerdict,
                sourceInTimecode: tcIn,
                sourceOutTimecode: tcOut,
                note: outcome.tightBoundaryWarning ? "Rendered with Brand Kit '\(summary.brandKitSlug)' (tight boundary flagged)" : "Rendered with Brand Kit '\(summary.brandKitSlug)'",
                evidenceStills: copiedStills
            ))
        }

        let premiereMD = """
        # Premiere Edit List — \(state.name)

        - **Source Episode:** `\(URL(fileURLWithPath: plan.episodePath).lastPathComponent)`
        - **Source FPS:** \(String(format: "%.2f", plan.sourceFPS))
        - **Brand Kit:** \(summary.brandKitName) (`\(summary.brandKitSlug)`)
        - **Exported Clips:** \(exportedCount) (Blocked by QA: \(skippedBlocked))

        | Clip | Title | Hook | In (TC) | Out (TC) | Duration | Framing | QA | Boundary | File |
        | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
        \(mdRows.joined(separator: "\n"))
        """
        let premiereMDURL = dest.appendingPathComponent("premiere-edit-list.md")
        try premiereMD.write(to: premiereMDURL, atomically: true, encoding: .utf8)

        let premiereCSVURL = dest.appendingPathComponent("premiere-edit-list.csv")
        try (csvRows.joined(separator: "\n") + "\n").write(to: premiereCSVURL, atomically: true, encoding: .utf8)

        let ledgerURL = dest.appendingPathComponent("revision-ledger.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(ledgerEntries).write(to: ledgerURL, options: .atomic)

        // Also export FCP7 XMEML selects timeline (<slug>-selects.xml) referencing source media in place
        var exportedXMLPath: String? = nil
        if plan.clips.contains(where: \.approved) {
            let xmlURL = dest.appendingPathComponent("\(episodeSlug)-selects.xml")
            if let written = try? exportTimelineXML(
                projectDir: projectDir,
                destination: xmlURL,
                layout: .both,
                sequenceName: state.name
            ) {
                exportedXMLPath = written.path
            }
        }

        return ClipDeliverablesBundle(
            destinationDir: dest.path,
            exportedClipCount: exportedCount,
            skippedBlockedCount: skippedBlocked,
            exportedMP4Paths: exportedMP4s,
            exportedSRTPaths: exportedSRTs,
            exportedVTTPaths: exportedVTTs,
            premiereMarkdownPath: premiereMDURL.path,
            premiereCSVPath: premiereCSVURL.path,
            revisionLedgerPath: ledgerURL.path,
            evidenceStillsDir: stillsRoot.path,
            xmlPath: exportedXMLPath
        )
    }

    // MARK: - 5b. Premiere / Resolve FCP7 XMEML Export (No Render Required)

    /// Exports approved clips from `clips-plan.json` directly as an FCP7 XMEML v4 file
    /// referencing source media in place (no render required).
    @discardableResult
    public func exportTimelineXML(
        projectDir: URL,
        destination: URL,
        layout: XMEMLLayout = .both,
        sequenceName: String? = nil
    ) throws -> URL {
        let safeDest = try ExternalMediaImporter.validateSafeFileURL(destination.path)
        let (state, plan) = try loadFrameRateSyncedPlan(projectDir: projectDir)

        let videoPath = state.streams.screen ?? state.streams.composite ?? state.streams.camera ?? state.streams.primary
        let videoURL = URL(fileURLWithPath: videoPath).standardizedFileURL
        let audioPath = state.streams.mic ?? videoPath
        let audioURL = URL(fileURLWithPath: audioPath).standardizedFileURL

        let videoProbe = ExternalMediaImporter.probeMedia(at: videoURL, runtime: runtime, executor: executor)
        // A probe that found neither stream nor duration failed; only then fall back to assumptions.
        // An empty stream list from a successful probe means the stream is genuinely absent.
        let videoProbeSucceeded = videoProbe.hasVideo || videoProbe.hasAudio || videoProbe.durationSeconds > 0
        let sharedAudio = audioURL == videoURL
        let videoHasVideo = videoProbeSucceeded ? videoProbe.hasVideo : true
        let videoHasAudio = videoProbeSucceeded ? videoProbe.hasAudio : sharedAudio
        let videoSource = XMEMLMediaSource(
            url: videoURL,
            durationSeconds: max(videoProbe.durationSeconds, state.sourceDuration),
            width: videoProbe.width ?? state.width,
            height: videoProbe.height ?? state.height,
            fps: videoProbe.fps.map(CatchEditEngine.canonicalFrameRate) ?? plan.sourceFPS,
            hasVideo: videoHasVideo,
            hasAudio: videoHasAudio,
            sampleRate: videoProbe.sampleRate ?? 48_000,
            channels: videoProbe.channels ?? 2
        )

        let audioSource: XMEMLMediaSource?
        if !sharedAudio && FileManager.default.fileExists(atPath: audioURL.path) {
            let audioProbe = ExternalMediaImporter.probeMedia(at: audioURL, runtime: runtime, executor: executor)
            let audioProbeSucceeded = audioProbe.hasVideo || audioProbe.hasAudio || audioProbe.durationSeconds > 0
            audioSource = XMEMLMediaSource(
                url: audioURL,
                durationSeconds: max(audioProbe.durationSeconds, state.sourceDuration),
                width: videoSource.width,
                height: videoSource.height,
                fps: plan.sourceFPS,
                hasVideo: false,
                hasAudio: audioProbeSucceeded ? audioProbe.hasAudio : true,
                sampleRate: audioProbe.sampleRate ?? 48_000,
                channels: audioProbe.channels ?? 1
            )
        } else {
            audioSource = nil
        }

        guard videoSource.hasVideo || videoSource.hasAudio || (audioSource?.hasAudio ?? false) else {
            throw ClipPipelineError.invalidArguments("\(videoURL.lastPathComponent) has no video or audio stream to reference in XML.")
        }

        let xml = try XMEMLExporter.export(
            plan: plan,
            videoSource: videoSource,
            audioSource: audioSource,
            layout: layout,
            sequenceName: sequenceName ?? state.name
        )

        try FileManager.default.createDirectory(at: safeDest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try xml.write(to: safeDest, atomically: true, encoding: .utf8)
        return safeDest
    }

    // MARK: - Formatting Helpers (Premiere Timecode, SRT, VTT)

    public static func formatPremiereTimecode(_ seconds: Double, fps: Double = 30.0) -> String {
        let tb = XMEMLTimebase(fps: fps)
        let totalFrames = tb.frames(for: seconds)
        let frames = totalFrames % tb.timebase
        let totalWholeSeconds = totalFrames / tb.timebase
        let secs = totalWholeSeconds % 60
        let mins = (totalWholeSeconds / 60) % 60
        let hours = totalWholeSeconds / 3600
        return String(format: "%02d:%02d:%02d:%02d", hours, mins, secs, frames)
    }

    public static func formatSRT(words: [TranscriptWord], maxWordsPerLine: Int = 5) -> String {
        let lines = groupWordsIntoCaptionLines(words: words, maxWordsPerLine: maxWordsPerLine)
        return lines.enumerated().map { idx, line in
            "\(idx + 1)\n\(formatSRTTimestamp(line.start)) --> \(formatSRTTimestamp(line.end))\n\(line.text)\n"
        }.joined(separator: "\n")
    }

    public static func formatVTT(words: [TranscriptWord], maxWordsPerLine: Int = 5) -> String {
        let lines = groupWordsIntoCaptionLines(words: words, maxWordsPerLine: maxWordsPerLine)
        let body = lines.map { line in
            "\(formatVTTTimestamp(line.start)) --> \(formatVTTTimestamp(line.end))\n\(line.text)\n"
        }.joined(separator: "\n")
        return "WEBVTT\n\n" + body
    }

    private static func formatSRTTimestamp(_ seconds: Double) -> String {
        let totalMs = max(0, Int((seconds * 1000.0).rounded()))
        let ms = totalMs % 1000
        let totalSec = totalMs / 1000
        let s = totalSec % 60
        let m = (totalSec / 60) % 60
        let h = totalSec / 3600
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }

    private static func formatVTTTimestamp(_ seconds: Double) -> String {
        formatSRTTimestamp(seconds).replacingOccurrences(of: ",", with: ".")
    }

    private static func groupWordsIntoCaptionLines(
        words: [TranscriptWord],
        maxWordsPerLine: Int
    ) -> [(start: Double, end: Double, text: String)] {
        let limit = max(1, maxWordsPerLine)
        var result: [(Double, Double, String)] = []
        var i = 0
        while i < words.count {
            let endIdx = min(words.count, i + limit)
            let chunk = words[i..<endIdx]
            if let first = chunk.first, let last = chunk.last {
                result.append((first.start, max(first.start + 0.1, last.end), chunk.map(\.text).joined(separator: " ")))
            }
            i = endIdx
        }
        return result
    }

    public static func sliceWords(_ words: [TranscriptWord], start: Double, end: Double) -> [TranscriptWord] {
        words.compactMap { w in
            guard w.end > start + 0.02, w.start < end - 0.02 else { return nil }
            let ns = max(0.0, w.start - start)
            let ne = min(end - start, max(ns + 0.04, w.end - start))
            return TranscriptWord(
                text: w.text,
                start: (ns * 1000).rounded() / 1000,
                end: (ne * 1000).rounded() / 1000,
                confidence: w.confidence
            )
        }
    }

    // MARK: - Scoring Engine Internals

    private struct SentenceSpan {
        let start: Double
        let end: Double
        let words: [TranscriptWord]
        let text: String
        let endsCleanly: Bool
    }

    private static func segmentIntoSentences(words: [TranscriptWord]) -> [SentenceSpan] {
        var spans: [SentenceSpan] = []
        var bucket: [TranscriptWord] = []

        func flush() {
            guard let first = bucket.first, let last = bucket.last else { return }
            let joined = bucket.map(\.text).joined(separator: " ")
            let trimmed = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanEnd = trimmed.hasSuffix(".") || trimmed.hasSuffix("?") || trimmed.hasSuffix("!")
            spans.append(SentenceSpan(
                start: first.start,
                end: last.end,
                words: bucket,
                text: joined,
                endsCleanly: cleanEnd
            ))
            bucket.removeAll()
        }

        for word in words {
            if let prev = bucket.last {
                let gap = word.start - prev.end
                let prevText = prev.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let endedSentence = prevText.hasSuffix(".") || prevText.hasSuffix("?") || prevText.hasSuffix("!")
                if endedSentence || gap >= 0.75 || bucket.count >= 28 {
                    flush()
                }
            }
            bucket.append(word)
        }
        flush()
        return spans
    }

    private static func evaluateCandidateWindows(
        sentences: [SentenceSpan],
        minDuration: Double,
        maxDuration: Double,
        energyProfile: [Int: Double]
    ) -> [(start: Double, end: Double, score: Double, reasons: [String], hook: String, title: String)] {
        guard !sentences.isEmpty else { return [] }
        let sortedEnergies = energyProfile.values.sorted()
        let medianEnergy = sortedEnergies.isEmpty ? -24.0 : sortedEnergies[sortedEnergies.count / 2]

        var candidates: [(Double, Double, Double, [String], String, String)] = []
        let idealCenter = min(maxDuration, max(minDuration, 42.0))

        for i in 0..<sentences.count {
            let winStart = sentences[i].start
            let leadingGap: Double = i == 0 ? 2.0 : max(0.0, sentences[i].start - sentences[i - 1].end)
            for j in i..<sentences.count {
                // Do not bridge a candidate clip across a major silence / topic break (>= 1.8s)
                if j > i {
                    let internalGap = sentences[j].start - sentences[j - 1].end
                    if internalGap >= 1.8 {
                        break
                    }
                }
                let winEnd = sentences[j].end
                let dur = winEnd - winStart
                if dur < minDuration { continue }
                if dur > maxDuration { break }

                let trailingGap: Double = (j == sentences.count - 1) ? 2.0 : max(0.0, sentences[j + 1].start - sentences[j].end)
                let slice = sentences[i...j]
                let allWords = slice.flatMap(\.words)
                guard !allWords.isEmpty else { continue }

                var score = 0.0
                var reasons: [String] = []

                // 1. Hook strength (first 3.5 seconds)
                let openingWords = allWords.filter { $0.start <= winStart + 3.5 }.map(\.text)
                let openingText = openingWords.joined(separator: " ")
                let openingLower = openingText.lowercased()
                var hookScore = 8.0
                if openingText.contains("?") || hasPrefixPhrase(openingLower, ["why ", "how ", "what ", "ever ", "have you", "do you", "did you"]) {
                    hookScore += 10.0
                    reasons.append("Strong question hook")
                }
                if containsNumberOrStat(openingLower) {
                    hookScore += 8.0
                    reasons.append("Concrete number/stat in opening")
                }
                if containsContrarianOrStoryTrigger(openingLower) {
                    hookScore += 8.0
                    reasons.append("Contrarian or story starter")
                }
                score += min(32.0, hookScore)

                // 2. Speaking density (words per second)
                let wps = Double(allWords.count) / max(1.0, dur)
                let densityScore: Double
                if wps >= 1.8 && wps <= 3.4 {
                    densityScore = 24.0
                    reasons.append("High-clarity speaking cadence")
                } else if wps >= 1.1 && wps <= 4.2 {
                    densityScore = 16.0
                } else {
                    densityScore = 8.0
                }
                score += densityScore

                // 3. Audio energy peak vs episode median
                let startSec = Int(floor(winStart))
                let endSec = Int(ceil(winEnd))
                let windowEnergies = (startSec...max(startSec, endSec)).compactMap { energyProfile[$0] }
                if !windowEnergies.isEmpty {
                    let peak = windowEnergies.max() ?? medianEnergy
                    let delta = peak - medianEnergy
                    let energyPts = max(6.0, min(22.0, 12.0 + delta * 1.5))
                    score += energyPts
                    if delta >= 2.5 {
                        reasons.append("Elevated audio energy peak")
                    }
                } else {
                    score += 12.0
                }

                // 4. Clean sentence closure, natural turn boundaries & duration sweet spot
                var closureScore = 0.0
                if sentences[j].endsCleanly {
                    closureScore += 8.0
                    reasons.append("Clean sentence closure")
                } else {
                    closureScore += 3.0
                }
                if leadingGap >= 0.8 && trailingGap >= 0.8 {
                    closureScore += 6.0
                    reasons.append("Self-contained turn boundaries")
                } else if leadingGap >= 0.8 || trailingGap >= 0.8 {
                    closureScore += 3.0
                }
                let dist = abs(dur - idealCenter) / max(10.0, maxDuration - minDuration)
                closureScore += max(2.0, 8.0 * (1.0 - min(1.0, dist)))
                score += min(22.0, closureScore)

                let hook = extractHookHeadline(from: sentences[i].text)
                let title = extractTitle(from: sentences[i].text, index: candidates.count + 1)
                candidates.append((winStart, winEnd, min(100.0, score), reasons, hook, title))
            }
        }
        return candidates
    }

    internal static func hasPrefixPhrase(_ lower: String, _ prefixes: [String]) -> Bool {
        prefixes.contains { lower.hasPrefix($0) }
    }

    internal static func containsNumberOrStat(_ lower: String) -> Bool {
        if lower.rangeOfCharacter(from: .decimalDigits) != nil { return true }
        let markers = ["three", "five", "ten", "hundred", "thousand", "million", "percent", "double", "half", "first", "second"]
        return markers.contains { lower.contains($0) }
    }

    internal static func containsContrarianOrStoryTrigger(_ lower: String) -> Bool {
        let triggers = [
            "most people", "the truth", "nobody", "stop ", "never ", "actually",
            "secret", "mistake", "biggest", "here's", "imagine", "turns out", "the reason", "story"
        ]
        return triggers.contains { lower.contains($0) }
    }

    private static func extractHookHeadline(from sentence: String) -> String {
        let cleaned = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = cleaned.split { $0.isWhitespace || $0.isNewline }.map(String.init)
        if pieces.count <= 9 { return cleaned }
        return pieces.prefix(9).joined(separator: " ") + "…"
    }

    private static func extractTitle(from sentence: String, index: Int) -> String {
        let cleaned = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = cleaned.split { $0.isWhitespace || $0.isNewline }.map(String.init)
        guard !pieces.isEmpty else { return "Clip \(index)" }
        let raw = pieces.prefix(6).joined(separator: " ")
        return raw.trimmingCharacters(in: CharacterSet(charactersIn: ",;:"))
    }

    // MARK: - FFmpeg Audio Analysis, Extraction, Mixing & Stills

    private func computeAudioEnergyProfile(for url: URL, duration: Double) -> [Int: Double] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let ffmpeg = runtime.resolve(.ffmpeg)
        guard ffmpeg.isAvailable, let ffmpegPath = ffmpeg.path else { return [:] }
        guard duration > 0, duration <= 14_400 else { return [:] }

        let out = executor.execute(
            executable: ffmpegPath,
            arguments: [
                "-hide_banner", "-nostats",
                "-i", url.path,
                "-af", "asegment=timestamps=1,astats=metadata=1:reset=1,ametadata=mode=print:key=lavfi.astats.Overall.RMS_level:file=-",
                "-f", "null", "-"
            ],
            workingDirectory: nil,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 20
        )
        // Also support simpler single-pass astats output parsing if asegment isn't available
        let text = out?.combinedOutput ?? ""
        return Self.parseAudioEnergyProfile(text)
    }

    public static func parseAudioEnergyProfile(_ output: String) -> [Int: Double] {
        var buckets: [Int: [Double]] = [:]
        var currentTime: Double = 0
        for line in output.split(separator: "\n") {
            let s = String(line)
            if let range = s.range(of: "pts_time:") {
                let tail = s[range.upperBound...].split(separator: " ").first.map(String.init) ?? ""
                if let t = Double(tail), t.isFinite {
                    currentTime = t
                }
            } else if let range = s.range(of: "RMS_level=") {
                let valStr = s[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if let db = Double(valStr), db.isFinite {
                    let sec = max(0, Int(floor(currentTime)))
                    buckets[sec, default: []].append(db)
                }
            }
        }
        var result: [Int: Double] = [:]
        for (sec, vals) in buckets where !vals.isEmpty {
            result[sec] = vals.reduce(0, +) / Double(vals.count)
        }
        return result
    }

    private func detectSilences(in sourceURL: URL, from start: Double, to end: Double) -> [(start: Double, end: Double)] {
        guard end > start + 0.03, FileManager.default.fileExists(atPath: sourceURL.path) else { return [] }
        let ffmpeg = runtime.resolve(.ffmpeg)
        guard ffmpeg.isAvailable, let ffmpegPath = ffmpeg.path else { return [] }

        let span = max(0.05, end - start)
        let out = executor.execute(
            executable: ffmpegPath,
            arguments: [
                "-hide_banner",
                "-ss", String(format: "%.3f", start),
                "-t", String(format: "%.3f", span),
                "-i", sourceURL.path,
                "-af", "silencedetect=noise=-35dB:d=0.04",
                "-f", "null", "-"
            ],
            workingDirectory: nil,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 15
        )
        guard let combined = out?.combinedOutput, !combined.isEmpty else { return [] }
        let relativeRanges = CatchEditEngine.parseFFmpegSilenceDetect(combined)
        var absolute = relativeRanges.map { (start: start + $0.start, end: start + $0.end) }

        // Handle trailing silence that runs all the way to the end of the probe window (no silence_end printed)
        if combined.contains("silence_start:") && absolute.isEmpty {
            let startRegex = try? NSRegularExpression(pattern: #"silence_start:\s*([0-9]+(?:\.[0-9]+)?)"#)
            let ns = NSRange(combined.startIndex..., in: combined)
            if let match = startRegex?.firstMatch(in: combined, range: ns),
               let r = Range(match.range(at: 1), in: combined),
               let relS = Double(combined[r]) {
                let absS = start + relS
                if end > absS + 0.02 {
                    absolute.append((start: absS, end: end))
                }
            }
        }
        return absolute
    }

    private func extractTrimmedClipMedia(
        sourceVideoPath: String,
        sourceAudioPath: String,
        start: Double,
        duration: Double,
        fps: Double,
        musicBedPath: String?,
        musicGainDB: Double,
        destinationURL: URL
    ) throws {
        let ffmpeg = runtime.resolve(.ffmpeg)
        let srcVideoURL = URL(fileURLWithPath: sourceVideoPath)
        guard FileManager.default.fileExists(atPath: srcVideoURL.path) else {
            throw ClipPipelineError.commandFailed("Source video does not exist: \(srcVideoURL.lastPathComponent)")
        }
        guard ffmpeg.isAvailable, let ffmpegPath = ffmpeg.path else {
            // Fallback for offline mock unit tests without ffmpeg
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.copyItem(at: srcVideoURL, to: destinationURL)
            return
        }

        let asset = AVURLAsset(url: srcVideoURL)
        let hasVideo = !asset.tracks(withMediaType: .video).isEmpty
        let hasAudioOnVideo = !asset.tracks(withMediaType: .audio).isEmpty
        let separateAudio = (sourceAudioPath != sourceVideoPath) && FileManager.default.fileExists(atPath: sourceAudioPath)
        let hasMusic = musicBedPath.map { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) } ?? false

        if !hasVideo {
            // Audio-only source or synthetic test stub without video track
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.copyItem(at: srcVideoURL, to: destinationURL)
            return
        }

        let fadeDur = min(0.015, max(0.005, duration * 0.1))
        let fadeOutStart = max(0.0, duration - fadeDur)
        let fpsInt = max(1, Int(fps.rounded()))
        let startStr = String(format: "%.4f", start)
        let durStr = String(format: "%.4f", duration)

        var args: [String] = ["-y", "-ss", startStr, "-t", durStr, "-i", sourceVideoPath]
        var voiceStreamLabel = "[0:a]"
        var nextInputIndex = 1

        if separateAudio {
            args.append(contentsOf: ["-ss", startStr, "-t", durStr, "-i", sourceAudioPath])
            voiceStreamLabel = "[\(nextInputIndex):a]"
            nextInputIndex += 1
        }

        var musicInputIndex: Int? = nil
        if hasMusic, let musicPath = musicBedPath {
            args.append(contentsOf: ["-stream_loop", "-1", "-t", durStr, "-i", musicPath])
            musicInputIndex = nextInputIndex
            nextInputIndex += 1
        }

        let hasVoice = separateAudio || hasAudioOnVideo
        let videoFilter = "[0:v]fps=\(fpsInt),setpts=PTS-STARTPTS[outv]"
        if hasVoice {
            if let musicIdx = musicInputIndex {
                let gainStr = String(format: "%.1fdB", musicGainDB)
                let filter = """
                \(videoFilter);\
                \(voiceStreamLabel)asetpts=PTS-STARTPTS,aresample=48000:async=1:first_pts=0,aformat=sample_rates=48000:channel_layouts=stereo,afade=t=in:st=0:d=\(String(format: "%.3f", fadeDur)),afade=t=out:st=\(String(format: "%.3f", fadeOutStart)):d=\(String(format: "%.3f", fadeDur)),asplit=2[voice_mix][voice_sc];\
                [\(musicIdx):a]asetpts=PTS-STARTPTS,aformat=sample_rates=48000:channel_layouts=stereo,volume=\(gainStr)[music_lvl];\
                [music_lvl][voice_sc]sidechaincompress=threshold=0.04:ratio=6:attack=20:release=250[music_ducked];\
                [voice_mix][music_ducked]amix=inputs=2:duration=first:dropout_transition=0.2,alimiter=limit=0.95[outa]
                """
                args.append(contentsOf: [
                    "-filter_complex", filter,
                    "-map", "[outv]", "-map", "[outa]"
                ])
            } else {
                let filter = "\(videoFilter);\(voiceStreamLabel)asetpts=PTS-STARTPTS,aresample=48000:async=1:first_pts=0,aformat=sample_rates=48000:channel_layouts=stereo,afade=t=in:st=0:d=\(String(format: "%.3f", fadeDur)),afade=t=out:st=\(String(format: "%.3f", fadeOutStart)):d=\(String(format: "%.3f", fadeDur))[outa]"
                args.append(contentsOf: [
                    "-filter_complex", filter,
                    "-map", "[outv]", "-map", "[outa]"
                ])
            }
            args.append(contentsOf: [
                "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
                "-bf", "0",
                "-g", String(fpsInt), "-keyint_min", String(fpsInt), "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-ar", "48000", "-b:a", "192k",
                "-movflags", "+faststart",
                destinationURL.path
            ])
        } else {
            args.append(contentsOf: [
                "-filter_complex", videoFilter,
                "-map", "[outv]", "-an",
                "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
                "-bf", "0",
                "-g", String(fpsInt), "-keyint_min", String(fpsInt), "-pix_fmt", "yuv420p",
                "-movflags", "+faststart",
                destinationURL.path
            ])
        }

        let proc = executor.execute(
            executable: ffmpegPath,
            arguments: args,
            workingDirectory: nil,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 180
        )
        guard let proc, proc.exitCode == 0, FileManager.default.fileExists(atPath: destinationURL.path) else {
            let detail = proc?.combinedOutput.prefix(500) ?? "ffmpeg failed to launch"
            throw ClipPipelineError.commandFailed("Failed to extract clip segment: \(detail)")
        }
    }

    private func stitchBrandStingsIfConfigured(
        mainVideoPath: String,
        introPath: String?,
        outroPath: String?,
        width: Int,
        height: Int,
        fps: Double
    ) -> Double? {
        let validIntro = introPath.flatMap { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        let validOutro = outroPath.flatMap { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        guard validIntro != nil || validOutro != nil else { return nil }

        let ffmpeg = runtime.resolve(.ffmpeg)
        guard ffmpeg.isAvailable, let ffmpegPath = ffmpeg.path else { return nil }

        var segmentPaths: [String] = []
        if let validIntro { segmentPaths.append(validIntro) }
        segmentPaths.append(mainVideoPath)
        if let validOutro { segmentPaths.append(validOutro) }

        let fpsInt = max(1, Int(fps.rounded()))
        var args: [String] = ["-y", "-hide_banner", "-loglevel", "error"]
        var filterParts: [String] = []
        var concatInputs: [String] = []
        var inputIdx = 0

        for (segIdx, segPath) in segmentPaths.enumerated() {
            let url = URL(fileURLWithPath: segPath)
            let asset = AVURLAsset(url: url)
            let hasAudio = !asset.tracks(withMediaType: .audio).isEmpty
            let dur = max(0.2, CMTimeGetSeconds(asset.duration))
            args.append(contentsOf: ["-i", segPath])
            let vIdx = inputIdx
            inputIdx += 1

            filterParts.append("[\(vIdx):v]scale=\(width):\(height):force_original_aspect_ratio=decrease,pad=\(width):\(height):(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps=\(fpsInt),setpts=PTS-STARTPTS,format=yuv420p[v\(segIdx)]")
            if hasAudio {
                filterParts.append("[\(vIdx):a]asetpts=PTS-STARTPTS,aresample=48000:async=1:first_pts=0,aformat=sample_rates=48000:channel_layouts=stereo[a\(segIdx)]")
            } else {
                args.append(contentsOf: ["-f", "lavfi", "-t", String(format: "%.3f", dur), "-i", "anullsrc=r=48000:cl=stereo"])
                let sIdx = inputIdx
                inputIdx += 1
                filterParts.append("[\(sIdx):a]asetpts=PTS-STARTPTS,aformat=sample_rates=48000:channel_layouts=stereo[a\(segIdx)]")
            }
            concatInputs.append("[v\(segIdx)][a\(segIdx)]")
        }

        filterParts.append("\(concatInputs.joined())concat=n=\(segmentPaths.count):v=1:a=1[outv][outa]")

        let mainURL = URL(fileURLWithPath: mainVideoPath)
        let tempOut = mainURL.deletingLastPathComponent().appendingPathComponent(".stitched-\(mainURL.lastPathComponent)")
        try? FileManager.default.removeItem(at: tempOut)

        args.append(contentsOf: [
            "-filter_complex", filterParts.joined(separator: ";"),
            "-map", "[outv]", "-map", "[outa]",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
            "-bf", "0",
            "-g", String(fpsInt), "-keyint_min", String(fpsInt), "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-ar", "48000", "-b:a", "192k", "-movflags", "+faststart",
            tempOut.path
        ])

        guard let proc = executor.execute(
            executable: ffmpegPath,
            arguments: args,
            workingDirectory: nil,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 180
        ), proc.exitCode == 0, FileManager.default.fileExists(atPath: tempOut.path) else {
            try? FileManager.default.removeItem(at: tempOut)
            return nil
        }

        do {
            try FileManager.default.removeItem(at: mainURL)
            try FileManager.default.moveItem(at: tempOut, to: mainURL)
            let newAsset = AVURLAsset(url: mainURL)
            let newDur = CMTimeGetSeconds(newAsset.duration)
            return (newDur.isFinite && newDur > 0) ? newDur : nil
        } catch {
            try? FileManager.default.removeItem(at: tempOut)
            return nil
        }
    }

    private func extractVerificationStills(
        renderedMP4Path: String,
        duration: Double,
        inspectDir: URL
    ) -> [String] {
        let ffmpeg = runtime.resolve(.ffmpeg)
        guard ffmpeg.isAvailable, let ffmpegPath = ffmpeg.path,
              FileManager.default.fileExists(atPath: renderedMP4Path) else {
            return []
        }
        try? FileManager.default.createDirectory(at: inspectDir, withIntermediateDirectories: true)

        let checkpoints: [(name: String, time: Double)] = [
            ("still-01-hook.png", min(1.0, max(0.2, duration * 0.2))),
            ("still-02-caption-mid.png", max(0.3, duration * 0.5)),
            ("still-03-closing.png", max(0.4, duration - 0.8))
        ]
        var paths: [String] = []
        for cp in checkpoints {
            let outURL = inspectDir.appendingPathComponent(cp.name)
            let proc = executor.execute(
                executable: ffmpegPath,
                arguments: [
                    "-y", "-hide_banner", "-loglevel", "error",
                    "-ss", String(format: "%.3f", cp.time),
                    "-i", renderedMP4Path,
                    "-frames:v", "1",
                    outURL.path
                ],
                workingDirectory: nil,
                environment: runtime.subprocessEnvironment(),
                timeoutSeconds: 20
            )
            if proc?.exitCode == 0, FileManager.default.fileExists(atPath: outURL.path) {
                paths.append(outURL.path)
            }
        }
        return paths
    }

    // MARK: - Formatting Utilities

    private func round3(_ v: Double) -> Double {
        (v * 1000.0).rounded() / 1000.0
    }

    private static func escapeCSV(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private static func escapeMarkdownCell(_ value: String) -> String {
        value.replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
