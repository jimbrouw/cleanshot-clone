import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Video Studio UX v2: Skill Lanes, In-App Agent Runner, Revision Ledger, Transcript & Delivery

public extension HyperFramesEditController {
    var resolvedProjectDir: URL {
        activeProjectDir ?? CatchEditEngine.defaultProjectDirectory(for: bundle.primaryVideoURL)
    }

    var activeVersionLabel: String {
        activeEditedVersion?.version ?? "raw"
    }

    var activeBrandKit: BrandKit? {
        brandKits.first { $0.slug == selectedBrandKitSlug }
    }

    var availableAgentCLIs: [ResolvedRuntimeTool] {
        runtime.availableAgentCLIs()
    }

    var resolvedAgentCLI: ResolvedRuntimeTool? {
        runtime.preferredAgentCLI(preferred: preferredAgentCLI)
    }

    var openRevisionNotes: [RevisionLedgerNote] {
        revisionLedger.notes.filter { $0.status == .open }
    }

    func applyLaunchOptions(
        lane: SkillLaneID? = nil,
        brandKitSlug: String? = nil,
        referenceReel: String? = nil
    ) {
        if let lane {
            selectedSkillLane = lane
            targetAspectRatio = SkillLaneCatalog.lane(for: lane).recommendedAspectRatio
        }
        if let brandKitSlug, !brandKitSlug.isEmpty {
            selectedBrandKitSlug = brandKitSlug
        }
        if let referenceReel, !referenceReel.isEmpty {
            referenceReelInput = referenceReel
        }
        refreshStudioWorkspaceState()
    }

    func refreshStudioWorkspaceState() {
        let kits = BrandKitStore.shared.listKits(seedStarterIfEmpty: true)
        brandKits = kits
        let projectDir = resolvedProjectDir

        if let loadedState = try? engine.loadState(in: projectDir) {
            projectState = loadedState
            activeProjectDir = projectDir
            if let kitID = loadedState.brandKitID, kits.contains(where: { $0.slug == kitID }) {
                selectedBrandKitSlug = kitID
            }
            if let crop = loadedState.framing.cropMode, !crop.isEmpty {
                selectedCropMode = crop
            }
            if !loadedState.framing.aspectRatio.isEmpty {
                targetAspectRatio = loadedState.framing.aspectRatio
            }
            let matchedLane = SkillLaneCatalog.lane(matchingRawID: loadedState.lane)
            if loadedState.lane != "hyperframes" {
                selectedSkillLane = matchedLane.id
            }
        }
        if selectedBrandKitSlug.isEmpty || !kits.contains(where: { $0.slug == selectedBrandKitSlug }) {
            selectedBrandKitSlug = kits.first?.slug ?? ""
        }

        if referenceReelInput.isEmpty, let savedRef = ProjectStageReader.loadReferenceReel(in: projectDir) {
            referenceReelInput = savedRef.source
        }

        // Load EDL
        let edlURL = CatchEditEngine.edlFileURL(in: projectDir)
        if FileManager.default.fileExists(atPath: edlURL.path),
           let data = try? Data(contentsOf: edlURL),
           let decoded = try? JSONDecoder().decode(CatchEDLFile.self, from: data) {
            edl = decoded
        } else {
            edl = nil
        }

        // Load source & output word transcripts (falling back to Catch .catch-captions.json if present)
        let sourceTxURL = CatchEditEngine.sourceTranscriptURL(in: projectDir)
        if let doc = try? engine.loadTranscript(at: sourceTxURL), !doc.words.isEmpty {
            sourceWords = doc.words
        } else if let cues = TakeCaptions.load(for: bundle.primaryVideoURL), !cues.isEmpty {
            sourceWords = CatchEditEngine.expandCuesToWords(cues)
        } else {
            sourceWords = []
        }

        let outputTxURL = CatchEditEngine.outputTranscriptURL(in: projectDir)
        if let data = try? Data(contentsOf: outputTxURL),
           let words = try? JSONDecoder().decode([TranscriptWord].self, from: data),
           !words.isEmpty {
            outputWords = words
        } else {
            outputWords = sourceWords
        }

        // Load bidirectional revision-ledger.json & project-memory.json & clips-plan.json approval count
        revisionLedger = RevisionLedgerStore.load(in: projectDir)
        projectMemory = ProjectMemoryStore.load(in: projectDir)
        let clipPipe = ClipPipelineEngine(runtime: runtime, editEngine: engine)
        if let plan = try? clipPipe.loadClipPlan(in: projectDir) {
            approvedClipCountForXML = plan.clips.filter(\.approved).count
        } else {
            approvedClipCountForXML = 0
        }

        // Load Storyboard Beats + Editor's Summary Notes + QA Report + 6-stage checkpoints
        storyboardBeats = StudioReviewArtifactsLoader.loadBeats(in: projectDir, state: projectState)
        editorSummaryNotes = StudioReviewArtifactsLoader.buildEditorSummaryNotes(
            in: projectDir,
            state: projectState,
            edl: edl,
            openNotesCount: openRevisionNotes.count,
            qaVerdict: activeQAVerdict
        )
        refreshParsedQAReport()
        stageSnapshots = ProjectStageReader.readStages(in: projectDir, invokeEditorPy: false)
    }

    func refreshParsedQAReport() {
        if let reportPath = activeQAReportPath {
            parsedQAReport = StudioReviewArtifactsLoader.loadQAReport(at: reportPath, version: activeVersionLabel)
            return
        }
        // Check latest QA folder inside .catch-edit/qa/
        let qaDir = CatchEditEngine.qaDirURL(in: resolvedProjectDir)
        if let entries = try? FileManager.default.contentsOfDirectory(at: qaDir, includingPropertiesForKeys: nil) {
            for candidate in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
                let report = candidate.appendingPathComponent("qa-report.json")
                if FileManager.default.fileExists(atPath: report.path) {
                    parsedQAReport = StudioReviewArtifactsLoader.loadQAReport(at: report.path, version: candidate.lastPathComponent)
                    return
                }
            }
        }
        parsedQAReport = nil
    }

    // MARK: - Direct In-App Agent Execution (`Run Skill Edit`)

    func buildCurrentSkillPrompt(
        projectDir: URL,
        isRevisionRound: Bool = false,
        revisionFrameGrabPaths: [String: String] = [:]
    ) -> String {
        let lane = SkillLaneCatalog.lane(for: selectedSkillLane)
        let toolkitRoot = runtime.resolve(.toolkit).path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let ref = referenceReelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let ctx = SkillEditPromptContext(
            lane: lane,
            takeURL: bundle.primaryVideoURL,
            projectDir: projectDir,
            toolkitRoot: toolkitRoot,
            brandKit: activeBrandKit,
            referenceReel: ref.isEmpty ? nil : ref,
            cropMode: selectedCropMode,
            aspectRatio: targetAspectRatio,
            customInstructions: customInstructions,
            openRevisionNotes: openRevisionNotes,
            isRevisionRound: isRevisionRound,
            revisionFrameGrabPaths: revisionFrameGrabPaths,
            projectMemory: projectMemory,
            pythonExecutablePath: {
                let python = runtime.resolve(.python3)
                return python.isAvailable ? python.path : nil
            }()
        )
        return SkillLaneCatalog.buildStructuredPrompt(context: ctx)
    }

    // MARK: - Project Memory & Cut Brief Helpers

    func suggestedCutBriefForWorkspace() -> CutBrief {
        let txDoc = sourceWords.isEmpty ? nil : CatchTranscriptDocument(
            engine: "workspace",
            language: "en",
            sourceAudioPath: bundle.primaryVideoURL.path,
            words: sourceWords
        )
        let dur = projectState?.sourceDuration ?? (sourceWords.last?.end ?? 0)
        return CutBriefQuestionGenerator.suggestedCutBrief(
            memory: projectMemory,
            transcript: txDoc,
            brandKit: activeBrandKit,
            sourceDuration: dur
        )
    }

    func topTranscriptTopicOptions() -> [String] {
        CutBriefQuestionGenerator.extractTopNGrams(from: sourceWords, limit: 8)
    }

    func saveProjectBrief(_ brief: String) {
        do {
            projectMemory = try ProjectMemoryStore.setBrief(brief, in: resolvedProjectDir)
            refreshStudioWorkspaceState()
            appendLog("Saved project brief to project-memory.json.")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func addProjectNote(_ text: String, source: ProjectNoteSource = .user) {
        do {
            projectMemory = try ProjectMemoryStore.appendNote(text: text, source: source, in: resolvedProjectDir)
            refreshStudioWorkspaceState()
            appendLog("Added project note.")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func addProjectReferenceLink(url: String, title: String? = nil) {
        do {
            projectMemory = try ProjectMemoryStore.addReferenceLink(url: url, title: title, in: resolvedProjectDir)
            refreshStudioWorkspaceState()
            appendLog("Saved reference link: \(url)")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func removeProjectReferenceLink(url: String) {
        do {
            projectMemory = try ProjectMemoryStore.removeReferenceLink(url: url, in: resolvedProjectDir)
            refreshStudioWorkspaceState()
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func saveCutBrief(_ cutBrief: CutBrief) {
        do {
            projectMemory = try ProjectMemoryStore.setCutBrief(cutBrief, in: resolvedProjectDir)
            refreshStudioWorkspaceState()
            appendLog("Saved Cut Brief (\(cutBrief.platform.rawValue), \(cutBrief.targetClipCount) clips, \(cutBrief.tone.rawValue)).")
            jobState = .completed("Cut Brief saved — Intake complete.")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func skipCutBrief() {
        do {
            projectMemory = try ProjectMemoryStore.markCutBriefSkipped(in: resolvedProjectDir)
            refreshStudioWorkspaceState()
            appendLog("Skipped Cut Brief — Intake marked complete.")
            jobState = .completed("Cut Brief skipped.")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    @discardableResult
    func copyPromptForExternalIDE(isRevisionRound: Bool = false) -> String {
        let projectDir = resolvedProjectDir
        let prompt = buildCurrentSkillPrompt(projectDir: projectDir, isRevisionRound: isRevisionRound)
        lastMCPPrompt = prompt
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        appendLog("Copied structured \(SkillLaneCatalog.lane(for: selectedSkillLane).title) prompt to clipboard.")
        jobState = .completed("Prompt copied for external IDE (\(SkillLaneCatalog.lane(for: selectedSkillLane).title)).")
        return prompt
    }

    func startSkillEdit(
        enableBridgeAndSelect: Bool = true,
        localAgentCommandOverride: [String]? = nil
    ) {
        guard !jobState.isRunning else { return }
        let token = UUID()
        jobToken = token
        cancellableExecutor?.resetCancellation()
        jobLogs.removeAll()
        let lane = SkillLaneCatalog.lane(for: selectedSkillLane)
        jobState = .running(title: lane.title, step: "Initializing project & skill context…", progress: 0.12)
        appendLog("Starting in-app Skill Edit: \(lane.title) (\(lane.primarySkillSlug))")

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executeSkillEdit(
                lane: lane,
                isRevisionRound: false,
                enableBridgeAndSelect: enableBridgeAndSelect,
                localAgentCommandOverride: localAgentCommandOverride,
                token: token
            )
        }
    }

    func runSkillEditAndWait(
        enableBridgeAndSelect: Bool = false,
        localAgentCommandOverride: [String]? = nil
    ) async {
        startSkillEdit(
            enableBridgeAndSelect: enableBridgeAndSelect,
            localAgentCommandOverride: localAgentCommandOverride
        )
        await activeTask?.value
    }

    // MARK: - Stage 6 Revision Round from Open Notes

    func startRevisionRoundFromOpenNotes(
        currentPlaybackURL: URL,
        enableBridgeAndSelect: Bool = true,
        localAgentCommandOverride: [String]? = nil
    ) {
        guard !jobState.isRunning else { return }
        let openNotes = self.openRevisionNotes
        guard !openNotes.isEmpty else {
            jobState = .failed("No open revision notes to address. Press C on any frame to pin a note first.")
            return
        }
        let token = UUID()
        jobToken = token
        cancellableExecutor?.resetCancellation()
        jobLogs.removeAll()
        let lane = SkillLaneCatalog.lane(for: selectedSkillLane)
        jobState = .running(title: "Revision Round", step: "Capturing frame grabs for \(openNotes.count) open note(s)…", progress: 0.10)
        appendLog("Starting Stage 6 Revision Round for \(openNotes.count) open note(s).")

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executeSkillEdit(
                lane: lane,
                isRevisionRound: true,
                revisionSourceVideoURL: currentPlaybackURL,
                enableBridgeAndSelect: enableBridgeAndSelect,
                localAgentCommandOverride: localAgentCommandOverride,
                token: token
            )
        }
    }

    func runRevisionRoundAndWait(
        currentPlaybackURL: URL,
        enableBridgeAndSelect: Bool = false,
        localAgentCommandOverride: [String]? = nil
    ) async {
        startRevisionRoundFromOpenNotes(
            currentPlaybackURL: currentPlaybackURL,
            enableBridgeAndSelect: enableBridgeAndSelect,
            localAgentCommandOverride: localAgentCommandOverride
        )
        await activeTask?.value
    }

    private func executeSkillEdit(
        lane: SkillLaneDefinition,
        isRevisionRound: Bool,
        revisionSourceVideoURL: URL? = nil,
        enableBridgeAndSelect: Bool,
        localAgentCommandOverride: [String]?,
        token: UUID
    ) async {
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        let kit = self.activeBrandKit
        let cropMode = self.selectedCropMode
        let aspect = self.targetAspectRatio
        let refReel = self.referenceReelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let notesSnapshot = self.openRevisionNotes
        let priorVersion = self.activeVersionLabel
        let priorVersionIDs = Set(historyStore.editedVersions(forSourceTakePath: primaryURL.path).map(\.version))

        do {
            try checkNotCancelled(token)
            let (state, _) = try await runBlocking {
                try engine.initEditProject(takeURL: primaryURL, lane: lane.editorPyLane)
            }
            let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
            activeProjectDir = projectDir

            // Persist lane, reference reel, and Brand Kit selection into project sidecar
            var updatedState = state
            updatedState.lane = lane.id.rawValue
            updatedState.framing.cropMode = cropMode
            updatedState.framing.aspectRatio = aspect
            try? engine.saveState(updatedState, in: projectDir)
            if let kit {
                _ = try? await runBlocking {
                    try engine.applyBrandKit(kit, projectDir: projectDir, aspectRatio: aspect, cropMode: cropMode)
                }
            }
            if !refReel.isEmpty {
                try? ProjectStageReader.saveReferenceReel(ReferenceReelRecord(source: refReel), in: projectDir)
            }

            // For Stage 6 Revision Rounds, capture exact PNG frame grabs for every open note BEFORE editing
            var beforeFrameGrabs: [String: String] = [:]
            if isRevisionRound {
                let sourceForGrabs = revisionSourceVideoURL ?? primaryURL
                let grabsDir = RevisionLedgerStore.frameGrabsDirURL(in: projectDir)
                for note in notesSnapshot {
                    let grabFile = grabsDir.appendingPathComponent("\(note.id)-before-\(note.version)-f\(note.frame).png")
                    if let existing = note.frameGrabPath, FileManager.default.fileExists(atPath: existing) {
                        beforeFrameGrabs[note.id] = existing
                    } else if RevisionLedgerStore.captureFrameGrabPNG(from: sourceForGrabs, at: note.t, destinationURL: grabFile) {
                        beforeFrameGrabs[note.id] = grabFile.path
                        appendLog("Captured before-frame grab for \(note.id) at \(HyperFramesFrameMarker.formatTimecode(note.t)).")
                    }
                }
            }

            try checkNotCancelled(token)
            let prompt = buildCurrentSkillPrompt(
                projectDir: projectDir,
                isRevisionRound: isRevisionRound,
                revisionFrameGrabPaths: beforeFrameGrabs
            )
            lastMCPPrompt = prompt

            let instructionsURL = projectDir.appendingPathComponent("agent-instructions.md")
            try prompt.write(to: instructionsURL, atomically: true, encoding: .utf8)

            // Ensure .handoff.json exists & select take in opt-in MCP bridge when requested
            if (try? TakeHandoffStore.read(for: primaryURL, verifyMediaStamp: true)) == nil {
                let fresh = try TakeHandoffStore.buildHandoff(
                    for: primaryURL,
                    bundle: bundle,
                    script: "",
                    editNotes: customInstructions
                )
                try TakeHandoffStore.write(fresh, for: primaryURL)
            }
            if enableBridgeAndSelect {
                updateProgress(token, title: lane.title, step: "Selecting take in Local MCP Bridge…", progress: 0.28)
                if !LocalStudioBridge.shared.enabled {
                    LocalStudioBridge.shared.enable()
                }
                if LocalStudioBridge.shared.enabled {
                    try? await LocalStudioBridge.shared.selectTake(primaryURL)
                }
            }

            // Resolve executable command: explicit override -> detected local `claude` or `codex` CLI
            let resolvedCommand: (executable: String, arguments: [String], label: String)?
            if let override = localAgentCommandOverride, let exec = override.first {
                resolvedCommand = (exec, Array(override.dropFirst()), URL(fileURLWithPath: exec).lastPathComponent)
            } else if let agentCLI = self.resolvedAgentCLI, let path = agentCLI.path {
                if agentCLI.toolID == .claude {
                    resolvedCommand = (path, ["-p", prompt, "--output-format", "text"], "Claude Code CLI")
                } else {
                    resolvedCommand = (path, ["exec", prompt], "Codex CLI")
                }
            } else {
                resolvedCommand = nil
            }

            guard let cmd = resolvedCommand else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                appendLog("No local Claude Code or Codex CLI detected. Structured skill prompt copied to clipboard.")
                refreshStudioWorkspaceState()
                jobState = .completed("No local agent CLI found — structured \(lane.title) prompt copied to clipboard. Install `claude` or `codex` (or configure in Settings) for 1-click execution.")
                return
            }

            updateProgress(token, title: isRevisionRound ? "Revision Round" : lane.title, step: "Running \(cmd.label)…", progress: 0.52)
            appendLog("Launching \(cmd.label): \(cmd.executable)")

            let exec = self.cancellableExecutor ?? CancellableProcessExecutor()
            let env = runtime.subprocessEnvironment().merging([
                "CATCH_TAKE_PATH": primaryURL.path,
                "CATCH_PROJECT_DIR": projectDir.path,
                "CATCH_INSTRUCTIONS_PATH": instructionsURL.path,
                "CATCH_SKILL_LANE": lane.id.rawValue,
                "CATCH_REVISION_ROUND": isRevisionRound ? "1" : "0"
            ]) { _, new in new }

            let logHandler: @Sendable (String) -> Void = { [weak self] line in
                Task { @MainActor [weak self] in
                    guard let self, self.jobToken == token else { return }
                    self.appendLog(line)
                }
            }
            let output = await runBlockingNoThrow {
                exec.executeStreaming(
                    executable: cmd.executable,
                    arguments: cmd.arguments,
                    workingDirectory: projectDir,
                    environment: env,
                    timeoutSeconds: 600,
                    onOutputLine: logHandler
                )
            }

            try checkNotCancelled(token)
            guard let output, output.exitCode == 0 else {
                throw CatchEditError.commandFailed("\(cmd.label) failed: \(output?.combinedOutput.prefix(400) ?? "cancelled or timed out")")
            }

            updateProgress(token, title: lane.title, step: "Importing rendered output & evidence…", progress: 0.88)
            let notesLabel = isRevisionRound
                ? "Revision Round (\(notesSnapshot.count) notes · \(lane.title))"
                : "Skill Edit: \(lane.title)"
            var imported = try autoImportLatestUnregisteredRender(in: projectDir, notes: notesLabel)
            if imported == nil {
                // Also detect versions registered directly by the agent over MCP (`import_edited_take`)
                let currentVersions = historyStore.editedVersions(forSourceTakePath: primaryURL.path)
                imported = currentVersions.last(where: { !priorVersionIDs.contains($0.version) })
            }

            // Populate before/after frame evidence in revision-ledger.json for every open note addressed
            if isRevisionRound, let imported {
                let afterURL = URL(fileURLWithPath: imported.renderedMP4Path)
                let grabsDir = RevisionLedgerStore.frameGrabsDirURL(in: projectDir)
                for note in notesSnapshot {
                    let afterGrab = grabsDir.appendingPathComponent("\(note.id)-after-\(imported.version)-f\(note.frame).png")
                    let capturedAfter = RevisionLedgerStore.captureFrameGrabPNG(from: afterURL, at: note.t, destinationURL: afterGrab)
                    _ = try? RevisionLedgerStore.addEvidence(
                        in: projectDir,
                        commentId: note.id,
                        summary: "Rendered \(imported.version) via \(lane.title)",
                        beforeVersion: priorVersion,
                        beforeFrame: note.frame,
                        beforeTime: note.t,
                        beforeImagePath: beforeFrameGrabs[note.id] ?? note.frameGrabPath,
                        afterVersion: imported.version,
                        afterFrame: note.frame,
                        afterTime: note.t,
                        afterImagePath: capturedAfter ? afterGrab.path : nil,
                        author: cmd.label
                    )
                }
            }

            reloadVersions()
            if let imported {
                selectVersion(.editedVersion(imported.version), rawFallback: primaryURL)
                refreshStudioWorkspaceState()
                appendLog("Imported and switched playback to \(imported.version).")
                jobState = .completed("\(isRevisionRound ? "Revision round" : lane.title) complete — switched to \(imported.version).")
            } else {
                refreshStudioWorkspaceState()
                jobState = .completed("\(cmd.label) finished. Check logs or renders/ for updated output.")
            }
        } catch is CancellationError {
            if jobToken == token {
                jobState = .cancelled("Skill edit cancelled. Raw take is unchanged.")
            }
        } catch {
            if jobToken == token {
                appendLog("Error: \(error.localizedDescription)")
                jobState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Visual Crop Selection

    func applyCropModeSelection(_ cropMode: String) {
        selectedCropMode = cropMode
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        let kit = self.activeBrandKit
        let aspect = self.targetAspectRatio
        Task {
            do {
                let dirPath: String = try await runBlocking {
                    let (state, _) = try engine.initEditProject(takeURL: primaryURL)
                    let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                    if let kit {
                        _ = try engine.applyBrandKit(kit, projectDir: dir, aspectRatio: aspect, cropMode: cropMode)
                    } else {
                        var updated = state
                        updated.framing.cropMode = cropMode
                        updated.framing.aspectRatio = aspect
                        try engine.saveState(updated, in: dir)
                        let edl = try engine.loadOrCreateEDL(state: updated, in: dir)
                        try engine.regenerateComposition(state: updated, edl: edl, in: dir)
                    }
                    return dir.path
                }
                activeProjectDir = URL(fileURLWithPath: dirPath, isDirectory: true)
                refreshStudioWorkspaceState()
                appendLog("Selected visual crop mode: \(cropMode).")
            } catch {
                appendLog("Could not save crop mode: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Bidirectional Revision Ledger Actions

    @discardableResult
    func addRevisionNote(
        text: String,
        at timeSeconds: Double,
        fps: Double,
        duration: Double,
        videoURL: URL,
        author: String = "Reviewer",
        existingFrameGrabPath: String? = nil
    ) -> RevisionLedgerNote? {
        let projectDir = resolvedProjectDir
        let version = activeVersionLabel
        let pin = RevisionLedgerStore.framePin(time: timeSeconds, fps: fps, duration: duration)
        let resolvedGrabPath: String?
        if let existing = existingFrameGrabPath, FileManager.default.fileExists(atPath: existing) {
            resolvedGrabPath = existing
        } else {
            let grabURL = RevisionLedgerStore.frameGrabsDirURL(in: projectDir)
                .appendingPathComponent("pin-\(version)-f\(pin.frame)-\(UUID().uuidString.prefix(6)).png")
            let captured = RevisionLedgerStore.captureFrameGrabPNG(from: videoURL, at: pin.t, destinationURL: grabURL)
            resolvedGrabPath = captured ? grabURL.path : nil
        }

        do {
            let (doc, note) = try RevisionLedgerStore.addNote(
                in: projectDir,
                version: version,
                time: pin.t,
                fps: pin.fps,
                duration: duration,
                text: text,
                author: author,
                frameGrabPath: resolvedGrabPath
            )
            revisionLedger = doc
            refreshStudioWorkspaceState()
            appendLog("Pinned review note [\(note.version) @ \(HyperFramesFrameMarker.formatTimecode(note.t)) · f\(note.frame)]: \(note.text)")
            return note
        } catch {
            jobState = .failed(error.localizedDescription)
            return nil
        }
    }

    func replyToRevisionNote(commentId: String, text: String, author: String = "Reviewer") {
        let projectDir = resolvedProjectDir
        do {
            revisionLedger = try RevisionLedgerStore.addReply(in: projectDir, commentId: commentId, text: text, author: author)
            refreshStudioWorkspaceState()
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func setRevisionNoteStatus(commentId: String, status: RevisionNoteStatus, author: String = "Reviewer") {
        let projectDir = resolvedProjectDir
        do {
            revisionLedger = try RevisionLedgerStore.setStatus(in: projectDir, commentId: commentId, status: status, author: author)
            refreshStudioWorkspaceState()
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func importRevisionLedgerFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Review Canvas JSON"
        panel.message = "Select a revision-ledger.json or exported review JSON from video-review-canvas."
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            revisionLedger = try RevisionLedgerStore.mergeExternalReviewJSON(from: url, into: resolvedProjectDir)
            refreshStudioWorkspaceState()
            jobState = .completed("Synced \(revisionLedger.notes.count) note(s) from \(url.lastPathComponent).")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func exportRevisionLedgerFromPanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "revision-ledger.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try RevisionLedgerStore.save(revisionLedger, in: resolvedProjectDir)
            let data = try Data(contentsOf: RevisionLedgerStore.ledgerFileURL(in: resolvedProjectDir))
            try data.write(to: url, options: .atomic)
            jobState = .completed("Exported revision ledger to \(url.lastPathComponent).")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    // MARK: - Unified Interactive Word Transcript → Cumulative EDL & Overlays

    func transcribeForStudio() {
        guard !jobState.isRunning else { return }
        let token = UUID()
        jobToken = token
        jobState = .running(title: "Transcribe", step: "Generating word-level timestamps…", progress: 0.35)
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await runBlocking { () -> (String, Int, String) in
                    let (state, _) = try engine.initEditProject(takeURL: primaryURL)
                    let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                    let tx = try engine.transcribeTake(projectDir: dir, engine: "auto", force: false)
                    return (dir.path, tx.outputWords.count, tx.engineUsed)
                }
                self.activeProjectDir = URL(fileURLWithPath: result.0, isDirectory: true)
                self.refreshStudioWorkspaceState()
                self.jobState = .completed("Word transcript ready: \(result.1) words (\(result.2)).")
            } catch {
                self.jobState = .failed(error.localizedDescription)
            }
        }
    }

    @discardableResult
    func cutTranscriptWordIndices(_ indices: [Int], reason: String = "transcript_cut") async -> Bool {
        let sortedUnique = Array(Set(indices)).sorted()
        guard !sortedUnique.isEmpty else { return false }
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        do {
            let (dirPath, cutsCount, outputCount) = try await runBlocking { () -> (String, Int, Int) in
                let (state, _) = try engine.initEditProject(takeURL: primaryURL)
                let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                // Ensure source transcript file exists before cutting by indices
                if !FileManager.default.fileExists(atPath: CatchEditEngine.sourceTranscriptURL(in: dir).path) {
                    _ = try engine.transcribeTake(projectDir: dir, engine: "captions_sidecar")
                }
                let doc = try engine.loadTranscript(at: CatchEditEngine.sourceTranscriptURL(in: dir))
                let words = doc.words
                guard !words.isEmpty else {
                    throw CatchEditError.invalidArguments("Transcript is empty.")
                }

                // Coalesce contiguous word indices into continuous source-time ranges so adjacent
                // selected words are cut cleanly without 1-frame audio slivers between them.
                var ranges: [(start: Double, end: Double, reason: String?)] = []
                var runStartIdx = sortedUnique[0]
                var runPrevIdx = sortedUnique[0]
                func flushRun(_ lo: Int, _ hi: Int) {
                    guard lo >= 0, hi < words.count, lo <= hi else { return }
                    let s = words[lo].start
                    let e = words[hi].end
                    if e > s {
                        let snippet = words[lo...hi].map(\.text).joined(separator: " ")
                        ranges.append((start: s, end: e, reason: "\(reason):\(snippet)"))
                    }
                }
                for idx in sortedUnique.dropFirst() {
                    if idx == runPrevIdx + 1 {
                        runPrevIdx = idx
                    } else {
                        flushRun(runStartIdx, runPrevIdx)
                        runStartIdx = idx
                        runPrevIdx = idx
                    }
                }
                flushRun(runStartIdx, runPrevIdx)

                let res = try engine.cutByTranscript(
                    projectDir: dir,
                    removeRanges: ranges,
                    removePhrases: [],
                    removeWordIndices: []
                )
                return (dir.path, res.edl.cuts.count, res.outputWordsCount)
            }
            activeProjectDir = URL(fileURLWithPath: dirPath, isDirectory: true)
            refreshStudioWorkspaceState()
            appendLog("Cut \(sortedUnique.count) word(s) via cumulative EDL (\(cutsCount) total cut(s), \(outputCount) words remaining).")
            jobState = .completed("Cut \(sortedUnique.count) word(s) in cumulative EDL — render to export updated video.")
            return true
        } catch {
            jobState = .failed(error.localizedDescription)
            return false
        }
    }

    func addOverlayForWordSpan(
        kind: String, // "callout" | "zoom" | "card"
        start: Double,
        end: Double,
        text: String
    ) {
        let safeStart = max(0, start)
        let safeEnd = max(safeStart + 1.2, end)
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        let accent = activeBrandKit?.primaryColor ?? "#0D44E8"
        Task {
            do {
                let dirPath: String = try await runBlocking {
                    let (state, _) = try engine.initEditProject(takeURL: primaryURL)
                    let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                    switch kind {
                    case "zoom":
                        _ = try engine.addZoom(projectDir: dir, zoom: CatchZoomEvent(
                            start: safeStart,
                            end: safeEnd,
                            targetX: 0.5,
                            targetY: 0.42,
                            scale: 1.35
                        ))
                    case "card":
                        _ = try engine.addMotionGraphics(projectDir: dir, scene: CatchMotionGraphicScene(
                            start: safeStart,
                            end: safeEnd,
                            template: "title_card",
                            title: text.isEmpty ? "Key Takeaway" : text,
                            subtitle: nil,
                            takeover: false
                        ))
                    default:
                        _ = try engine.addCallout(projectDir: dir, callout: CatchCalloutOverlay(
                            start: safeStart,
                            end: safeEnd,
                            text: text.isEmpty ? "Highlight" : text,
                            style: "pill",
                            accentColor: accent
                        ))
                    }
                    return dir.path
                }
                activeProjectDir = URL(fileURLWithPath: dirPath, isDirectory: true)
                refreshStudioWorkspaceState()
                jobState = .completed("Added \(kind) at \(HyperFramesFrameMarker.formatTimecode(safeStart)).")
            } catch {
                jobState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Delivery Helpers (SRT/VTT, Premiere CSV/MD, CapCut, here.now)

    func exportRemappedSubtitles(format: String) {
        exportRemappedSubtitles(format: format, fallbackCues: [])
    }

    internal func exportRemappedSubtitles(format: String, fallbackCues: [CaptionCue]) { // "srt" | "vtt"
        let words = outputWords.isEmpty ? sourceWords : outputWords
        let cues: [CaptionCue]
        if !words.isEmpty {
            cues = Self.buildSubtitleCues(from: words, maxWordsPerCue: activeBrandKit?.captionConfig.maxWordsPerLine ?? 5)
        } else if !fallbackCues.isEmpty {
            cues = fallbackCues
        } else {
            jobState = .failed("Generate a transcript before exporting subtitles.")
            return
        }
        let panel = NSSavePanel()
        if let ut = UTType(filenameExtension: format) {
            panel.allowedContentTypes = [ut]
        } else {
            panel.allowedContentTypes = [.plainText]
        }
        let stem = bundle.primaryVideoURL.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(stem)-\(activeVersionLabel).\(format)"
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let content = format == "vtt" ? Self.formatVTT(cues) : TakeCaptions.srt(cues)
        do {
            try content.write(to: dest, atomically: true, encoding: .utf8)
            jobState = .completed("Exported remapped \(format.uppercased()) captions to \(dest.lastPathComponent).")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func exportPremiereEditList() {
        let panel = NSOpenPanel()
        panel.title = "Export Premiere Pro Edit List (CSV & Markdown)"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let fps = edl?.fps ?? projectState?.fps ?? 30.0
        let windows = edl?.windows ?? []
        let stem = CatchEditEngine.takeBaseName(for: bundle.primaryVideoURL)

        var csvLines = ["Window,Source In,Source Out,Master In,Master Out,Origin"]
        var mdLines = ["# Premiere Edit List — \(stem)", "", "| Window | Source In | Source Out | Master In | Master Out | Origin |", "|---|---|---|---|---|---|"]
        if windows.isEmpty {
            let dur = projectState?.sourceDuration ?? 0
            let tcOut = ClipPipelineEngine.formatPremiereTimecode(dur, fps: fps)
            csvLines.append("win-0,00:00:00:00,\(tcOut),00:00:00:00,\(tcOut),full")
            mdLines.append("| win-0 | `00:00:00:00` | `\(tcOut)` | `00:00:00:00` | `\(tcOut)` | full |")
        } else {
            for win in windows {
                let sIn = ClipPipelineEngine.formatPremiereTimecode(win.raw_start, fps: fps)
                let sOut = ClipPipelineEngine.formatPremiereTimecode(win.raw_end, fps: fps)
                let mIn = ClipPipelineEngine.formatPremiereTimecode(win.master_start, fps: fps)
                let mOut = ClipPipelineEngine.formatPremiereTimecode(win.master_end, fps: fps)
                let orig = win.origin ?? "keep"
                csvLines.append("\(win.id),\(sIn),\(sOut),\(mIn),\(mOut),\(orig)")
                mdLines.append("| \(win.id) | `\(sIn)` | `\(sOut)` | `\(mIn)` | `\(mOut)` | \(orig) |")
            }
        }

        let csvURL = folder.appendingPathComponent("\(stem)-premiere-edit-list.csv")
        let mdURL = folder.appendingPathComponent("\(stem)-premiere-edit-list.md")
        do {
            try csvLines.joined(separator: "\n").write(to: csvURL, atomically: true, encoding: .utf8)
            try mdLines.joined(separator: "\n").write(to: mdURL, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([csvURL, mdURL])
            jobState = .completed("Exported Premiere CSV & Markdown edit list.")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func exportTimelineXMLFromPanel(layout: XMEMLLayout? = nil) {
        let chosenLayout = layout ?? xmlExportLayout
        let stem = BrandKit.slugify(projectState?.name ?? CatchEditEngine.takeBaseName(for: bundle.primaryVideoURL))
        let panel = NSSavePanel()
        panel.title = "Export Premiere Pro / DaVinci Resolve XML"
        panel.message = "Exports approved clips from clips-plan.json as FCP7 XMEML (references source media in place; no render required)."
        panel.allowedContentTypes = [.xml]
        panel.nameFieldStringValue = "\(stem)-selects.xml"
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let projectDir = resolvedProjectDir
        let pipe = ClipPipelineEngine(runtime: runtime, editEngine: engine)
        do {
            let written = try pipe.exportTimelineXML(
                projectDir: projectDir,
                destination: dest,
                layout: chosenLayout
            )
            NSWorkspace.shared.activateFileViewerSelecting([written])
            jobState = .completed("Exported Premiere/Resolve XML (\(chosenLayout.displayName)) to \(written.lastPathComponent).")
        } catch {
            jobState = .failed(error.localizedDescription)
        }
    }

    func prepareCapCutHandoff() {
        let projectDir = resolvedProjectDir
        let toolkit = runtime.resolve(.toolkit).path
        let skillPath = toolkit.map {
            URL(fileURLWithPath: $0).appendingPathComponent(".claude/skills/capcut-export/SKILL.md").path
        } ?? "Tools/video-editor-agent/.claude/skills/capcut-export/SKILL.md"
        let prompt = """
        Export this Catch HyperFrames project into a layered CapCut draft following `\(skillPath)`:
        - Project Dir: `\(projectDir.path)`
        - Composition: `\(CatchEditEngine.compositionDirURL(in: projectDir).appendingPathComponent("index.html").path)`
        - Active Render: `\(activeEditedVersion?.renderedMP4Path ?? bundle.primaryVideoURL.path)`
        Verify the generated CapCut draft opens cleanly before confirming.
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        jobState = .completed("CapCut draft handoff prompt copied (with capcut-export SKILL.md path).")
    }

    func prepareHereNowReviewBundle() {
        let engine = self.engine
        let primaryURL = self.bundle.primaryVideoURL
        let versionID = activeEditedVersion?.version
        let ledger = self.revisionLedger
        Task {
            do {
                let res = try await runBlocking { () -> CatchEditEngine.ReviewCanvasResult in
                    let (state, _) = try engine.initEditProject(takeURL: primaryURL)
                    let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                    let out = try engine.prepareLocalReviewCanvas(projectDir: dir, version: versionID, port: 0, startServer: false)
                    try? RevisionLedgerStore.save(ledger, in: dir)
                    return out
                }
                let cmd = "bash \"${HERENOW_PUBLISH:-$HOME/.agents/skills/here-now/scripts/publish.sh}\" \"\(res.reviewDirPath)\" --title \"\(bundle.primaryVideoURL.deletingPathExtension().lastPathComponent) — \(activeVersionLabel) review\""
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cmd, forType: .string)
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: res.indexHTMLPath)])
                jobState = .completed("Prepared here.now review bundle & copied publish command.")
            } catch {
                jobState = .failed(error.localizedDescription)
            }
        }
    }

    private static func buildSubtitleCues(from words: [TranscriptWord], maxWordsPerCue: Int) -> [CaptionCue] {
        let limit = max(2, min(10, maxWordsPerCue))
        var cues: [CaptionCue] = []
        var idx = 0
        while idx < words.count {
            let slice = Array(words[idx..<min(words.count, idx + limit)])
            let start = slice.first?.start ?? 0
            let end = max(start + 0.2, slice.last?.end ?? (start + 0.5))
            let text = slice.map(\.text).joined(separator: " ")
            cues.append(CaptionCue(start: start, end: end, text: text))
            idx += slice.count
        }
        return cues
    }

    private static func formatVTT(_ cues: [CaptionCue]) -> String {
        func vttTime(_ s: Double) -> String {
            let clamped = max(0, s.isFinite ? s : 0)
            let h = Int(clamped) / 3600
            let m = (Int(clamped) % 3600) / 60
            let sec = Int(clamped) % 60
            let ms = Int(((clamped - floor(clamped)) * 1000).rounded())
            return String(format: "%02d:%02d:%02d.%03d", h, m, sec, min(999, ms))
        }
        var lines = ["WEBVTT", ""]
        for cue in cues {
            lines.append("\(vttTime(cue.start)) --> \(vttTime(cue.end))")
            lines.append(cue.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
