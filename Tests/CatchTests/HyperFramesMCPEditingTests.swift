import AVFoundation
import CoreMedia
import CoreVideo
import XCTest
@testable import CatchCore

final class HyperFramesMCPEditingTests: XCTestCase {

    // MARK: - Helpers

    private final class MockEditingRuntime: VideoEditingRuntime, @unchecked Sendable {
        let runtimeKind: VideoEditingRuntimeKind = .localMac
        let base: LocalMacVideoEditingRuntime
        let fakeHyperFramesPath: String
        let fakeVideoQADir: String
        let fakeNodePath: String

        init(base: LocalMacVideoEditingRuntime, fakeHyperFramesPath: String, fakeVideoQADir: String, fakeNodePath: String) {
            self.base = base
            self.fakeHyperFramesPath = fakeHyperFramesPath
            self.fakeVideoQADir = fakeVideoQADir
            self.fakeNodePath = fakeNodePath
        }

        func diagnose() -> VideoEditingDoctorReport { base.diagnose() }
        func subprocessEnvironment() -> [String: String] { base.subprocessEnvironment() }

        func resolve(_ tool: VideoEditingToolID) -> ResolvedRuntimeTool {
            switch tool {
            case .hyperframes:
                return ResolvedRuntimeTool(toolID: .hyperframes, path: fakeHyperFramesPath, source: .settingsOverride, isAvailable: true)
            case .videoQA:
                return ResolvedRuntimeTool(toolID: .videoQA, path: fakeVideoQADir, source: .settingsOverride, isAvailable: true)
            case .node:
                return ResolvedRuntimeTool(toolID: .node, path: fakeNodePath, source: .settingsOverride, version: "22.0.0", isAvailable: true)
            default:
                return base.resolve(tool)
            }
        }
    }

    private struct HybridCommandExecutor: EditCommandExecutor {
        let fakeHyperFramesPath: String
        let fakeVideoQADir: String
        let renderedFixtureURL: URL

        func execute(
            executable: String,
            arguments: [String],
            workingDirectory: URL?,
            environment: [String: String],
            timeoutSeconds: TimeInterval
        ) -> RuntimeProbeOutput? {
            if executable == fakeHyperFramesPath {
                if let outIdx = arguments.firstIndex(of: "--output"), outIdx + 1 < arguments.count {
                    let dst = URL(fileURLWithPath: arguments[outIdx + 1])
                    try? FileManager.default.copyItem(at: renderedFixtureURL, to: dst)
                    return RuntimeProbeOutput(exitCode: 0, stdout: "rendered \(dst.lastPathComponent)")
                }
                return RuntimeProbeOutput(exitCode: 1, stdout: "", stderr: "missing --output")
            }
            if executable.hasPrefix(fakeVideoQADir) || arguments.contains(where: { $0.contains("qa-video.ts") }) {
                if let outIdx = arguments.firstIndex(of: "--out"), outIdx + 1 < arguments.count {
                    let outDir = URL(fileURLWithPath: arguments[outIdx + 1], isDirectory: true)
                    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                    let reportObj: [String: Any] = [
                        "verdict": "PASS",
                        "layers": [
                            "technical": ["status": "pass"],
                            "transcript": ["status": "pass"],
                            "semantic": ["status": "skipped"]
                        ],
                        "issues": []
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: reportObj, options: [.prettyPrinted]) {
                        try? data.write(to: outDir.appendingPathComponent("qa-report.json"))
                        try? "# QA Report: PASS\n".write(to: outDir.appendingPathComponent("qa-report.md"), atomically: true, encoding: .utf8)
                        return RuntimeProbeOutput(exitCode: 0, stdout: String(decoding: data, as: UTF8.self))
                    }
                }
                return RuntimeProbeOutput(exitCode: 2, stdout: "", stderr: "missing --out")
            }
            // Real execution for editor.py, remap-transcript.py, ffmpeg, etc.
            return ProcessEditCommandExecutor().execute(
                executable: executable,
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment,
                timeoutSeconds: timeoutSeconds
            )
        }
    }

    private func mcpScriptURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("scripts/catch-studio-mcp.py")
    }

    private func sendMCPRequests(
        _ messages: [[String: Any]],
        captureKey: String? = nil
    ) async throws -> [[String: Any]] {
        let script = mcpScriptURL()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = [script.path]
                var env = ProcessInfo.processInfo.environment.filter { $0.key != "CATCH_CAPTURE_KEY" }
                if let captureKey { env["CATCH_CAPTURE_KEY"] = captureKey }
                process.environment = env
                let input = Pipe()
                let output = Pipe()
                process.standardInput = input
                process.standardOutput = output
                do {
                    try process.run()
                    for message in messages {
                        let data = try JSONSerialization.data(withJSONObject: message)
                        input.fileHandleForWriting.write(data + Data([10]))
                    }
                    try input.fileHandleForWriting.close()
                    let raw = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    let lines = String(decoding: raw, as: UTF8.self).split(separator: "\n")
                    let parsed: [[String: Any]] = try lines.map { line in
                        guard let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                            throw NSError(domain: "MCPTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Non-JSON MCP reply"])
                        }
                        return obj
                    }
                    continuation.resume(returning: parsed)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func parseToolPayload(_ reply: [String: Any]) throws -> (payload: [String: Any], isError: Bool) {
        let result = try XCTUnwrap(reply["result"] as? [String: Any], "Expected result in reply: \(reply)")
        let isError = (result["isError"] as? Bool) ?? false
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return (payload, isError)
    }

    private func writeSyntheticMP4(to url: URL, width: Int = 320, height: Int = 240, durationSeconds: Double = 3.0) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let steps = max(2, Int((durationSeconds / 0.1).rounded()))
        for i in 0...steps {
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(for: .milliseconds(2))
            }
            let pb = try XCTUnwrap(ScreenRecordingStudio.makeSolidPixelBuffer(width: width, height: height))
            let pts = CMTime(value: CMTimeValue(i * 60), timescale: 600)
            XCTAssertTrue(adaptor.append(pb, withPresentationTime: pts))
        }
        input.markAsFinished()
        let ok: Bool = await withCheckedContinuation { continuation in
            writer.finishWriting {
                continuation.resume(returning: writer.status == .completed)
            }
        }
        XCTAssertTrue(ok)
    }

    // MARK: - Tests

    @MainActor
    func testDisabledBridgeDeniesAllEditingAndCaptureTools() async throws {
        let bridge = LocalStudioBridge.shared
        bridge.disable()
        XCTAssertFalse(bridge.enabled)

        let replies = try await sendMCPRequests([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "list_takes", "arguments": [:]]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "selected_take", "arguments": [:]]],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "init_edit_project", "arguments": [:]]]
        ])
        XCTAssertEqual(replies.count, 3)
        for reply in replies {
            let (payload, isError) = try parseToolPayload(reply)
            XCTAssertTrue(isError)
            XCTAssertTrue((payload["error"] as? String)?.contains("unavailable or disabled") == true)
        }
    }

    @MainActor
    func testToolsListEnforcesCaptureKeySeparation() async throws {
        // Without CATCH_CAPTURE_KEY: only editing/orchestration tools appear; capture tools are hidden & rejected
        let withoutKey = try await sendMCPRequests([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": [:]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "status", "arguments": [:]]]
        ], captureKey: nil)
        let toolsNoKey = try XCTUnwrap((withoutKey[0]["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let namesNoKey = Set(toolsNoKey.compactMap { $0["name"] as? String })
        XCTAssertTrue(namesNoKey.contains("list_takes"))
        XCTAssertTrue(namesNoKey.contains("selected_take"))
        XCTAssertTrue(namesNoKey.contains("init_edit_project"))
        XCTAssertTrue(namesNoKey.contains("transcribe_take"))
        XCTAssertTrue(namesNoKey.contains("cut_by_transcript"))
        XCTAssertTrue(namesNoKey.contains("tighten_pauses"))
        XCTAssertTrue(namesNoKey.contains("set_layout_and_framing"))
        XCTAssertTrue(namesNoKey.contains("add_zoom"))
        XCTAssertTrue(namesNoKey.contains("add_callout"))
        XCTAssertTrue(namesNoKey.contains("set_captions"))
        XCTAssertTrue(namesNoKey.contains("add_motion_graphics"))
        XCTAssertTrue(namesNoKey.contains("render_take"))
        XCTAssertTrue(namesNoKey.contains("qa_take"))
        XCTAssertTrue(namesNoKey.contains("import_edited_take"))
        XCTAssertTrue(namesNoKey.contains("open_review"))
        XCTAssertTrue(namesNoKey.contains("get_project_memory"))
        XCTAssertTrue(namesNoKey.contains("add_project_note"))
        XCTAssertTrue(namesNoKey.contains("get_cut_brief_questions"))
        XCTAssertTrue(namesNoKey.contains("save_cut_brief"))
        XCTAssertTrue(namesNoKey.contains("search_transcript"))
        XCTAssertTrue(namesNoKey.contains("export_timeline_xml"))
        XCTAssertEqual(namesNoKey.count, 29)
        XCTAssertFalse(namesNoKey.contains("start"))
        XCTAssertFalse(namesNoKey.contains("stop"))
        XCTAssertFalse(namesNoKey.contains("status"))
        XCTAssertFalse(namesNoKey.contains("load_script"))
        XCTAssertNotNil(withoutKey[1]["error"], "Calling capture tool without capture key must fail")

        // With CATCH_CAPTURE_KEY: all 36 tools appear (7 capture + 29 editing)
        let withKey = try await sendMCPRequests([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": [:]]
        ], captureKey: "dummy-session-key")
        let toolsWithKey = try XCTUnwrap((withKey[0]["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let namesWithKey = Set(toolsWithKey.compactMap { $0["name"] as? String })
        XCTAssertEqual(namesWithKey.count, 36)
        XCTAssertTrue(namesWithKey.contains("start"))
        XCTAssertTrue(namesWithKey.contains("load_script"))
        XCTAssertTrue(namesWithKey.contains("import_media"))
        XCTAssertTrue(namesWithKey.contains("import_brand_folder"))
        XCTAssertTrue(namesWithKey.contains("render_clip_batch"))
    }

    @MainActor
    func testFullMCPRoundTripAndAllGranularEditingTools() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatchMCPRoundTrip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let historyDir = tmp.appendingPathComponent("History", isDirectory: true)
        let takeDir = historyDir.appendingPathComponent("Recordings/DemoTake", isDirectory: true)
        try FileManager.default.createDirectory(at: takeDir, withIntermediateDirectories: true)

        let screenURL = takeDir.appendingPathComponent("DemoTake-screen.mp4")
        let cameraURL = takeDir.appendingPathComponent("DemoTake-camera.mp4")
        let compositeURL = takeDir.appendingPathComponent("DemoTake-composite.mp4")
        let renderFixtureURL = tmp.appendingPathComponent("render-fixture.mp4")
        try await writeSyntheticMP4(to: screenURL, width: 640, height: 360, durationSeconds: 3.2)
        try await writeSyntheticMP4(to: cameraURL, width: 320, height: 240, durationSeconds: 3.2)
        try await writeSyntheticMP4(to: compositeURL, width: 640, height: 360, durationSeconds: 3.2)
        try await writeSyntheticMP4(to: renderFixtureURL, width: 640, height: 360, durationSeconds: 2.0)

        let rawScreenStamp = try TakeMediaStamp.from(url: screenURL, requireMP4: true)

        // Write captions sidecar (used by transcribe_take) with a deliberate pause + filler word ("um") + retake phrase
        let cues = [
            CaptionCue(start: 0.0, end: 0.6, text: "Hello everyone"),
            CaptionCue(start: 0.65, end: 1.0, text: "um bad take"),
            CaptionCue(start: 2.1, end: 2.9, text: "welcome to Catch")
        ]
        try TakeCaptions.save(cues, for: screenURL)

        let bundle = RecordedTakeBundle(
            primaryVideoURL: screenURL,
            compositePreviewURL: compositeURL,
            screenVideoURL: screenURL,
            cameraVideoURL: cameraURL,
            cameraResolution: "320×240",
            takeDirectoryURL: takeDir
        )
        let handoff = try TakeHandoffStore.buildHandoff(
            for: screenURL,
            bundle: bundle,
            script: "Hello everyone, welcome to Catch.",
            editNotes: "Remove bad take and tighten pauses."
        )
        try TakeHandoffStore.write(handoff, for: screenURL)

        let testHistory = HistoryStore(rootDirectory: historyDir)
        let poster = CaptureEngine.makeSyntheticImage(width: 320, height: 180, label: "Demo")
        _ = testHistory.recordExistingMedia(poster: poster, fileURL: screenURL, title: "DemoTake", mediaType: .video)

        // Fake hyperframes + video-qa executables backed by HybridCommandExecutor
        let fakeBin = tmp.appendingPathComponent("fakebin", isDirectory: true)
        let fakeQADir = tmp.appendingPathComponent("fakeqa", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeQADir, withIntermediateDirectories: true)
        let fakeHF = fakeBin.appendingPathComponent("hyperframes")
        let fakeNode = fakeBin.appendingPathComponent("node")
        try "#!/bin/sh\nexit 0\n".write(to: fakeHF, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nexit 0\n".write(to: fakeNode, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeHF.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeNode.path)

        let mockRuntime = MockEditingRuntime(
            base: LocalMacVideoEditingRuntime(),
            fakeHyperFramesPath: fakeHF.path,
            fakeVideoQADir: fakeQADir.path,
            fakeNodePath: fakeNode.path
        )
        let engine = CatchEditEngine(
            runtime: mockRuntime,
            executor: HybridCommandExecutor(
                fakeHyperFramesPath: fakeHF.path,
                fakeVideoQADir: fakeQADir.path,
                renderedFixtureURL: renderFixtureURL
            )
        )

        let bridge = LocalStudioBridge.shared
        let prevHistory = bridge.historyStore
        let prevEngine = bridge.editEngine
        let prevReviewHandler = bridge.openReviewTakeHandler
        var openedReviewURLs: [URL] = []
        defer {
            bridge.disable()
            bridge.historyStore = prevHistory
            bridge.editEngine = prevEngine
            bridge.openReviewTakeHandler = prevReviewHandler
        }

        bridge.historyStore = testHistory
        bridge.editEngine = engine
        bridge.openReviewTakeHandler = { url in openedReviewURLs.append(url) }
        bridge.enable()
        XCTAssertTrue(bridge.enabled, bridge.error ?? "Bridge failed to start")
        try await bridge.selectTake(screenURL)

        // 1. Pre-init error check: calling add_zoom before init_edit_project fails cleanly
        let preInitReplies = try await sendMCPRequests([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": [
                "name": "add_zoom",
                "arguments": ["start": 0.2, "end": 0.8, "target_x": 0.5, "target_y": 0.5, "scale": 1.5]
            ]]
        ])
        let (prePayload, preErr) = try parseToolPayload(preInitReplies[0])
        XCTAssertTrue(preErr)
        XCTAssertTrue((prePayload["error"] as? String)?.contains("init_edit_project") == true)

        // 2. Round-trip workflow across ALL 15 editing & orchestration tools (NO capture_key!)
        let workflowReplies = try await sendMCPRequests([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "list_takes", "arguments": ["limit": 10]]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "selected_take", "arguments": [:]]],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "init_edit_project", "arguments": ["fps": 30]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "transcribe_take", "arguments": ["engine": "captions_sidecar"]]],
            ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "cut_by_transcript", "arguments": ["remove_phrases": ["bad take"]]]],
            ["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": ["name": "tighten_pauses", "arguments": ["max_pause_seconds": 0.35, "keep_pause_seconds": 0.14, "remove_fillers": true]]],
            ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": [
                "name": "set_layout_and_framing",
                "arguments": [
                    "background": ["type": "gradient", "value": "#0F172A", "gradient": ["#0F172A", "#1D4ED8"]],
                    "padding": 36,
                    "corner_radius": 24,
                    "shadow": true,
                    "aspect_ratio": "16:9",
                    "default_layout": "screen_with_pip",
                    "segments": [
                        ["start": 0.0, "end": 0.5, "layout": "camera_only"],
                        ["start": 0.5, "end": 1.2, "layout": "split_horizontal", "transition": "spring"]
                    ]
                ]
            ]],
            ["jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": [
                "name": "add_zoom",
                "arguments": ["id": "zoom-hero", "start": 0.4, "end": 1.0, "target_x": 0.35, "target_y": 0.45, "scale": 1.6]
            ]],
            ["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": [
                "name": "add_callout",
                "arguments": ["id": "callout-1", "start": 0.3, "end": 1.1, "text": "Key Feature", "style": "pill", "x": 0.5, "y": 0.15]
            ]],
            ["jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": [
                "name": "set_captions",
                "arguments": ["enabled": true, "style": "karaoke", "position": "bottom", "font_size": 48, "max_words_per_line": 4]
            ]],
            ["jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": [
                "name": "add_motion_graphics",
                "arguments": ["id": "intro-card", "start": 0.0, "end": 0.4, "template": "title_card", "title": "Catch Studio", "subtitle": "Local AI Editing", "takeover": true]
            ]],
            ["jsonrpc": "2.0", "id": 12, "method": "tools/call", "params": [
                "name": "render_take",
                "arguments": ["quality": "standard", "dry_run": true]
            ]],
            ["jsonrpc": "2.0", "id": 13, "method": "tools/call", "params": [
                "name": "render_take",
                "arguments": ["version": "v1", "quality": "standard", "dry_run": false]
            ]],
            ["jsonrpc": "2.0", "id": 14, "method": "tools/call", "params": [
                "name": "qa_take",
                "arguments": ["version": "v1", "skip_semantic": true, "skip_frames": true]
            ]]
        ])
        XCTAssertEqual(workflowReplies.count, 14)

        // Verify list_takes
        let (listPayload, listErr) = try parseToolPayload(workflowReplies[0])
        XCTAssertFalse(listErr, "\(listPayload)")
        XCTAssertEqual(listPayload["count"] as? Int, 1)
        let takes = try XCTUnwrap(listPayload["takes"] as? [[String: Any]])
        XCTAssertEqual(takes[0]["screen_mp4_path"] as? String, screenURL.path)
        XCTAssertEqual(takes[0]["camera_mp4_path"] as? String, cameraURL.path)
        XCTAssertEqual(takes[0]["composite_mp4_path"] as? String, compositeURL.path)

        // Verify upgraded selected_take
        let (selPayload, selErr) = try parseToolPayload(workflowReplies[1])
        XCTAssertFalse(selErr, "\(selPayload)")
        XCTAssertEqual(selPayload["mp4_path"] as? String, screenURL.path)
        XCTAssertEqual(selPayload["composite_mp4_path"] as? String, compositeURL.path)
        XCTAssertNotNil(selPayload["timing"])
        XCTAssertNotNil(selPayload["captions"])

        // Verify init_edit_project created sidecar + editor.py project.json
        let (initPayload, initErr) = try parseToolPayload(workflowReplies[2])
        XCTAssertFalse(initErr, "\(initPayload)")
        XCTAssertEqual(initPayload["created"] as? Bool, true)
        let projectDirPath = try XCTUnwrap(initPayload["project_dir"] as? String)
        let projectDir = URL(fileURLWithPath: projectDirPath, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectDir.appendingPathComponent("catch-edit-state.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectDir.appendingPathComponent("edl.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectDir.appendingPathComponent("composition/index.html").path))

        // Verify transcribe_take
        let (txPayload, txErr) = try parseToolPayload(workflowReplies[3])
        XCTAssertFalse(txErr, "\(txPayload)")
        XCTAssertEqual(txPayload["engine"] as? String, "captions_sidecar")
        XCTAssertGreaterThan(txPayload["source_word_count"] as? Int ?? 0, 5)

        // Verify cut_by_transcript removed "bad take"
        let (cutPayload, cutErr) = try parseToolPayload(workflowReplies[4])
        XCTAssertFalse(cutErr, "\(cutPayload)")
        XCTAssertGreaterThanOrEqual(cutPayload["cuts_count"] as? Int ?? 0, 1)
        XCTAssertLessThan(cutPayload["output_duration"] as? Double ?? 99, cutPayload["source_duration"] as? Double ?? 0)

        // Verify tighten_pauses removed long pause + filler "um"
        let (tightenPayload, tightenErr) = try parseToolPayload(workflowReplies[5])
        XCTAssertFalse(tightenErr, "\(tightenPayload)")
        XCTAssertGreaterThan(tightenPayload["total_removed_seconds"] as? Double ?? 0, 0.5)

        // Verify set_layout_and_framing, add_zoom, add_callout, set_captions, add_motion_graphics
        let (layoutPayload, layoutErr) = try parseToolPayload(workflowReplies[6])
        XCTAssertFalse(layoutErr, "\(layoutPayload)")
        XCTAssertEqual(layoutPayload["layout_segments_count"] as? Int, 2)

        let (zoomPayload, zoomErr) = try parseToolPayload(workflowReplies[7])
        XCTAssertFalse(zoomErr, "\(zoomPayload)")
        XCTAssertEqual(zoomPayload["zoom_id"] as? String, "zoom-hero")

        let (calloutPayload, calloutErr) = try parseToolPayload(workflowReplies[8])
        XCTAssertFalse(calloutErr, "\(calloutPayload)")
        XCTAssertEqual(calloutPayload["callout_id"] as? String, "callout-1")

        let (capPayload, capErr) = try parseToolPayload(workflowReplies[9])
        XCTAssertFalse(capErr, "\(capPayload)")
        XCTAssertEqual(capPayload["style"] as? String, "karaoke")

        let (mgPayload, mgErr) = try parseToolPayload(workflowReplies[10])
        XCTAssertFalse(mgErr, "\(mgPayload)")
        XCTAssertEqual(mgPayload["scene_id"] as? String, "intro-card")

        // Verify generated composition HTML + storyboard contain our elements & separate stream tags
        let htmlText = try String(contentsOf: projectDir.appendingPathComponent("composition/index.html"), encoding: .utf8)
        XCTAssertTrue(htmlText.contains("id=\"stream-screen\""))
        XCTAssertTrue(htmlText.contains("id=\"stream-camera\""))
        XCTAssertTrue(htmlText.contains("id=\"callout-1\""))
        XCTAssertTrue(htmlText.contains("id=\"intro-card\""))
        XCTAssertTrue(htmlText.contains("data-style=\"karaoke\""))

        // Verify dry_run render + real versioned render v1
        let (dryPayload, dryErr) = try parseToolPayload(workflowReplies[11])
        XCTAssertFalse(dryErr, "\(dryPayload)")
        XCTAssertEqual(dryPayload["dry_run"] as? Bool, true)

        let (renderPayload, renderErr) = try parseToolPayload(workflowReplies[12])
        XCTAssertFalse(renderErr, "\(renderPayload)")
        let renderedMP4Path = try XCTUnwrap(renderPayload["output_mp4_path"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renderedMP4Path))

        // Verify qa_take returned structured PASS + report paths
        let (qaPayload, qaErr) = try parseToolPayload(workflowReplies[13])
        XCTAssertFalse(qaErr, "\(qaPayload)")
        XCTAssertEqual(qaPayload["verdict"] as? String, "PASS")
        let qaReportPath = try XCTUnwrap(qaPayload["report_json_path"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: qaReportPath))

        // 3. Test import_edited_take, non-destructive guard, and all 3 open_review modes + invalid arguments
        let finalReplies = try await sendMCPRequests([
            // Non-destructive guard: importing raw source screenURL must be rejected
            ["jsonrpc": "2.0", "id": 15, "method": "tools/call", "params": [
                "name": "import_edited_take",
                "arguments": ["rendered_mp4_path": screenURL.path, "version": "bad-overwrite"]
            ]],
            // Valid non-destructive version import
            ["jsonrpc": "2.0", "id": 16, "method": "tools/call", "params": [
                "name": "import_edited_take",
                "arguments": [
                    "rendered_mp4_path": renderedMP4Path,
                    "version": "v1",
                    "qa_verdict": "PASS",
                    "qa_report_path": qaReportPath,
                    "review_url": "http://127.0.0.1:8765/",
                    "notes": "First cut approved"
                ]
            ]],
            // open_review in review_take mode
            ["jsonrpc": "2.0", "id": 17, "method": "tools/call", "params": [
                "name": "open_review",
                "arguments": ["mode": "review_take", "version": "v1"]
            ]],
            // open_review in local_canvas mode (launches real serve-review.py on ephemeral port 0)
            ["jsonrpc": "2.0", "id": 18, "method": "tools/call", "params": [
                "name": "open_review",
                "arguments": ["mode": "local_canvas", "version": "v1", "port": 0]
            ]],
            // open_review in here_now mode
            ["jsonrpc": "2.0", "id": 19, "method": "tools/call", "params": [
                "name": "open_review",
                "arguments": ["mode": "here_now", "version": "v1"]
            ]],
            // Invalid path traversal attempt
            ["jsonrpc": "2.0", "id": 20, "method": "tools/call", "params": [
                "name": "init_edit_project",
                "arguments": ["take_path": "/tmp/../etc/passwd"]
            ]],
            // Invalid zoom scale
            ["jsonrpc": "2.0", "id": 21, "method": "tools/call", "params": [
                "name": "add_zoom",
                "arguments": ["start": 0.1, "end": 0.5, "target_x": 0.5, "target_y": 0.5, "scale": 0.5]
            ]],
            // Re-rendering already-existing v1 must be rejected (immutable render versions)
            ["jsonrpc": "2.0", "id": 22, "method": "tools/call", "params": [
                "name": "render_take",
                "arguments": ["version": "v1", "quality": "standard"]
            ]],
            // selected_take still works after project init & import!
            ["jsonrpc": "2.0", "id": 23, "method": "tools/call", "params": [
                "name": "selected_take",
                "arguments": [:]
            ]]
        ])
        XCTAssertEqual(finalReplies.count, 9)

        // 15: non-destructive violation
        let (badImportPayload, badImportErr) = try parseToolPayload(finalReplies[0])
        XCTAssertTrue(badImportErr)
        XCTAssertTrue((badImportPayload["error"] as? String)?.contains("Refusing to overwrite raw source") == true)

        // 16: valid import linked in HistoryStore + handoff
        let (importPayload, importErr) = try parseToolPayload(finalReplies[1])
        XCTAssertFalse(importErr, "\(importPayload)")
        XCTAssertEqual(importPayload["version"] as? String, "v1")
        XCTAssertEqual(importPayload["qa_verdict"] as? String, "PASS")
        let storedVersions = testHistory.editedVersions(forSourceTakePath: screenURL.path)
        XCTAssertEqual(storedVersions.count, 1)
        XCTAssertEqual(storedVersions[0].renderedMP4Path, renderedMP4Path)
        XCTAssertEqual(storedVersions[0].qaVerdict, "PASS")

        // 17: review_take opened v1
        let (rtPayload, rtErr) = try parseToolPayload(finalReplies[2])
        XCTAssertFalse(rtErr, "\(rtPayload)")
        XCTAssertEqual(rtPayload["target_path"] as? String, renderedMP4Path)
        XCTAssertEqual(openedReviewURLs.last?.path, renderedMP4Path)

        // 18: local_canvas launched serve-review.py on 127.0.0.1 and serves index.html
        let (canvasPayload, canvasErr) = try parseToolPayload(finalReplies[3])
        XCTAssertFalse(canvasErr, "\(canvasPayload)")
        let reviewURLString = try XCTUnwrap(canvasPayload["review_url"] as? String)
        XCTAssertTrue(reviewURLString.hasPrefix("http://127.0.0.1:"))
        let (htmlData, httpResp) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: reviewURLString)))
        XCTAssertEqual((httpResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: htmlData, as: UTF8.self).contains("Catch Review"))

        // 19: here_now prepared review directory
        let (hnPayload, hnErr) = try parseToolPayload(finalReplies[4])
        XCTAssertFalse(hnErr, "\(hnPayload)")
        XCTAssertEqual(hnPayload["mode"] as? String, "here_now")

        // 20, 21, 22: invalid traversal, invalid zoom scale, duplicate version all rejected
        XCTAssertTrue(try parseToolPayload(finalReplies[5]).isError)
        XCTAssertTrue(try parseToolPayload(finalReplies[6]).isError)
        XCTAssertTrue(try parseToolPayload(finalReplies[7]).isError)

        // 23: selected_take still valid & shows project_initialized + imported version
        let (selAfter, selAfterErr) = try parseToolPayload(finalReplies[8])
        XCTAssertFalse(selAfterErr, "\(selAfter)")
        XCTAssertEqual(selAfter["project_initialized"] as? Bool, true)
        XCTAssertEqual((selAfter["versions"] as? [[String: Any]])?.count, 1)

        // Raw source recording remained completely unmodified throughout the entire edit pipeline!
        XCTAssertEqual(try TakeMediaStamp.from(url: screenURL, requireMP4: true), rawScreenStamp)
    }

    @MainActor
    func testProjectMemoryCutBriefSearchTranscriptAndTimelineXMLMCPTools() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchMCPBriefXML-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let episodeURL = tmp.appendingPathComponent("Episode Brief MCP.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 4.0)

        let transcriptURL = tmp.appendingPathComponent("episode.srt")
        try """
        1
        00:00:00,200 --> 00:00:01,900
        How do growth loops drive customer retention faster than paid ads?

        2
        00:00:02,100 --> 00:00:03,800
        Retention compounds every quarter when onboarding is effortless.
        """.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let briefURL = tmp.appendingPathComponent("brief.md")
        try "Target LinkedIn audience with educational framing.".write(to: briefURL, atomically: true, encoding: .utf8)

        let xmlDestDir = tmp.appendingPathComponent("xml-exports", isDirectory: true)
        let testHistory = HistoryStore(rootDirectory: tmp.appendingPathComponent("History", isDirectory: true))
        let testBrandStore = BrandKitStore(directory: tmp.appendingPathComponent("BrandKits", isDirectory: true))
        let bridge = LocalStudioBridge.shared

        let originalHistory = bridge.historyStore
        let originalEngine = bridge.editEngine
        let originalBrandStore = bridge.brandKitStore
        let originalClipOverride = bridge.clipPipelineEngineOverride
        defer {
            bridge.disable()
            bridge.historyStore = originalHistory
            bridge.editEngine = originalEngine
            bridge.brandKitStore = originalBrandStore
            bridge.clipPipelineEngineOverride = originalClipOverride
        }

        bridge.historyStore = testHistory
        bridge.brandKitStore = testBrandStore
        bridge.editEngine = CatchEditEngine()
        bridge.clipPipelineEngineOverride = nil
        bridge.enable()

        // All 6 new tools work WITHOUT CATCH_CAPTURE_KEY; capture tools still refuse without it
        let replies = try await sendMCPRequests([
            // 1. import_media with brief_path + transcript_path
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": [
                "name": "import_media",
                "arguments": [
                    "media_path": episodeURL.path,
                    "transcript_path": transcriptURL.path,
                    "brief_path": briefURL.path
                ]
            ]],
            // 2. get_project_memory
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
                "name": "get_project_memory",
                "arguments": ["take_path": episodeURL.path]
            ]],
            // 3. add_project_note (note + http link)
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": [
                "name": "add_project_note",
                "arguments": [
                    "take_path": episodeURL.path,
                    "text": "Prefer concise opening hooks.",
                    "link_url": "https://example.com/campaign",
                    "link_title": "Campaign Doc"
                ]
            ]],
            // 4. get_cut_brief_questions (before saving Cut Brief -> non-empty, <=5)
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": [
                "name": "get_cut_brief_questions",
                "arguments": ["take_path": episodeURL.path]
            ]],
            // 5. score_episode_moments WITHOUT brief -> must return missing_cut_brief + questions
            ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": [
                "name": "score_episode_moments",
                "arguments": [
                    "take_path": episodeURL.path,
                    "min_duration": 3.0,
                    "max_duration": 10.0
                ]
            ]],
            // 6. save_cut_brief
            ["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": [
                "name": "save_cut_brief",
                "arguments": [
                    "take_path": episodeURL.path,
                    "platform": "linkedin",
                    "target_clip_count": 2,
                    "min_duration": 3.0,
                    "max_duration": 10.0,
                    "tone": "educational",
                    "must_include": ["retention"],
                    "exclude": ["sponsor"]
                ]
            ]],
            // 7. get_cut_brief_questions AFTER saving Cut Brief -> empty
            ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": [
                "name": "get_cut_brief_questions",
                "arguments": ["take_path": episodeURL.path]
            ]],
            // 8. score_episode_moments AFTER saving Cut Brief -> succeeds with cutBriefHash
            ["jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": [
                "name": "score_episode_moments",
                "arguments": ["take_path": episodeURL.path]
            ]],
            // 9. search_transcript (word-timed hits with context)
            ["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": [
                "name": "search_transcript",
                "arguments": [
                    "take_path": episodeURL.path,
                    "query": "retention",
                    "limit": 10
                ]
            ]],
            // 10. export_timeline_xml (no render required!)
            ["jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": [
                "name": "export_timeline_xml",
                "arguments": [
                    "take_path": episodeURL.path,
                    "destination_dir": xmlDestDir.path,
                    "layout": "both"
                ]
            ]],
            // 11. Traversal denied on export_timeline_xml destination_dir
            ["jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": [
                "name": "export_timeline_xml",
                "arguments": [
                    "take_path": episodeURL.path,
                    "destination_dir": "/tmp/../etc"
                ]
            ]],
            // 12. Traversal denied on import_media brief_path
            ["jsonrpc": "2.0", "id": 12, "method": "tools/call", "params": [
                "name": "import_media",
                "arguments": [
                    "media_path": episodeURL.path,
                    "brief_path": "/tmp/../etc/passwd"
                ]
            ]],
            // 13. Capture tool still denied without CATCH_CAPTURE_KEY
            ["jsonrpc": "2.0", "id": 13, "method": "tools/call", "params": [
                "name": "start",
                "arguments": [:]
            ]]
        ], captureKey: nil)

        XCTAssertEqual(replies.count, 13)

        // 1. import_media
        let (p1, e1) = try parseToolPayload(replies[0])
        XCTAssertFalse(e1, "\(p1)")
        XCTAssertEqual(p1["attached_brief_path"] as? String, briefURL.path)

        // 2. get_project_memory
        let (p2, e2) = try parseToolPayload(replies[1])
        XCTAssertFalse(e2, "\(p2)")
        let mem2 = try XCTUnwrap(p2["memory"] as? [String: Any])
        XCTAssertTrue((mem2["brief"] as? String)?.contains("LinkedIn") == true)

        // 3. add_project_note
        let (p3, e3) = try parseToolPayload(replies[2])
        XCTAssertFalse(e3, "\(p3)")
        let mem3 = try XCTUnwrap(p3["memory"] as? [String: Any])
        XCTAssertEqual((mem3["referenceLinks"] as? [[String: Any]])?.count, 1)

        // 4. get_cut_brief_questions
        let (p4, e4) = try parseToolPayload(replies[3])
        XCTAssertFalse(e4, "\(p4)")
        let q4 = try XCTUnwrap(p4["questions"] as? [[String: Any]])
        XCTAssertFalse(q4.isEmpty)
        XCTAssertLessThanOrEqual(q4.count, 5)

        // 5. missing_cut_brief payload shape
        let (p5, e5) = try parseToolPayload(replies[4])
        XCTAssertTrue(e5)
        XCTAssertEqual(p5["ok"] as? Bool, false)
        XCTAssertEqual(p5["error"] as? String, "missing_cut_brief")
        let q5 = try XCTUnwrap(p5["questions"] as? [[String: Any]])
        XCTAssertFalse(q5.isEmpty)

        // 6. save_cut_brief
        let (p6, e6) = try parseToolPayload(replies[5])
        XCTAssertFalse(e6, "\(p6)")
        let briefHash = try XCTUnwrap(p6["hash"] as? String)
        XCTAssertEqual(briefHash.count, 64)

        // 7. get_cut_brief_questions -> empty after saving brief
        let (p7, e7) = try parseToolPayload(replies[6])
        XCTAssertFalse(e7, "\(p7)")
        let q7 = try XCTUnwrap(p7["questions"] as? [[String: Any]])
        XCTAssertTrue(q7.isEmpty)

        // 8. score_episode_moments -> succeeds with cutBriefHash
        let (p8, e8) = try parseToolPayload(replies[7])
        XCTAssertFalse(e8, "\(p8)")
        let plan8 = try XCTUnwrap(p8["plan"] as? [String: Any])
        XCTAssertEqual(plan8["cutBriefHash"] as? String, briefHash)

        // 9. search_transcript
        let (p9, e9) = try parseToolPayload(replies[8])
        XCTAssertFalse(e9, "\(p9)")
        let hits = try XCTUnwrap(p9["hits"] as? [[String: Any]])
        XCTAssertEqual(hits.count, 2)
        XCTAssertNotNil(hits[0]["start"] as? Double)
        XCTAssertNotNil(hits[0]["end"] as? Double)
        XCTAssertNotNil(hits[0]["context_before"] as? String)
        XCTAssertNotNil(hits[0]["context_after"] as? String)

        // 10. export_timeline_xml (no render required!)
        let (p10, e10) = try parseToolPayload(replies[9])
        XCTAssertFalse(e10, "\(p10)")
        let xmlPath = try XCTUnwrap(p10["xml_path"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: xmlPath))
        XCTAssertGreaterThanOrEqual((p10["approved_clip_count"] as? Int) ?? 0, 1)
        let parsedXML = try XMLDocument(contentsOf: URL(fileURLWithPath: xmlPath), options: [])
        XCTAssertEqual(parsedXML.rootElement()?.name, "xmeml")

        // 11 & 12. Traversal denied on destination_dir and brief_path
        let (p11, e11) = try parseToolPayload(replies[10])
        XCTAssertTrue(e11, "Expected path traversal error for destination_dir: \(p11)")
        let (p12, e12) = try parseToolPayload(replies[11])
        XCTAssertTrue(e12, "Expected path traversal error for brief_path: \(p12)")

        // 13. Capture tool rejected at MCP JSON-RPC level without CATCH_CAPTURE_KEY
        XCTAssertNotNil(replies[12]["error"])
    }
}
