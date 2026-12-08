import AppKit
import Foundation

extension LocalStudioBridge {

    func executeEditingAction(
        _ action: String,
        request: [String: Any],
        completion: @escaping ([String: Any]) -> Void
    ) {
        switch action {
        case "list_takes":
            completion(handleListTakes(request))

        case "selected_take":
            completion(handleSelectedTake())

        case "init_edit_project":
            runEditingAsync(completion: completion) {
                try self.handleInitEditProject(request)
            }

        case "import_edited_take":
            runEditingAsync(completion: completion) {
                try self.handleImportEditedTake(request)
            }

        case "open_review":
            runEditingAsync(completion: completion) {
                try self.handleOpenReview(request)
            }

        case "transcribe_take":
            runEditingAsync(completion: completion) {
                try self.handleTranscribeTake(request)
            }

        case "cut_by_transcript":
            runEditingAsync(completion: completion) {
                try self.handleCutByTranscript(request)
            }

        case "tighten_pauses":
            runEditingAsync(completion: completion) {
                try self.handleTightenPauses(request)
            }

        case "set_layout_and_framing":
            runEditingAsync(completion: completion) {
                try self.handleSetLayoutAndFraming(request)
            }

        case "add_zoom":
            runEditingAsync(completion: completion) {
                try self.handleAddZoom(request)
            }

        case "add_callout":
            runEditingAsync(completion: completion) {
                try self.handleAddCallout(request)
            }

        case "set_captions":
            runEditingAsync(completion: completion) {
                try self.handleSetCaptions(request)
            }

        case "add_motion_graphics":
            runEditingAsync(completion: completion) {
                try self.handleAddMotionGraphics(request)
            }

        case "render_take":
            runEditingAsync(completion: completion) {
                try self.handleRenderTake(request)
            }

        case "qa_take":
            runEditingAsync(completion: completion) {
                try self.handleQATake(request)
            }

        case "import_media":
            runEditingAsync(completion: completion) {
                try self.handleImportMedia(request)
            }

        case "import_brand_folder":
            runEditingAsync(completion: completion) {
                try self.handleImportBrandFolder(request)
            }

        case "list_brand_kits":
            runEditingAsync(completion: completion) {
                self.handleListBrandKits(request)
            }

        case "save_brand_kit":
            runEditingAsync(completion: completion) {
                try self.handleSaveBrandKit(request)
            }

        case "score_episode_moments":
            runEditingAsync(completion: completion) {
                try self.handleScoreEpisodeMoments(request)
            }

        case "update_clip_plan":
            runEditingAsync(completion: completion) {
                try self.handleUpdateClipPlan(request)
            }

        case "render_clip_batch":
            runEditingAsync(completion: completion) {
                try self.handleRenderClipBatch(request)
            }

        case "export_clip_deliverables":
            runEditingAsync(completion: completion) {
                try self.handleExportClipDeliverables(request)
            }

        case "get_project_memory":
            runEditingAsync(completion: completion) {
                try self.handleGetProjectMemory(request)
            }

        case "add_project_note":
            runEditingAsync(completion: completion) {
                try self.handleAddProjectNote(request)
            }

        case "get_cut_brief_questions":
            runEditingAsync(completion: completion) {
                try self.handleGetCutBriefQuestions(request)
            }

        case "save_cut_brief":
            runEditingAsync(completion: completion) {
                try self.handleSaveCutBrief(request)
            }

        case "search_transcript":
            runEditingAsync(completion: completion) {
                try self.handleSearchTranscript(request)
            }

        case "export_timeline_xml":
            runEditingAsync(completion: completion) {
                try self.handleExportTimelineXML(request)
            }

        default:
            completion(["error": "Unknown editing action: \(action)"])
        }
    }

    private func runEditingAsync(
        completion: @escaping ([String: Any]) -> Void,
        work: @escaping () throws -> [String: Any]
    ) {
        editingWorkQueue.async {
            let result: [String: Any]
            do {
                result = try work()
            } catch BrandKitError.missingBrandKit(let payload) {
                var errDict = payload.jsonDictionary()
                errDict["error"] = payload.message
                result = errDict
            } catch ClipPipelineError.missingCutBrief(let questions) {
                result = [
                    "ok": false,
                    "error": "missing_cut_brief",
                    "questions": questions.map { $0.jsonDictionary() }
                ]
            } catch {
                result = ["error": error.localizedDescription]
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    // MARK: - Path Resolution & Security Boundary

    private func validateNoTraversal(_ rawPath: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw BridgeError.message("Path must be a non-empty file path.")
        }
        let components = (trimmed as NSString).pathComponents
        guard !components.contains("..") else {
            throw BridgeError.message("Path traversal ('..') is not permitted.")
        }
        return URL(fileURLWithPath: trimmed).standardizedFileURL
    }

    private func isKnownTakeURL(_ candidate: URL) -> Bool {
        let std = candidate.standardizedFileURL.path
        if let sel = selectedTake?.standardizedFileURL.path, sel == std {
            return true
        }
        let historyItems = historyStore.videoTakes(limit: 500)
        if historyItems.contains(where: { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path == std }) {
            return true
        }
        let recordingsRoot = historyStore.rootDirectory.appendingPathComponent("Recordings", isDirectory: true).standardizedFileURL.path
        if std.hasPrefix(recordingsRoot + "/") {
            return true
        }
        if FileManager.default.fileExists(atPath: TakeHandoffStore.handoffURL(for: candidate).path) {
            return true
        }
        return false
    }

    private func resolveTakeURL(from request: [String: Any]) throws -> URL {
        if let raw = request["take_path"] as? String, !raw.isEmpty {
            let candidate = try validateNoTraversal(raw)
            guard FileManager.default.fileExists(atPath: candidate.path) else {
                throw BridgeError.message("Take not found: \(candidate.lastPathComponent)")
            }
            guard isKnownTakeURL(candidate) else {
                throw BridgeError.message("Take path is not a selected or registered Catch take.")
            }
            return candidate
        }
        if let sel = selectedTake {
            return sel.standardizedFileURL
        }
        throw BridgeError.message("No take_path supplied and no take is currently selected in Catch.")
    }

    private func resolveProjectDirectory(from request: [String: Any]) throws -> URL {
        if let rawDir = request["project_dir"] as? String, !rawDir.isEmpty {
            let candidate = try validateNoTraversal(rawDir)
            guard candidate.lastPathComponent.hasSuffix(".catch-edit") else {
                throw BridgeError.message("project_dir must refer to a .catch-edit sidecar folder.")
            }
            return candidate
        }
        let takeURL = try resolveTakeURL(from: request)
        return CatchEditEngine.defaultProjectDirectory(for: takeURL)
    }

    // MARK: - Orchestration Handlers

    private func handleListTakes(_ request: [String: Any]) -> [String: Any] {
        let limit = max(1, min(200, (request["limit"] as? Int) ?? 20))
        let includeVersions = (request["include_versions"] as? Bool) ?? true

        var seenPaths = Set<String>()
        var takeURLs: [(url: URL, title: String?, isSelected: Bool)] = []

        if let sel = selectedTake?.standardizedFileURL {
            seenPaths.insert(sel.path)
            takeURLs.append((sel, sel.deletingPathExtension().lastPathComponent, true))
        }

        let historyVideos = historyStore.videoTakes(limit: limit * 2)
        for item in historyVideos {
            let url = URL(fileURLWithPath: item.filePath).standardizedFileURL
            // Skip imported version files as top-level source takes; they appear under their source take's versions
            if url.path.contains(".catch-edit/renders/") { continue }
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            if seenPaths.insert(url.path).inserted {
                takeURLs.append((url, item.title, false))
            }
            if takeURLs.count >= limit { break }
        }

        let entries: [[String: Any]] = takeURLs.map { entry in
            buildTakeSummaryPayload(
                url: entry.url,
                title: entry.title,
                isSelected: entry.isSelected,
                includeVersions: includeVersions
            )
        }
        var response: [String: Any] = [
            "ok": true,
            "count": entries.count,
            "takes": entries
        ]
        if let selectedPath = selectedTake?.path {
            response["selected_take_path"] = selectedPath
        }
        return response
    }

    private func handleSelectedTake() -> [String: Any] {
        guard let url = selectedTake, let selectedStamp, let handoff = selectedHandoff else {
            return ["error": "Select a finished take in Catch first."]
        }
        do {
            guard try mediaStamp(for: url) == selectedStamp else {
                throw BridgeError.message("The media or edit notes changed. Select the take again.")
            }
            let currentHandoff = try readHandoff(for: url)
            guard currentHandoff.mp4 == handoff.mp4,
                  currentHandoff.media == handoff.media,
                  currentHandoff.script == handoff.script,
                  currentHandoff.edit_notes == handoff.edit_notes,
                  currentHandoff.screen_mp4 == handoff.screen_mp4,
                  currentHandoff.camera_mp4 == handoff.camera_mp4,
                  currentHandoff.mic_wav == handoff.mic_wav,
                  currentHandoff.system_audio_wav == handoff.system_audio_wav else {
                throw BridgeError.message("The media or edit notes changed. Select the take again.")
            }
            var payload = buildTakeSummaryPayload(url: url, title: nil, isSelected: true, includeVersions: true)
            payload["handoff_path"] = handoffURL(for: url).path
            payload["script"] = currentHandoff.script
            payload["edit_notes"] = currentHandoff.edit_notes
            if let timing = currentHandoff.timing,
               let data = try? JSONEncoder().encode(timing),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                payload["timing"] = obj
            }
            if let geometry = currentHandoff.geometry,
               let data = try? JSONEncoder().encode(geometry),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                payload["geometry"] = obj
            }
            if let captions = currentHandoff.captions,
               let data = try? JSONEncoder().encode(captions),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                payload["captions"] = obj
            }
            return payload
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    private func buildTakeSummaryPayload(
        url: URL,
        title: String?,
        isSelected: Bool,
        includeVersions: Bool
    ) -> [String: Any] {
        let folder = url.deletingLastPathComponent()
        let bundle = TakeReviewWindowController.discoverBundle(for: url)
        let handoff = try? TakeHandoffStore.read(for: url, verifyMediaStamp: false)
        let projectDir = CatchEditEngine.defaultProjectDirectory(for: url)
        let projectState = try? editEngine.loadState(in: projectDir)

        var payload: [String: Any] = [
            "mp4_path": url.path,
            "is_selected": isSelected
        ]
        if let title { payload["title"] = title }
        if let takeID = handoff?.take_id ?? projectState?.takeID { payload["take_id"] = takeID }
        if FileManager.default.fileExists(atPath: handoffURL(for: url).path) {
            payload["handoff_path"] = handoffURL(for: url).path
        }
        if let composite = handoff?.composite_mp4.map({ folder.appendingPathComponent($0).path }) ?? bundle.compositePreviewURL?.path {
            payload["composite_mp4_path"] = composite
        }
        if let screen = handoff?.screen_mp4.map({ folder.appendingPathComponent($0).path }) ?? bundle.screenVideoURL?.path {
            payload["screen_mp4_path"] = screen
        }
        if let camera = handoff?.camera_mp4.map({ folder.appendingPathComponent($0).path }) ?? bundle.cameraVideoURL?.path {
            payload["camera_mp4_path"] = camera
        }
        if let res = handoff?.camera_resolution ?? bundle.cameraResolution {
            payload["camera_resolution"] = res
        }
        if let mic = handoff?.mic_wav.map({ folder.appendingPathComponent($0).path }) ?? bundle.microphoneStemURL?.path {
            payload["mic_wav_path"] = mic
        }
        if let sys = handoff?.system_audio_wav.map({ folder.appendingPathComponent($0).path }) ?? bundle.systemAudioStemURL?.path {
            payload["system_audio_wav_path"] = sys
        }
        if let projectState {
            payload["project_dir"] = projectDir.path
            payload["project_initialized"] = true
            payload["project_state"] = projectState.jsonDictionary()
        } else {
            payload["project_initialized"] = false
        }
        if includeVersions {
            let dbVersions = historyStore.editedVersions(forSourceTakePath: url.path)
            payload["versions"] = dbVersions.map { v -> [String: Any] in
                var dict: [String: Any] = [
                    "id": v.id.uuidString,
                    "version": v.version,
                    "rendered_mp4_path": v.renderedMP4Path,
                    "project_dir": v.projectDirPath
                ]
                if let qaVerdict = v.qaVerdict { dict["qa_verdict"] = qaVerdict }
                if let qaReportPath = v.qaReportPath { dict["qa_report_path"] = qaReportPath }
                if let reviewURL = v.reviewURL { dict["review_url"] = reviewURL }
                if let notes = v.notes { dict["notes"] = notes }
                return dict
            }
        }
        return payload
    }

    private func handleInitEditProject(_ request: [String: Any]) throws -> [String: Any] {
        let takeURL = try resolveTakeURL(from: request)
        let lane = (request["lane"] as? String) ?? "hyperframes"
        let fps = numericDouble(request["fps"]) ?? 30.0
        let width = request["width"] as? Int
        let height = request["height"] as? Int
        let name = request["name"] as? String

        let (state, created) = try editEngine.initEditProject(
            takeURL: takeURL,
            lane: lane,
            fps: fps,
            width: width,
            height: height,
            name: name
        )
        let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
        return [
            "ok": true,
            "created": created,
            "project_dir": state.projectDir,
            "composition_html_path": CatchEditEngine.compositionDirURL(in: projectDir).appendingPathComponent("index.html").path,
            "edl_path": CatchEditEngine.edlFileURL(in: projectDir).path,
            "editor_project_json_exists": FileManager.default.fileExists(atPath: projectDir.appendingPathComponent("project.json").path),
            "project_state": state.jsonDictionary()
        ]
    }

    private func handleImportEditedTake(_ request: [String: Any]) throws -> [String: Any] {
        guard let rawRendered = request["rendered_mp4_path"] as? String, !rawRendered.isEmpty else {
            throw BridgeError.message("rendered_mp4_path is required.")
        }
        let renderedURL = try validateNoTraversal(rawRendered)
        guard FileManager.default.fileExists(atPath: renderedURL.path) else {
            throw BridgeError.message("Rendered MP4 does not exist: \(renderedURL.lastPathComponent)")
        }

        let takeURL = try resolveTakeURL(from: request)
        let projectDir = CatchEditEngine.defaultProjectDirectory(for: takeURL)
        let (state, _) = try editEngine.initEditProject(takeURL: takeURL)
        try editEngine.assertNonDestructiveOutput(renderedURL, against: state)

        let existingDBVersions = historyStore.editedVersions(forSourceTakePath: takeURL.path)
        let requestedVersion = (request["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = (requestedVersion?.isEmpty == false)
            ? requestedVersion!
            : "v\(existingDBVersions.count + 1)"

        let qaVerdict = request["qa_verdict"] as? String
        let qaReportPath = request["qa_report_path"] as? String
        let reviewURL = request["review_url"] as? String
        let notes = request["notes"] as? String

        let editedVersion = EditedTakeVersion(
            sourceTakePath: takeURL.path,
            version: version,
            renderedMP4Path: renderedURL.path,
            projectDirPath: projectDir.path,
            qaVerdict: qaVerdict,
            qaReportPath: qaReportPath,
            reviewURL: reviewURL,
            notes: notes
        )
        let (savedVersion, historyItem) = historyStore.recordEditedVersion(editedVersion, registerInHistory: true)

        let handoffRecord = TakeEditedVersionRecord(
            version: version,
            mp4: renderedURL.path,
            qa_verdict: qaVerdict,
            qa_report: qaReportPath,
            review_url: reviewURL,
            notes: notes
        )
        let updatedState = try editEngine.recordImportedVersion(projectDir: projectDir, version: handoffRecord)

        var response: [String: Any] = [
            "ok": true,
            "source_take_path": takeURL.path,
            "project_dir": projectDir.path,
            "version": savedVersion.version,
            "rendered_mp4_path": savedVersion.renderedMP4Path,
            "versions_count": updatedState.versions.count
        ]
        if let historyItem {
            response["history_item_id"] = historyItem.id.uuidString
        }
        if let qaVerdict { response["qa_verdict"] = qaVerdict }
        if let qaReportPath { response["qa_report_path"] = qaReportPath }
        if let reviewURL { response["review_url"] = reviewURL }
        return response
    }

    private func handleOpenReview(_ request: [String: Any]) throws -> [String: Any] {
        let mode = (request["mode"] as? String) ?? "review_take"
        let version = request["version"] as? String
        let validModes: Set<String> = ["review_take", "local_canvas", "here_now", "hyperframes_studio"]
        guard validModes.contains(mode) else {
            throw BridgeError.message("mode must be review_take, local_canvas, here_now, or hyperframes_studio.")
        }

        let takeURL = try resolveTakeURL(from: request)
        let projectDir = CatchEditEngine.defaultProjectDirectory(for: takeURL)

        switch mode {
        case "review_take":
            var targetURL = takeURL
            if let version {
                if let match = historyStore.editedVersions(forSourceTakePath: takeURL.path).first(where: { $0.version == version }) {
                    targetURL = URL(fileURLWithPath: match.renderedMP4Path)
                } else {
                    let candidate = CatchEditEngine.rendersDirURL(in: projectDir).appendingPathComponent("\(version).mp4")
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        targetURL = candidate
                    }
                }
            }
            DispatchQueue.main.async {
                self.openReviewTakeHandler(targetURL)
            }
            return [
                "ok": true,
                "mode": "review_take",
                "target_path": targetURL.path
            ]

        case "local_canvas":
            _ = try editEngine.initEditProject(takeURL: takeURL)
            let port = (request["port"] as? Int) ?? 0
            let startServer = (request["start_server"] as? Bool) ?? true
            let result = try editEngine.prepareLocalReviewCanvas(
                projectDir: projectDir,
                version: version,
                port: port,
                startServer: startServer
            )
            var payload: [String: Any] = [
                "ok": true,
                "mode": "local_canvas",
                "review_dir": result.reviewDirPath,
                "index_html_path": result.indexHTMLPath
            ]
            if let url = result.url { payload["review_url"] = url }
            if let port = result.port { payload["port"] = port }
            return payload

        case "hyperframes_studio":
            _ = try editEngine.initEditProject(takeURL: takeURL)
            let session = try editEngine.launchHyperFramesStudio(projectDir: projectDir)
            let openWindow = (request["open_window"] as? Bool) ?? true
            if openWindow {
                let engineRef = editEngine
                let title = takeURL.deletingPathExtension().lastPathComponent
                DispatchQueue.main.async {
                    HyperFramesStudioWindowController.shared.show(
                        title: title,
                        session: session,
                        engine: engineRef
                    )
                }
            }
            return [
                "ok": true,
                "mode": "hyperframes_studio",
                "studio_url": session.studioURL,
                "server_url": session.serverURL,
                "port": session.port,
                "composition_dir": session.compositionDirPath
            ]

        case "here_now":
            _ = try editEngine.initEditProject(takeURL: takeURL)
            let result = try editEngine.prepareLocalReviewCanvas(
                projectDir: projectDir,
                version: version,
                port: 0,
                startServer: false
            )
            return [
                "ok": true,
                "mode": "here_now",
                "review_dir": result.reviewDirPath,
                "index_html_path": result.indexHTMLPath,
                "publish_hint": "Publish \(result.reviewDirPath) using the video-review-canvas here.now skill with ~/.herenow/credentials."
            ]

        default:
            throw BridgeError.message("Unsupported review mode.")
        }
    }

    // MARK: - Declarative Editing Tool Handlers

    private func handleTranscribeTake(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        let engine = (request["engine"] as? String) ?? "auto"
        let language = (request["language"] as? String) ?? "en"
        let force = (request["force"] as? Bool) ?? false
        let transcriptPath = request["transcript_path"] as? String

        let result = try editEngine.transcribeTake(
            projectDir: projectDir,
            engine: engine,
            language: language,
            force: force,
            externalTranscriptPath: transcriptPath
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "engine": result.engineUsed,
            "language": result.transcript.language,
            "source_word_count": result.transcript.words.count,
            "output_word_count": result.outputWords.count,
            "source_transcript_path": CatchEditEngine.sourceTranscriptURL(in: projectDir).path,
            "output_transcript_path": CatchEditEngine.outputTranscriptURL(in: projectDir).path
        ]
    }

    private func handleCutByTranscript(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        var ranges: [(start: Double, end: Double, reason: String?)] = []
        if let rawRanges = request["remove_ranges"] as? [[String: Any]] {
            for entry in rawRanges {
                guard let s = numericDouble(entry["start"]), let e = numericDouble(entry["end"]) else {
                    throw BridgeError.message("Each item in remove_ranges must have numeric start and end.")
                }
                ranges.append((s, e, entry["reason"] as? String))
            }
        }
        let phrases = (request["remove_phrases"] as? [String]) ?? []
        let wordIndices = (request["remove_word_indices"] as? [Int]) ?? []
        let fps = numericDouble(request["fps"])

        let result = try editEngine.cutByTranscript(
            projectDir: projectDir,
            removeRanges: ranges,
            removePhrases: phrases,
            removeWordIndices: wordIndices,
            fps: fps
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "edl_path": CatchEditEngine.edlFileURL(in: projectDir).path,
            "cuts_count": result.edl.cuts.count,
            "windows_count": result.edl.windows.count,
            "source_duration": result.edl.source_duration,
            "output_duration": result.edl.output_duration,
            "output_word_count": result.outputWordsCount,
            "remapped_events": result.remappedEvents
        ]
    }

    private func handleTightenPauses(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        let maxPause = numericDouble(request["max_pause_seconds"]) ?? 0.35
        let keepPause = numericDouble(request["keep_pause_seconds"]) ?? 0.14
        let noiseDB = numericDouble(request["noise_db"]) ?? -38.0
        let removeFillers = (request["remove_fillers"] as? Bool) ?? true
        let fillerWords = (request["filler_words"] as? [String]) ?? ["um", "uh", "erm", "hmm"]
        let fps = numericDouble(request["fps"])

        let result = try editEngine.tightenPauses(
            projectDir: projectDir,
            maxPauseSeconds: maxPause,
            keepPauseSeconds: keepPause,
            noiseDB: noiseDB,
            removeFillers: removeFillers,
            fillerWords: fillerWords,
            fps: fps
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "edl_path": CatchEditEngine.edlFileURL(in: projectDir).path,
            "added_cuts": result.addedCuts,
            "total_cuts": result.edl.cuts.count,
            "total_removed_seconds": result.totalRemovedSeconds,
            "output_duration": result.edl.output_duration,
            "output_word_count": result.outputWordsCount
        ]
    }

    private func handleSetLayoutAndFraming(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)

        var bgStyle: CatchBackgroundStyle? = nil
        if let bg = request["background"] as? [String: Any] {
            let type = (bg["type"] as? String) ?? "solid"
            let value = (bg["value"] as? String) ?? "#0F172A"
            let gradient = bg["gradient"] as? [String]
            bgStyle = CatchBackgroundStyle(type: type, value: value, gradient: gradient)
        }

        var segments: [CatchLayoutSegment]? = nil
        if let rawSegs = request["segments"] as? [[String: Any]] {
            var parsed: [CatchLayoutSegment] = []
            for item in rawSegs {
                guard let start = numericDouble(item["start"]),
                      let end = numericDouble(item["end"]),
                      let layout = item["layout"] as? String else {
                    throw BridgeError.message("Each layout segment requires numeric start, end, and layout.")
                }
                parsed.append(CatchLayoutSegment(
                    id: (item["id"] as? String) ?? "layout-\(UUID().uuidString.prefix(8))",
                    start: start,
                    end: end,
                    layout: layout,
                    cameraPosition: item["camera_position"] as? String,
                    cameraScale: numericDouble(item["camera_scale"]),
                    screenScale: numericDouble(item["screen_scale"]),
                    transition: item["transition"] as? String
                ))
            }
            segments = parsed
        }

        let state = try editEngine.setLayoutAndFraming(
            projectDir: projectDir,
            background: bgStyle,
            padding: numericDouble(request["padding"]),
            cornerRadius: numericDouble(request["corner_radius"]),
            shadow: request["shadow"] as? Bool,
            aspectRatio: request["aspect_ratio"] as? String,
            defaultLayout: request["default_layout"] as? String,
            cropMode: request["crop_mode"] as? String,
            segments: segments
        )
        var out: [String: Any] = [
            "ok": true,
            "project_dir": projectDir.path,
            "width": state.width,
            "height": state.height,
            "aspect_ratio": state.framing.aspectRatio,
            "default_layout": state.framing.defaultLayout,
            "layout_segments_count": state.layoutSegments.count
        ]
        if let cropMode = state.framing.cropMode {
            out["crop_mode"] = cropMode
        }
        return out
    }

    private func handleAddZoom(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        guard let start = numericDouble(request["start"]),
              let end = numericDouble(request["end"]),
              let targetX = numericDouble(request["target_x"]),
              let targetY = numericDouble(request["target_y"]),
              let scale = numericDouble(request["scale"]) else {
            throw BridgeError.message("add_zoom requires numeric start, end, target_x, target_y, and scale.")
        }
        let zoom = CatchZoomEvent(
            id: (request["id"] as? String) ?? "zoom-\(UUID().uuidString.prefix(8))",
            start: start,
            end: end,
            targetX: targetX,
            targetY: targetY,
            scale: scale,
            easing: (request["easing"] as? String) ?? "power2.inOut"
        )
        let state = try editEngine.addZoom(projectDir: projectDir, zoom: zoom)
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "zoom_id": zoom.id,
            "zooms_count": state.zooms.count
        ]
    }

    private func handleAddCallout(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        guard let start = numericDouble(request["start"]),
              let end = numericDouble(request["end"]),
              let text = request["text"] as? String else {
            throw BridgeError.message("add_callout requires numeric start, end, and text.")
        }
        let callout = CatchCalloutOverlay(
            id: (request["id"] as? String) ?? "callout-\(UUID().uuidString.prefix(8))",
            start: start,
            end: end,
            text: text,
            style: (request["style"] as? String) ?? "pill",
            x: numericDouble(request["x"]) ?? 0.5,
            y: numericDouble(request["y"]) ?? 0.14,
            accentColor: (request["accent_color"] as? String) ?? "#0D44E8"
        )
        let state = try editEngine.addCallout(projectDir: projectDir, callout: callout)
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "callout_id": callout.id,
            "callouts_count": state.callouts.count
        ]
    }

    private func handleSetCaptions(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        guard let enabled = request["enabled"] as? Bool else {
            throw BridgeError.message("set_captions requires boolean enabled.")
        }
        let current = (try? editEngine.loadState(in: projectDir).captions) ?? CatchCaptionConfig()
        let config = CatchCaptionConfig(
            enabled: enabled,
            style: (request["style"] as? String) ?? current.style,
            position: (request["position"] as? String) ?? current.position,
            fontFamily: (request["font_family"] as? String) ?? current.fontFamily,
            fontSize: numericDouble(request["font_size"]) ?? current.fontSize,
            highlightColor: (request["highlight_color"] as? String) ?? current.highlightColor,
            maxWordsPerLine: (request["max_words_per_line"] as? Int) ?? current.maxWordsPerLine
        )
        let state = try editEngine.setCaptions(projectDir: projectDir, config: config)
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "enabled": state.captions.enabled,
            "style": state.captions.style,
            "position": state.captions.position
        ]
    }

    private func handleAddMotionGraphics(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        guard let start = numericDouble(request["start"]),
              let end = numericDouble(request["end"]),
              let template = request["template"] as? String else {
            throw BridgeError.message("add_motion_graphics requires numeric start, end, and template.")
        }
        let scene = CatchMotionGraphicScene(
            id: (request["id"] as? String) ?? "mg-\(UUID().uuidString.prefix(8))",
            start: start,
            end: end,
            template: template,
            title: request["title"] as? String,
            subtitle: request["subtitle"] as? String,
            html: request["html"] as? String,
            takeover: (request["takeover"] as? Bool) ?? false
        )
        let state = try editEngine.addMotionGraphics(projectDir: projectDir, scene: scene)
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "scene_id": scene.id,
            "motion_graphics_count": state.motionGraphics.count
        ]
    }

    private func handleRenderTake(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        let version = request["version"] as? String
        let quality = (request["quality"] as? String) ?? "standard"
        let dryRun = (request["dry_run"] as? Bool) ?? false

        let result = try editEngine.renderTake(
            projectDir: projectDir,
            version: version,
            quality: quality,
            dryRun: dryRun
        )
        var payload: [String: Any] = [
            "ok": true,
            "project_dir": projectDir.path,
            "version": result.version,
            "output_mp4_path": result.outputMP4Path,
            "composition_html_path": result.compositionHTMLPath,
            "command": result.command,
            "dry_run": result.dryRun
        ]
        if let dur = result.durationSeconds {
            payload["duration_seconds"] = dur
        }
        return payload
    }

    private func handleQATake(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        let version = request["version"] as? String
        let videoPath: String?
        if let raw = request["video_path"] as? String, !raw.isEmpty {
            videoPath = try validateNoTraversal(raw).path
        } else {
            videoPath = nil
        }
        let skipSemantic = (request["skip_semantic"] as? Bool) ?? true
        let skipFrames = (request["skip_frames"] as? Bool) ?? true
        let requireLayers = (request["require_layers"] as? [String]) ?? ["technical"]

        let result = try editEngine.qaTake(
            projectDir: projectDir,
            version: version,
            videoPath: videoPath,
            skipSemantic: skipSemantic,
            skipFrames: skipFrames,
            requireLayers: requireLayers
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "version": result.version,
            "verdict": result.verdict,
            "exit_code": Int(result.exitCode),
            "report_json_path": result.reportJSONPath,
            "report_md_path": result.reportMarkdownPath,
            "inspect_dir_path": result.inspectDirPath,
            "report": result.report
        ]
    }

    // MARK: - Podcast-to-Clips & Brand Kit Handlers

    private func handleImportMedia(_ request: [String: Any]) throws -> [String: Any] {
        guard let rawPath = request["media_path"] as? String, !rawPath.isEmpty else {
            throw BridgeError.message("media_path is required.")
        }
        let mediaURL = try validateNoTraversal(rawPath)
        let title = request["title"] as? String
        let transcriptPath: String?
        if let rawTx = request["transcript_path"] as? String, !rawTx.isEmpty {
            transcriptPath = try validateNoTraversal(rawTx).path
        } else {
            transcriptPath = nil
        }
        let briefPath: String?
        if let rawBrief = request["brief_path"] as? String, !rawBrief.isEmpty {
            briefPath = try validateNoTraversal(rawBrief).path
        } else {
            briefPath = nil
        }

        let result = try ExternalMediaImporter.importFile(
            at: mediaURL,
            title: title,
            transcriptPath: transcriptPath,
            briefPath: briefPath,
            historyStore: historyStore,
            runtime: editEngine.runtime
        )
        var payload: [String: Any] = [
            "ok": true,
            "media_path": result.sourceURL.path,
            "title": result.title,
            "handoff_path": result.handoffURL.path,
            "history_item_id": result.historyItem.id.uuidString,
            "duration_seconds": result.probe.durationSeconds,
            "has_video": result.probe.hasVideo,
            "has_audio": result.probe.hasAudio
        ]
        if let w = result.probe.width { payload["width"] = w }
        if let h = result.probe.height { payload["height"] = h }
        if let fps = result.probe.fps { payload["fps"] = fps }
        if let vCodec = result.probe.videoCodec { payload["video_codec"] = vCodec }
        if let aCodec = result.probe.audioCodec { payload["audio_codec"] = aCodec }
        if let proj = result.projectDir { payload["project_dir"] = proj.path }
        if let wordCount = result.attachedTranscriptWordCount {
            payload["attached_transcript_word_count"] = wordCount
        }
        if let briefSrc = result.attachedBriefSourcePath {
            payload["attached_brief_path"] = briefSrc
        }
        return payload
    }

    private func handleImportBrandFolder(_ request: [String: Any]) throws -> [String: Any] {
        guard let rawFolder = request["folder_path"] as? String, !rawFolder.isEmpty else {
            throw BridgeError.message("folder_path is required.")
        }
        let folderURL = try validateNoTraversal(rawFolder)
        let preferredName = request["name"] as? String
        let preferredSlug = request["slug"] as? String
        let shouldSave = (request["save"] as? Bool) ?? true

        let scan = try BrandFolderImporter.scanFolder(
            at: folderURL,
            preferredName: preferredName,
            preferredSlug: preferredSlug
        )
        var payload: [String: Any] = [
            "ok": true,
            "folder_path": scan.folderPath,
            "saved": shouldSave,
            "summary_notes": scan.summaryNotes,
            "extracted_hex_colors": scan.extractedHexColors,
            "fonts_count": scan.fonts.count,
            "logo_candidates_count": scan.logoCandidates.count,
            "intro_candidates_count": scan.introCandidates.count,
            "outro_candidates_count": scan.outroCandidates.count,
            "music_bed_candidates_count": scan.musicBedCandidates.count,
            "sfx_files_count": scan.sfxFiles.count,
            "scan": scan.jsonDictionary()
        ]
        if shouldSave {
            let saved = try brandKitStore.saveKit(scan.suggestedKit)
            payload["file_path"] = saved.fileURL.path
            payload["preview_html_path"] = saved.previewHTMLURL.path
            payload["brand_kit"] = saved.kit.jsonDictionary()
        } else {
            payload["brand_kit"] = scan.suggestedKit.jsonDictionary()
        }
        return payload
    }

    private func handleListBrandKits(_ request: [String: Any]) -> [String: Any] {
        let seedIfEmpty = (request["seed_starter_if_empty"] as? Bool) ?? false
        let kits = brandKitStore.listKits(seedStarterIfEmpty: seedIfEmpty)
        return [
            "ok": true,
            "count": kits.count,
            "directory": brandKitStore.directory.path,
            "brand_kits": kits.map { $0.jsonDictionary() }
        ]
    }

    private func handleSaveBrandKit(_ request: [String: Any]) throws -> [String: Any] {
        let requestedSlug = (request["slug"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedName = (request["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Load existing kit when updating by slug or name
        var kit: BrandKit
        if let slug = requestedSlug, !slug.isEmpty, let existing = brandKitStore.loadKit(idOrSlug: slug) {
            kit = existing
        } else if let name = requestedName, !name.isEmpty, let existing = brandKitStore.loadKit(idOrSlug: name) {
            kit = existing
        } else {
            guard let name = requestedName, !name.isEmpty else {
                throw BridgeError.message("name is required when creating a new Brand Kit.")
            }
            kit = BrandKit(slug: requestedSlug ?? name, name: name)
        }

        if let name = requestedName, !name.isEmpty { kit.name = name }
        if let slug = requestedSlug, !slug.isEmpty { kit.slug = BrandKit.slugify(slug) }
        if let primary = request["primary_color"] as? String { kit.primaryColor = primary }
        if let secondary = request["secondary_color"] as? String { kit.secondaryColor = secondary }
        if let accent = request["accent_color"] as? String { kit.accentColor = accent }
        if let text = request["text_color"] as? String { kit.textColor = text }
        if let bg = request["background"] as? [String: Any] {
            kit.background = CatchBackgroundStyle(
                type: (bg["type"] as? String) ?? kit.background.type,
                value: (bg["value"] as? String) ?? kit.background.value,
                gradient: bg["gradient"] as? [String] ?? kit.background.gradient
            )
        }
        if let font = request["font_family"] as? String {
            kit.fontFamily = font
            kit.captionConfig.fontFamily = font
        }
        if let hookSize = numericDouble(request["hook_headline_font_size"]) {
            kit.hookHeadlineFontSize = hookSize
        }
        if let cap = request["caption_config"] as? [String: Any] {
            kit.captionConfig = CatchCaptionConfig(
                enabled: (cap["enabled"] as? Bool) ?? kit.captionConfig.enabled,
                style: (cap["style"] as? String) ?? kit.captionConfig.style,
                position: (cap["position"] as? String) ?? kit.captionConfig.position,
                fontFamily: (cap["font_family"] as? String) ?? kit.captionConfig.fontFamily,
                fontSize: numericDouble(cap["font_size"]) ?? kit.captionConfig.fontSize,
                highlightColor: (cap["highlight_color"] as? String) ?? kit.captionConfig.highlightColor,
                maxWordsPerLine: (cap["max_words_per_line"] as? Int) ?? kit.captionConfig.maxWordsPerLine
            )
        }
        if let ratio = request["default_aspect_ratio"] as? String { kit.defaultAspectRatio = ratio }
        if let crop = request["crop_mode"] as? String { kit.cropMode = crop }
        if let pad = numericDouble(request["padding"]) { kit.padding = pad }
        if let rad = numericDouble(request["corner_radius"]) { kit.cornerRadius = rad }
        if let shadow = request["shadow"] as? Bool { kit.shadow = shadow }

        if let logo = request["logo_path"] as? String {
            kit.logoPath = logo.isEmpty ? nil : try validateNoTraversal(logo).path
        }
        if let logoPos = request["logo_position"] as? String { kit.logoPosition = logoPos }
        if let intro = request["intro_path"] as? String {
            kit.introPath = intro.isEmpty ? nil : try validateNoTraversal(intro).path
        }
        if let outro = request["outro_path"] as? String {
            kit.outroPath = outro.isEmpty ? nil : try validateNoTraversal(outro).path
        }
        if let music = request["music_bed_path"] as? String {
            kit.musicBedPath = music.isEmpty ? nil : try validateNoTraversal(music).path
        }
        if let gain = numericDouble(request["music_gain_db"]) { kit.musicGainDB = gain }
        if let sfx = request["sfx_library_dir"] as? String {
            kit.sfxLibraryDir = sfx.isEmpty ? nil : try validateNoTraversal(sfx).path
        }

        if let rawRules = request["dated_rules"] as? [[String: Any]] {
            var parsed: [BrandKitRule] = []
            for r in rawRules {
                guard let ruleText = r["rule"] as? String, !ruleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                parsed.append(BrandKitRule(
                    id: (r["id"] as? String) ?? "rule-\(UUID().uuidString.prefix(8))",
                    date: (r["date"] as? String) ?? BrandKitRule.todayISOString(),
                    rule: ruleText,
                    source: (r["source"] as? String) ?? "mcp"
                ))
            }
            kit.datedRules = parsed
        }
        if let appendRule = request["append_rule"] as? String, !appendRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            kit.datedRules.append(BrandKitRule(
                date: (request["append_rule_date"] as? String) ?? BrandKitRule.todayISOString(),
                rule: appendRule,
                source: (request["append_rule_source"] as? String) ?? "revision"
            ))
        }

        let saved = try brandKitStore.saveKit(kit)
        return [
            "ok": true,
            "file_path": saved.fileURL.path,
            "preview_html_path": saved.previewHTMLURL.path,
            "brand_kit": saved.kit.jsonDictionary()
        ]
    }

    private func handleScoreEpisodeMoments(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveOrInitProjectDirectory(from: request)
        let targetCount = request["target_count"] as? Int
        let minDuration = numericDouble(request["min_duration"])
        let maxDuration = numericDouble(request["max_duration"])
        let paddingMs = numericDouble(request["padding_ms"]) ?? 120.0
        let searchWindowMs = numericDouble(request["search_window_ms"]) ?? 200.0
        let skipBrief = (request["skip_brief"] as? Bool) ?? false

        let plan = try clipPipelineEngine.scoreMoments(
            projectDir: projectDir,
            targetCount: targetCount,
            minDuration: minDuration,
            maxDuration: maxDuration,
            paddingMs: paddingMs,
            searchWindowMs: searchWindowMs,
            skipBrief: skipBrief
        )
        var payload: [String: Any] = [
            "ok": true,
            "project_dir": projectDir.path,
            "clips_plan_path": ClipPipelineEngine.clipsPlanURL(in: projectDir).path,
            "clips_count": plan.clips.count,
            "plan": plan.jsonDictionary()
        ]
        if let excluded = plan.excludedByBriefCount {
            payload["excluded_by_brief_count"] = excluded
        }
        return payload
    }

    private func handleUpdateClipPlan(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        let brandKitID = request["brand_kit_id"] as? String
        let approveAll = request["approve_all"] as? Bool
        let reorderIDs = request["reorder_ids"] as? [String]

        var patches: [ClipPipelineEngine.ClipPatch] = []
        if let rawClips = request["clips"] as? [[String: Any]] {
            for entry in rawClips {
                guard let id = entry["id"] as? String, !id.isEmpty else {
                    throw BridgeError.message("Each item in clips must include string id.")
                }
                patches.append(ClipPipelineEngine.ClipPatch(
                    id: id,
                    title: entry["title"] as? String,
                    hookText: entry["hook_text"] as? String,
                    rawStart: numericDouble(entry["raw_start"] ?? entry["start"]),
                    rawEnd: numericDouble(entry["raw_end"] ?? entry["end"]),
                    approved: entry["approved"] as? Bool,
                    cropMode: entry["crop_mode"] as? String,
                    aspectRatios: entry["aspect_ratios"] as? [String]
                ))
            }
        }

        let updated = try clipPipelineEngine.updateClipPlan(
            projectDir: projectDir,
            brandKitID: brandKitID,
            patches: patches,
            reorderIDs: reorderIDs,
            approveAll: approveAll,
            decisionSource: .agent
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "clips_plan_path": ClipPipelineEngine.clipsPlanURL(in: projectDir).path,
            "approved_count": updated.clips.filter(\.approved).count,
            "plan": updated.jsonDictionary()
        ]
    }

    private func handleRenderClipBatch(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        let brandKitID = request["brand_kit_id"] as? String
        let allowDefaultBrand = (request["allow_default_brand"] as? Bool) ?? false
        let quality = (request["quality"] as? String) ?? "standard"
        let includeHorizontal = (request["include_horizontal"] as? Bool) ?? false

        let summary = try clipPipelineEngine.renderApprovedClips(
            projectDir: projectDir,
            brandKitID: brandKitID,
            allowDefaultBrand: allowDefaultBrand,
            quality: quality,
            includeHorizontal: includeHorizontal
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "render_results_path": ClipPipelineEngine.renderResultsURL(in: projectDir).path,
            "summary": summary.jsonDictionary()
        ]
    }

    private func handleExportClipDeliverables(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        guard let rawDest = request["destination_dir"] as? String, !rawDest.isEmpty else {
            throw BridgeError.message("destination_dir is required.")
        }
        let destURL = try validateNoTraversal(rawDest)
        let bundle = try clipPipelineEngine.exportClipDeliverables(
            projectDir: projectDir,
            destinationDir: destURL
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "deliverables": bundle.jsonDictionary()
        ]
    }

    // MARK: - Project Memory, Cut Brief, Transcript Search & Timeline XML Handlers (Milestone D)

    private func handleGetProjectMemory(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveOrInitProjectDirectory(from: request)
        let memory = ProjectMemoryStore.load(in: projectDir)
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "memory_path": ProjectMemoryStore.memoryFileURL(in: projectDir).path,
            "memory": memory.jsonDictionary()
        ]
    }

    private func handleAddProjectNote(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveOrInitProjectDirectory(from: request)
        let text = request["text"] as? String
        let brief = request["brief"] as? String
        let linkURL = request["link_url"] as? String
        let linkTitle = request["link_title"] as? String
        let linkNote = request["link_note"] as? String
        let sourceRaw = (request["source"] as? String) ?? "agent"
        let source = ProjectNoteSource(rawValue: sourceRaw) ?? .agent

        let hasText = !(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasBrief = brief != nil
        let hasLink = !(linkURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        guard hasText || hasBrief || hasLink else {
            throw BridgeError.message("Provide at least one of text, brief, or link_url.")
        }

        var updated = ProjectMemoryStore.load(in: projectDir)
        if let brief {
            updated = try ProjectMemoryStore.setBrief(brief, in: projectDir, source: source)
        }
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated = try ProjectMemoryStore.appendNote(text: text, source: source, in: projectDir)
        }
        if let linkURL, !linkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated = try ProjectMemoryStore.addReferenceLink(url: linkURL, title: linkTitle, note: linkNote, in: projectDir)
        }

        return [
            "ok": true,
            "project_dir": projectDir.path,
            "memory_path": ProjectMemoryStore.memoryFileURL(in: projectDir).path,
            "memory": updated.jsonDictionary()
        ]
    }

    private func handleGetCutBriefQuestions(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveOrInitProjectDirectory(from: request)
        let memory = ProjectMemoryStore.load(in: projectDir)
        let state = try? editEngine.loadState(in: projectDir)
        let transcript = try? editEngine.loadTranscript(at: CatchEditEngine.sourceTranscriptURL(in: projectDir))
        let existingPlan = try? clipPipelineEngine.loadClipPlan(in: projectDir)
        let kitSlug = existingPlan?.brandKitID ?? state?.brandKitID
        let brandKit = kitSlug.flatMap { brandKitStore.loadKit(idOrSlug: $0) }
        let sourceDuration = state?.sourceDuration ?? (transcript?.words.last?.end ?? 0)

        let questions = CutBriefQuestionGenerator.questions(
            memory: memory,
            transcript: transcript,
            brandKit: brandKit,
            sourceDuration: sourceDuration
        )
        let suggested = CutBriefQuestionGenerator.suggestedCutBrief(
            memory: memory,
            transcript: transcript,
            brandKit: brandKit,
            sourceDuration: sourceDuration
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "has_cut_brief": memory.cutBrief != nil,
            "questions": questions.map { $0.jsonDictionary() },
            "suggested_brief": suggested.jsonDictionary()
        ]
    }

    private func handleSaveCutBrief(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveOrInitProjectDirectory(from: request)
        let memory = ProjectMemoryStore.load(in: projectDir)
        let state = try? editEngine.loadState(in: projectDir)
        let transcript = try? editEngine.loadTranscript(at: CatchEditEngine.sourceTranscriptURL(in: projectDir))
        let existingPlan = try? clipPipelineEngine.loadClipPlan(in: projectDir)
        let kitSlug = existingPlan?.brandKitID ?? state?.brandKitID
        let brandKit = kitSlug.flatMap { brandKitStore.loadKit(idOrSlug: $0) }
        let defaults = CutBriefQuestionGenerator.suggestedCutBrief(
            memory: memory,
            transcript: transcript,
            brandKit: brandKit,
            sourceDuration: state?.sourceDuration ?? 0
        )

        let platform: CutBriefPlatform
        if let rawPlatform = request["platform"] as? String {
            guard let parsed = CutBriefPlatform(rawValue: rawPlatform) else {
                throw CutBriefError.invalidPlatform(rawPlatform)
            }
            platform = parsed
        } else {
            platform = defaults.platform
        }

        let tone: CutBriefTone
        if let rawTone = request["tone"] as? String {
            guard let parsed = CutBriefTone(rawValue: rawTone) else {
                throw CutBriefError.invalidTone(rawTone)
            }
            tone = parsed
        } else {
            tone = defaults.tone
        }

        let targetCount = (request["target_clip_count"] as? Int) ?? defaults.targetClipCount
        let minDur = numericDouble(request["min_duration"]) ?? platform.defaultDurationRange.min
        let maxDur = numericDouble(request["max_duration"]) ?? platform.defaultDurationRange.max
        let mustInclude = (request["must_include"] as? [String]) ?? defaults.mustInclude
        let exclude = (request["exclude"] as? [String]) ?? defaults.exclude
        let cta = (request["call_to_action"] as? String) ?? defaults.callToAction

        let brief = CutBrief(
            platform: platform,
            targetClipCount: targetCount,
            minDuration: minDur,
            maxDuration: maxDur,
            tone: tone,
            mustInclude: mustInclude,
            exclude: exclude,
            callToAction: cta
        )
        let updated = try ProjectMemoryStore.setCutBrief(brief, in: projectDir)
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "hash": brief.hash,
            "cut_brief": brief.jsonDictionary(),
            "memory_path": ProjectMemoryStore.memoryFileURL(in: projectDir).path,
            "updated_at": updated.updatedAt
        ]
    }

    private func handleSearchTranscript(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        guard let rawQuery = request["query"] as? String else {
            throw BridgeError.message("query is required.")
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw BridgeError.message("query must not be empty.")
        }
        let limit = max(1, min(50, (request["limit"] as? Int) ?? 20))

        let txURL = CatchEditEngine.sourceTranscriptURL(in: projectDir)
        let doc = try editEngine.loadTranscript(at: txURL)
        let words = doc.words
        guard !words.isEmpty else {
            return [
                "ok": true,
                "project_dir": projectDir.path,
                "query": query,
                "count": 0,
                "hits": []
            ]
        }

        func normalizeToken(_ s: String) -> String {
            let scalars = s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" }
            return String(String.UnicodeScalarView(scalars))
        }

        let queryTokens = query.split { $0.isWhitespace || $0.isNewline }.map(String.init).map(normalizeToken).filter { !$0.isEmpty }
        let normalizedWords = words.map { normalizeToken($0.text) }
        var hits: [[String: Any]] = []

        if !queryTokens.isEmpty && words.count >= queryTokens.count {
            let spanLen = queryTokens.count
            let contextWindow = 6
            var idx = 0
            while idx <= words.count - spanLen && hits.count < limit {
                var matched = true
                for offset in 0..<spanLen {
                    let wordTok = normalizedWords[idx + offset]
                    let qTok = queryTokens[offset]
                    if spanLen == 1 {
                        if !wordTok.contains(qTok) {
                            matched = false
                            break
                        }
                    } else if wordTok != qTok {
                        matched = false
                        break
                    }
                }
                if matched {
                    let startWord = words[idx]
                    let endWord = words[idx + spanLen - 1]
                    let matchedText = words[idx..<(idx + spanLen)].map(\.text).joined(separator: " ")
                    let beforeStart = max(0, idx - contextWindow)
                    let beforeText = beforeStart < idx ? words[beforeStart..<idx].map(\.text).joined(separator: " ") : ""
                    let afterStart = idx + spanLen
                    let afterEnd = min(words.count, afterStart + contextWindow)
                    let afterText = afterStart < afterEnd ? words[afterStart..<afterEnd].map(\.text).joined(separator: " ") : ""

                    hits.append([
                        "start": startWord.start,
                        "end": endWord.end,
                        "text": matchedText,
                        "context_before": beforeText,
                        "context_after": afterText
                    ])
                    idx += spanLen
                } else {
                    idx += 1
                }
            }
        }

        return [
            "ok": true,
            "project_dir": projectDir.path,
            "query": query,
            "count": hits.count,
            "hits": hits
        ]
    }

    private func handleExportTimelineXML(_ request: [String: Any]) throws -> [String: Any] {
        let projectDir = try resolveProjectDirectory(from: request)
        guard let rawDest = request["destination_dir"] as? String, !rawDest.isEmpty else {
            throw BridgeError.message("destination_dir is required.")
        }
        let destDir = try validateNoTraversal(rawDest)
        let layoutRaw = (request["layout"] as? String) ?? "both"
        guard let layout = XMEMLLayout(flexibleRawValue: layoutRaw) else {
            throw BridgeError.message("layout must be one of: both, stringOut, perClip.")
        }
        let state = try editEngine.loadState(in: projectDir)
        let plan = try clipPipelineEngine.loadClipPlan(in: projectDir)
        let approvedCount = plan.clips.filter(\.approved).count

        let requestedName = (request["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName: String
        if let requestedName, !requestedName.isEmpty {
            guard !requestedName.contains("/") && !requestedName.contains("..") else {
                throw BridgeError.message("filename must not contain path separators or traversal.")
            }
            fileName = requestedName.hasSuffix(".xml") ? requestedName : "\(requestedName).xml"
        } else {
            fileName = "\(BrandKit.slugify(state.name))-selects.xml"
        }
        let destFile = destDir.appendingPathComponent(fileName)
        let written = try clipPipelineEngine.exportTimelineXML(
            projectDir: projectDir,
            destination: destFile,
            layout: layout,
            sequenceName: request["sequence_name"] as? String
        )
        return [
            "ok": true,
            "project_dir": projectDir.path,
            "xml_path": written.path,
            "layout": layout.rawValue,
            "approved_clip_count": approvedCount
        ]
    }

    private func resolveOrInitProjectDirectory(from request: [String: Any]) throws -> URL {
        let projectDir = try resolveProjectDirectory(from: request)
        if !FileManager.default.fileExists(atPath: CatchEditEngine.stateFileURL(in: projectDir).path) {
            let takeURL = try resolveTakeURL(from: request)
            _ = try editEngine.initEditProject(takeURL: takeURL)
        }
        return projectDir
    }

    private func numericDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }
}
