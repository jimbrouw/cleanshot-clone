import Foundation

// MARK: - Durable 6-Stage Project Pipeline Checkpoints

public enum StudioPipelineStageID: String, Codable, CaseIterable, Identifiable, Sendable {
    case ingest
    case style
    case storyboard
    case sound
    case qa
    case review

    public var id: String { rawValue }

    public var stepNumber: Int {
        switch self {
        case .ingest: return 1
        case .style: return 2
        case .storyboard: return 3
        case .sound: return 4
        case .qa: return 5
        case .review: return 6
        }
    }

    public var shortTitle: String {
        switch self {
        case .ingest: return "Intake"
        case .style: return "Style & Crops"
        case .storyboard: return "Storyboard"
        case .sound: return "Compose & Sound"
        case .qa: return "4-Layer QA"
        case .review: return "Ready"
        }
    }

    public var homePillTitle: String {
        switch self {
        case .ingest: return "Ingest"
        case .style: return "Style"
        case .storyboard: return "Storyboard"
        case .sound: return "Sound"
        case .qa: return "QA"
        case .review: return "Review"
        }
    }

    public var symbol: String {
        switch self {
        case .ingest: return "tray.and.arrow.down"
        case .style: return "swatchpalette"
        case .storyboard: return "rectangle.3.group"
        case .sound: return "waveform.badge.plus"
        case .qa: return "checkmark.shield"
        case .review: return "sparkles.tv"
        }
    }

    /// Corresponding `editor.py` stage key (`ingest`, `style`, `edit`, `sound`, `qa`, `review`).
    public var editorPyKey: String {
        self == .storyboard ? "edit" : rawValue
    }
}

public enum StudioStageState: String, Codable, Equatable, Sendable {
    case pending
    case running
    case complete
    case skipped
    case stale
    case failed
}

public struct StudioStageSnapshot: Codable, Identifiable, Equatable, Sendable {
    public let stage: StudioPipelineStageID
    public let status: StudioStageState
    public let detail: String?
    public let artifacts: [String]

    public var id: String { stage.rawValue }

    public init(
        stage: StudioPipelineStageID,
        status: StudioStageState,
        detail: String? = nil,
        artifacts: [String] = []
    ) {
        self.stage = stage
        self.status = status
        self.detail = detail
        self.artifacts = artifacts
    }
}

public struct StudioProjectSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let sourceVideoURL: URL
    public let projectDir: URL
    public let lane: String
    public let brandKitID: String?
    public let referenceReel: String?
    public let stages: [StudioStageSnapshot]
    public let currentVersion: String?
    public let qaVerdict: String?
    public let openNotesCount: Int
    public let updatedAt: Date
    public let hasMultiStream: Bool

    public var completedStageCount: Int {
        stages.filter { $0.status == .complete || $0.status == .skipped }.count
    }

    public var nextStage: StudioPipelineStageID? {
        stages.first { $0.status != .complete && $0.status != .skipped }?.stage
    }
}

public struct ReferenceReelRecord: Codable, Equatable, Sendable {
    public var source: String
    public var styleGuidePath: String?
    public var updatedAt: Date

    public init(source: String, styleGuidePath: String? = nil, updatedAt: Date = Date()) {
        self.source = source
        self.styleGuidePath = styleGuidePath
        self.updatedAt = updatedAt
    }
}

// MARK: - Checkpoint Reader (Synced with .catch-edit/ & editor.py project status)

public enum ProjectStageReader {
    public static func referenceReelURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("reference-reel.json")
    }

    public static func loadReferenceReel(in projectDir: URL) -> ReferenceReelRecord? {
        let url = referenceReelURL(in: projectDir)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ReferenceReelRecord.self, from: data)
    }

    public static func saveReferenceReel(_ record: ReferenceReelRecord, in projectDir: URL) throws {
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(record).write(to: referenceReelURL(in: projectDir), options: .atomic)
    }

    /// Reads the 6-stage pipeline checkpoints by combining `project.json` (or `editor.py project status --json`)
    /// with live `.catch-edit/` sidecar artifacts (`catch-edit-state.json`, `STYLE-GUIDE.md`, `storyboard.json`,
    /// `renders/`, `qa/`, `review/`).
    public static func readStages(
        in projectDir: URL,
        invokeEditorPy: Bool = false,
        runtime: VideoEditingRuntime = LocalMacVideoEditingRuntime.shared,
        executor: EditCommandExecutor = ProcessEditCommandExecutor()
    ) -> [StudioStageSnapshot] {
        let fm = FileManager.default
        let projectJSONURL = projectDir.appendingPathComponent("project.json")

        // 1. Optional live `editor.py project status --json` assessment
        var editorStagesByKey: [String: (status: StudioStageState, reasons: [String], artifacts: [String])] = [:]
        if invokeEditorPy && fm.fileExists(atPath: projectJSONURL.path),
           let parsed = queryEditorPyStatus(projectDir: projectDir, runtime: runtime, executor: executor) {
            editorStagesByKey = parsed
        } else if fm.fileExists(atPath: projectJSONURL.path),
                  let data = try? Data(contentsOf: projectJSONURL),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let stagesMap = raw["stages"] as? [String: Any] {
            for (key, value) in stagesMap {
                guard let dict = value as? [String: Any],
                      let rawStatus = dict["status"] as? String else { continue }
                let mapped = mapEditorStatus(rawStatus)
                let artifacts = (dict["artifacts"] as? [[String: Any]])?.compactMap { $0["path"] as? String } ?? []
                let reason = dict["reason"] as? String
                editorStagesByKey[key] = (mapped, reason.map { [$0] } ?? [], artifacts)
            }
        }

        // 2. Inspect .catch-edit sidecar artifacts for deterministic live inference
        let stateURL = CatchEditEngine.stateFileURL(in: projectDir)
        let state: CatchEditProjectState? = {
            guard fm.fileExists(atPath: stateURL.path),
                  let data = try? Data(contentsOf: stateURL) else { return nil }
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            return try? dec.decode(CatchEditProjectState.self, from: data)
        }()

        let hasSourceTranscript = fm.fileExists(atPath: CatchEditEngine.sourceTranscriptURL(in: projectDir).path)
        let styleGuidePath = projectDir.appendingPathComponent("STYLE-GUIDE.md").path
        let hasStyleGuide = fm.fileExists(atPath: styleGuidePath)
        let refReel = loadReferenceReel(in: projectDir)
        let storyboardURL = CatchEditEngine.compositionDirURL(in: projectDir).appendingPathComponent("storyboard.json")
        let hasStoryboard = fm.fileExists(atPath: storyboardURL.path)
        let hasComposition = fm.fileExists(atPath: CatchEditEngine.compositionDirURL(in: projectDir).appendingPathComponent("index.html").path)
        let renderFiles = ((try? fm.contentsOfDirectory(at: CatchEditEngine.rendersDirURL(in: projectDir), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "mp4" }
        let hasRender = !renderFiles.isEmpty || !(state?.versions.isEmpty ?? true)
        let qaDirs = ((try? fm.contentsOfDirectory(at: CatchEditEngine.qaDirURL(in: projectDir), includingPropertiesForKeys: nil)) ?? [])
        let hasQA = qaDirs.contains { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("qa-report.json").path)
        } || (state?.versions.contains(where: { $0.qa_verdict != nil }) ?? false)
        let hasReview = fm.fileExists(atPath: CatchEditEngine.reviewDirURL(in: projectDir).appendingPathComponent("index.html").path)
            || (state?.versions.contains(where: { $0.review_url != nil }) ?? false)
        let openNotes = RevisionLedgerStore.load(in: projectDir).notes.filter { $0.status == .open }.count
        let projectMemory = ProjectMemoryStore.load(in: projectDir)
        let hasCutBriefOrSkipped = projectMemory.hasCutBriefOrSkipped

        func resolved(for stage: StudioPipelineStageID) -> StudioStageSnapshot {
            let pyInfo = editorStagesByKey[stage.editorPyKey]
            // Honor explicit running/failed/stale/complete from editor.py first
            if let pyInfo, [.running, .failed, .stale, .complete].contains(pyInfo.status) {
                return StudioStageSnapshot(
                    stage: stage,
                    status: pyInfo.status,
                    detail: pyInfo.reasons.first,
                    artifacts: pyInfo.artifacts
                )
            }

            switch stage {
            case .ingest:
                if (state != nil || hasSourceTranscript) && hasCutBriefOrSkipped {
                    let briefLabel = projectMemory.cutBrief != nil ? "Brief ready" : "Brief skipped"
                    let detail = hasSourceTranscript ? "\(briefLabel) · transcribed" : "\(briefLabel) · initialized"
                    return StudioStageSnapshot(stage: stage, status: .complete, detail: detail)
                }
                if state != nil || hasSourceTranscript {
                    return StudioStageSnapshot(stage: stage, status: .pending, detail: "Awaiting Cut Brief")
                }
                return StudioStageSnapshot(stage: stage, status: .pending, detail: "Awaiting intake")

            case .style:
                if hasStyleGuide {
                    return StudioStageSnapshot(stage: stage, status: .complete, detail: "STYLE-GUIDE.md ready", artifacts: [styleGuidePath])
                }
                if let kitID = state?.brandKitID, !kitID.isEmpty {
                    let crop = state?.framing.cropMode ?? "default"
                    return StudioStageSnapshot(stage: stage, status: .complete, detail: "Brand \(kitID) · \(crop)")
                }
                if let ref = refReel, !ref.source.isEmpty {
                    return StudioStageSnapshot(stage: stage, status: .pending, detail: "Reference reel queued")
                }
                if pyInfo?.status == .skipped {
                    return StudioStageSnapshot(stage: stage, status: .skipped, detail: "House defaults")
                }
                return StudioStageSnapshot(stage: stage, status: .pending, detail: "Select brand & crop")

            case .storyboard:
                let beatCount = (state?.callouts.count ?? 0) + (state?.motionGraphics.count ?? 0) + (state?.layoutSegments.count ?? 0)
                if hasStoryboard && (beatCount > 0 || hasRender) {
                    return StudioStageSnapshot(stage: stage, status: .complete, detail: beatCount > 0 ? "\(beatCount) beat(s)" : "Storyboard ready")
                }
                if hasComposition && hasSourceTranscript {
                    return StudioStageSnapshot(stage: stage, status: .complete, detail: "Composition ready")
                }
                return StudioStageSnapshot(stage: stage, status: .pending, detail: "Plan beats & cuts")

            case .sound:
                if hasRender {
                    return StudioStageSnapshot(stage: stage, status: .complete, detail: "\(max(renderFiles.count, state?.versions.count ?? 0)) render(s)")
                }
                if pyInfo?.status == .skipped {
                    return StudioStageSnapshot(stage: stage, status: .skipped, detail: "Original audio")
                }
                return StudioStageSnapshot(stage: stage, status: .pending, detail: "Compose & mix")

            case .qa:
                if hasQA {
                    let verdict = state?.versions.last?.qa_verdict ?? "Checked"
                    return StudioStageSnapshot(stage: stage, status: .complete, detail: verdict)
                }
                return StudioStageSnapshot(stage: stage, status: .pending, detail: "4-layer video-qa")

            case .review:
                if openNotes > 0 {
                    return StudioStageSnapshot(stage: stage, status: .stale, detail: "\(openNotes) open note(s)")
                }
                if hasReview || (hasRender && hasQA) {
                    return StudioStageSnapshot(stage: stage, status: .complete, detail: hasReview ? "Canvas ready" : "Ready to deliver")
                }
                return StudioStageSnapshot(stage: stage, status: .pending, detail: "Review & deliver")
            }
        }

        return StudioPipelineStageID.allCases.map(resolved(for:))
    }

    private static func mapEditorStatus(_ raw: String) -> StudioStageState {
        switch raw.lowercased() {
        case "complete": return .complete
        case "skipped": return .skipped
        case "running": return .running
        case "failed": return .failed
        case "stale", "blocked": return .stale
        default: return .pending
        }
    }

    private static func queryEditorPyStatus(
        projectDir: URL,
        runtime: VideoEditingRuntime,
        executor: EditCommandExecutor
    ) -> [String: (status: StudioStageState, reasons: [String], artifacts: [String])]? {
        let py = runtime.resolve(.python3)
        let toolkit = runtime.resolve(.toolkit)
        guard py.isAvailable, let pyPath = py.path, toolkit.isAvailable, let tkPath = toolkit.path else {
            return nil
        }
        let editorPy = URL(fileURLWithPath: tkPath).appendingPathComponent("tools/editor/editor.py").path
        guard FileManager.default.fileExists(atPath: editorPy) else { return nil }

        guard let out = executor.execute(
            executable: pyPath,
            arguments: [editorPy, "project", "status", projectDir.path, "--json"],
            workingDirectory: projectDir,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 8
        ), out.exitCode == 0,
              let data = out.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stages = json["stages"] as? [[String: Any]] else {
            return nil
        }

        var mapped: [String: (status: StudioStageState, reasons: [String], artifacts: [String])] = [:]
        for item in stages {
            guard let id = item["id"] as? String,
                  let statusRaw = item["status"] as? String else { continue }
            let reasons = item["reasons"] as? [String] ?? []
            let artifacts = (item["artifacts"] as? [[String: Any]])?.compactMap { $0["path"] as? String } ?? []
            mapped[id] = (mapEditorStatus(statusRaw), reasons, artifacts)
        }
        return mapped
    }

    /// Builds a recent projects list from `HistoryStore` video takes synced with their `.catch-edit/` sidecars.
    public static func recentVideoProjects(
        historyStore: HistoryStore = .shared,
        limit: Int = 24
    ) -> [StudioProjectSummary] {
        let rawItems = historyStore.videoTakes(limit: limit * 2)
        var seenSources = Set<String>()
        var results: [StudioProjectSummary] = []

        for item in rawItems {
            let fileURL = URL(fileURLWithPath: item.filePath).standardizedFileURL
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            // Skip duplicate rendered MP4 entries inside `.catch-edit/renders/` when the raw source take is listed
            if fileURL.path.contains(".catch-edit/renders/") {
                continue
            }
            guard seenSources.insert(fileURL.path).inserted else { continue }

            let projectDir: URL = {
                if let p = item.projectPath, !p.isEmpty {
                    return URL(fileURLWithPath: p, isDirectory: true).standardizedFileURL
                }
                return CatchEditEngine.defaultProjectDirectory(for: fileURL)
            }()

            let stateURL = CatchEditEngine.stateFileURL(in: projectDir)
            let state: CatchEditProjectState? = {
                guard FileManager.default.fileExists(atPath: stateURL.path),
                      let data = try? Data(contentsOf: stateURL) else { return nil }
                let dec = JSONDecoder()
                dec.dateDecodingStrategy = .iso8601
                return try? dec.decode(CatchEditProjectState.self, from: data)
            }()

            let stages = readStages(in: projectDir, invokeEditorPy: false)
            let versions = historyStore.editedVersions(forSourceTakePath: fileURL.path)
            let latestVersion = versions.last?.version ?? state?.versions.last?.version
            let latestQA = versions.last?.qaVerdict ?? state?.versions.last?.qa_verdict
            let ref = loadReferenceReel(in: projectDir)?.source
            let openNotes = RevisionLedgerStore.load(in: projectDir).notes.filter { $0.status == .open }.count
            let bundle = TakeReviewWindowController.discoverBundle(for: fileURL)

            results.append(StudioProjectSummary(
                id: fileURL.path,
                title: state?.name ?? item.title,
                sourceVideoURL: fileURL,
                projectDir: projectDir,
                lane: state?.lane ?? SkillLaneID.autoFullEdit.rawValue,
                brandKitID: state?.brandKitID,
                referenceReel: ref,
                stages: stages,
                currentVersion: latestVersion,
                qaVerdict: latestQA,
                openNotesCount: openNotes,
                updatedAt: state?.updatedAt ?? item.createdAt,
                hasMultiStream: bundle.hasMultipleAssets
            ))

            if results.count >= limit { break }
        }

        return results.sorted { $0.updatedAt > $1.updatedAt }
    }
}
