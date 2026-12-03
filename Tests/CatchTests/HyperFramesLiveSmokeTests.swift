import AVFoundation
import Foundation
import XCTest
@testable import CatchCore

final class HyperFramesLiveSmokeTests: XCTestCase {
    /// Opt-in live end-to-end smoke test exercising real FFmpeg, real HyperFrames render,
    /// real `tools/video-qa`, and non-destructive round-trip import into Catch History & Review Take.
    /// Run via: `CATCH_LIVE_HYPERFRAMES_SMOKE=1 swift test --filter HyperFramesLiveSmokeTests`
    @MainActor
    func testRealEndToEndHyperFramesRenderQAAndImport() async throws {
        guard ProcessInfo.processInfo.environment["CATCH_LIVE_HYPERFRAMES_SMOKE"] == "1" else {
            throw XCTSkip("Set CATCH_LIVE_HYPERFRAMES_SMOKE=1 to run live HyperFrames render + video-qa smoke test.")
        }

        let runtime = LocalMacVideoEditingRuntime()
        let ffmpegDiag = runtime.resolve(.ffmpeg)
        let ffprobeDiag = runtime.resolve(.ffprobe)
        let hfDiag = runtime.resolve(.hyperframes)
        let qaDiag = runtime.resolve(.videoQA)

        guard ffmpegDiag.isAvailable, let ffmpegPath = ffmpegDiag.path,
              ffprobeDiag.isAvailable, let ffprobePath = ffprobeDiag.path else {
            XCTFail("ffmpeg/ffprobe must be installed for live smoke test")
            return
        }
        guard hfDiag.isAvailable else {
            XCTFail("HyperFrames CLI must be installed for live smoke test")
            return
        }
        guard qaDiag.isAvailable else {
            XCTFail("tools/video-qa must have node_modules installed for live smoke test")
            return
        }

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("catch-hf-live-smoke-\(UUID().uuidString)", isDirectory: true)
        let takeDir = tmpRoot.appendingPathComponent("CatchSmoke", isDirectory: true)
        try FileManager.default.createDirectory(at: takeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        // 1. Synthesize a realistic 5.0s multi-stream Catch Studio take with a 1.4s mid-clip silence gap.
        let screenURL = takeDir.appendingPathComponent("Catch Smoke - screen.mp4")
        let cameraURL = takeDir.appendingPathComponent("Catch Smoke - camera.mp4")
        let micURL = takeDir.appendingPathComponent("Catch Smoke - mic.wav")
        let compositeURL = takeDir.appendingPathComponent("Catch Smoke.mp4")

        try runProcess(ffmpegPath, args: [
            "-y", "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=5",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
            "-g", "30", "-keyint_min", "30", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
            screenURL.path
        ])
        try runProcess(ffmpegPath, args: [
            "-y", "-f", "lavfi", "-i", "smptebars=size=640x360:rate=30:duration=5",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
            "-g", "30", "-keyint_min", "30", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
            cameraURL.path
        ])
        // Speech-like tone [0.0..1.5s] (~-14 LUFS), dead silence [1.5..2.9s], speech-like tone [2.9..5.0s]
        try runProcess(ffmpegPath, args: [
            "-y",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.5",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=1.4",
            "-f", "lavfi", "-i", "sine=frequency=523:sample_rate=48000:duration=2.1",
            "-filter_complex", "[0:a]volume=2.4[a0];[1:a]volume=0.0[a1];[2:a]volume=2.4[a2];[a0][a1][a2]concat=n=3:v=0:a=1[outa]",
            "-map", "[outa]", "-ac", "2", "-ar", "48000", "-c:a", "pcm_s16le",
            micURL.path
        ])
        try runProcess(ffmpegPath, args: [
            "-y", "-i", screenURL.path, "-i", micURL.path,
            "-c:v", "copy", "-c:a", "aac", "-b:a", "192k", "-shortest", "-movflags", "+faststart",
            compositeURL.path
        ])

        // Save Catch captions sidecar with cues in both spoken halves
        let cues = [
            CaptionCue(start: 0.15, end: 1.35, text: "Welcome to Catch Studio"),
            CaptionCue(start: 3.05, end: 4.75, text: "Powered by HyperFrames editing")
        ]
        try TakeCaptions.save(cues, for: compositeURL)

        // Write .handoff.json v2 referencing all separate streams
        let bundle = RecordedTakeBundle(
            primaryVideoURL: compositeURL,
            compositePreviewURL: compositeURL,
            screenVideoURL: screenURL,
            cameraVideoURL: cameraURL,
            cameraResolution: "640×360",
            microphoneStemURL: micURL,
            takeDirectoryURL: takeDir
        )
        let handoff = try TakeHandoffStore.buildHandoff(
            for: compositeURL,
            bundle: bundle,
            script: "Welcome to Catch Studio. Powered by HyperFrames editing.",
            editNotes: "Tighten pauses, add screen demo framing, and burn karaoke captions."
        )
        try TakeHandoffStore.write(handoff, for: compositeURL)

        // Capture immutable raw source file snapshots before any editing
        let rawSnapshots: [(URL, Data)] = try [compositeURL, screenURL, cameraURL, micURL].map { url in
            (url, try Data(contentsOf: url))
        }

        // Seed Catch HistoryStore with the raw take
        let historyStore = HistoryStore(rootDirectory: tmpRoot.appendingPathComponent("History", isDirectory: true))

        // 2. Run the real CatchEditEngine pipeline (no mock executor)
        let engine = CatchEditEngine(runtime: runtime)
        let initRes = try engine.initEditProject(takeURL: compositeURL)
        let projectDir = URL(fileURLWithPath: initRes.state.projectDir, isDirectory: true)

        let txRes = try engine.transcribeTake(projectDir: projectDir, force: true)
        XCTAssertEqual(txRes.outputWords.count, 8)
        XCTAssertEqual(txRes.engineUsed, "captions_sidecar")

        let tightenRes = try engine.tightenPauses(
            projectDir: projectDir,
            maxPauseSeconds: 0.6,
            keepPauseSeconds: 0.14
        )
        XCTAssertGreaterThan(tightenRes.addedCuts, 0, "Expected silence gap [1.5..2.9s] to produce at least one EDL cut")
        XCTAssertLessThan(tightenRes.edl.output_duration, 4.5, "Output duration should shrink after cutting dead air")

        _ = try engine.setLayoutAndFraming(
            projectDir: projectDir,
            background: CatchBackgroundStyle(type: "gradient", value: "#0B1020", gradient: ["#0B1020", "#172554"]),
            padding: 44,
            cornerRadius: 20,
            shadow: true,
            aspectRatio: "16:9",
            defaultLayout: "screen_with_pip",
            segments: [
                CatchLayoutSegment(id: "seg-sbs", start: 1.5, end: tightenRes.edl.output_duration, layout: "split_horizontal")
            ]
        )
        _ = try engine.addCallout(
            projectDir: projectDir,
            callout: CatchCalloutOverlay(
                id: "callout-smoke",
                start: 0.25,
                end: 1.4,
                text: "Catch + HyperFrames",
                style: "pill",
                x: 0.5,
                y: 0.14,
                accentColor: "#0D44E8"
            )
        )
        _ = try engine.setCaptions(
            projectDir: projectDir,
            config: CatchCaptionConfig(
                enabled: true,
                style: "karaoke",
                position: "bottom",
                fontFamily: "Inter, -apple-system, sans-serif",
                fontSize: 44,
                highlightColor: "#38BDF8",
                maxWordsPerLine: 5
            )
        )

        // 3. Real HyperFrames render (`hyperframes render`)
        let renderRes = try engine.renderTake(
            projectDir: projectDir,
            version: "v1",
            quality: "draft",
            dryRun: false
        )
        XCTAssertFalse(renderRes.dryRun)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renderRes.outputMP4Path))

        // 4. Probe rendered MP4 with real ffprobe
        let probeOutput = try runProcess(ffprobePath, args: [
            "-v", "error",
            "-show_entries", "format=duration,size,bit_rate:stream=index,codec_type,codec_name,width,height,pix_fmt,r_frame_rate,sample_rate,channels",
            "-of", "json",
            renderRes.outputMP4Path
        ])
        let probeData = Data(probeOutput.utf8)
        let probeJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: probeData) as? [String: Any])
        let streams = try XCTUnwrap(probeJSON["streams"] as? [[String: Any]])
        let format = try XCTUnwrap(probeJSON["format"] as? [String: Any])
        let videoStream = try XCTUnwrap(streams.first { ($0["codec_type"] as? String) == "video" })
        let audioStream = try XCTUnwrap(streams.first { ($0["codec_type"] as? String) == "audio" })
        let probedDuration = Double((format["duration"] as? String) ?? "0") ?? 0

        XCTAssertEqual(videoStream["width"] as? Int, 1920)
        XCTAssertEqual(videoStream["height"] as? Int, 1080)
        XCTAssertEqual(videoStream["codec_name"] as? String, "h264")
        XCTAssertEqual(audioStream["codec_name"] as? String, "aac")
        XCTAssertEqual(probedDuration, tightenRes.edl.output_duration, accuracy: 0.45)

        // 5. Real tools/video-qa verification (Layer 1 Technical + Layer 2 Transcript Boundary)
        let qaRes = try engine.qaTake(
            projectDir: projectDir,
            version: "v1",
            skipSemantic: true,
            skipFrames: true,
            requireLayers: ["technical", "transcript"]
        )
        XCTAssertTrue(
            qaRes.verdict == "PASS" || qaRes.verdict == "PASS_WITH_WARNINGS",
            "Expected video-qa PASS or PASS_WITH_WARNINGS, got \(qaRes.verdict) (exit \(qaRes.exitCode))"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: qaRes.reportJSONPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: qaRes.reportMarkdownPath))

        // Extract verification evidence frames from rendered MP4
        let evidenceDir = URL(fileURLWithPath: qaRes.inspectDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: evidenceDir, withIntermediateDirectories: true)
        try runProcess(ffmpegPath, args: [
            "-y", "-i", renderRes.outputMP4Path,
            "-vf", "fps=1",
            evidenceDir.appendingPathComponent("frame-%02d.png").path
        ])
        let frames = (try FileManager.default.contentsOfDirectory(atPath: evidenceDir.path))
            .filter { $0.hasSuffix(".png") }
            .sorted()
        XCTAssertGreaterThanOrEqual(frames.count, 3, "Expected at least 3 extracted evidence PNG frames")

        // 6. Round-trip import_edited_take into Catch History + Handoff + Review Take UI model
        let versionRecord = TakeEditedVersionRecord(
            version: "v1",
            mp4: renderRes.outputMP4Path,
            qa_verdict: qaRes.verdict,
            qa_report: qaRes.reportJSONPath,
            review_url: nil,
            notes: "Live smoke test: tighten silences + screen demo framing + karaoke captions",
            imported_at: Date()
        )
        _ = try engine.recordImportedVersion(projectDir: projectDir, version: versionRecord)
        let (recordedVersion, historyItem) = historyStore.recordEditedVersion(
            EditedTakeVersion(
                sourceTakePath: compositeURL.path,
                version: "v1",
                renderedMP4Path: renderRes.outputMP4Path,
                projectDirPath: projectDir.path,
                qaVerdict: qaRes.verdict,
                qaReportPath: qaRes.reportJSONPath,
                reviewURL: nil,
                notes: versionRecord.notes
            ),
            registerInHistory: true
        )
        XCTAssertEqual(recordedVersion.version, "v1")
        XCTAssertNotNil(historyItem)
        XCTAssertEqual(historyStore.editedVersions(forSourceTakePath: compositeURL.path).count, 1)

        // Verify Review Take model loads both Raw Take and v1 with QA badge
        let controller = HyperFramesEditController(
            bundle: bundle,
            runtime: runtime,
            historyStore: historyStore,
            engine: engine
        )
        let reviewModel = TakeReviewModel(bundle: bundle, hyperFramesController: controller)
        XCTAssertEqual(controller.versions.map(\.version), ["v1"])
        XCTAssertEqual(controller.versions.first?.qaVerdict, qaRes.verdict)
        controller.selectVersion(.editedVersion("v1"), rawFallback: compositeURL)
        XCTAssertEqual(reviewModel.source.lastPathComponent, "v1.mp4")

        // 7. Verify strict non-destructive rule: all raw files are byte-for-byte identical
        for (url, originalData) in rawSnapshots {
            let currentData = try Data(contentsOf: url)
            XCTAssertEqual(currentData, originalData, "Raw source file was modified: \(url.lastPathComponent)")
        }

        let qaMD = (try? String(contentsOfFile: qaRes.reportMarkdownPath, encoding: .utf8)) ?? ""
        print("""
        LIVE_SMOKE_SUMMARY:
        source_duration=5.000
        cuts_added=\(tightenRes.addedCuts)
        total_removed=\(String(format: "%.3f", tightenRes.totalRemovedSeconds))
        edl_output_duration=\(String(format: "%.3f", tightenRes.edl.output_duration))
        rendered_duration=\(String(format: "%.3f", probedDuration))
        rendered_size_bytes=\(format["size"] ?? "?")
        video=\(videoStream["codec_name"] ?? "?") \(videoStream["width"] ?? 0)x\(videoStream["height"] ?? 0) \(videoStream["pix_fmt"] ?? "?") fps=\(videoStream["r_frame_rate"] ?? "?")
        audio=\(audioStream["codec_name"] ?? "?") \(audioStream["sample_rate"] ?? "?")Hz ch=\(audioStream["channels"] ?? 0)
        qa_verdict=\(qaRes.verdict) qa_exit=\(qaRes.exitCode)
        evidence_frames=\(frames.count) (\(frames.joined(separator: ", ")))
        raw_files_unchanged=true
        QA_REPORT_MD_START
        \(qaMD.prefix(1500))
        QA_REPORT_MD_END
        """)
    }

    @discardableResult
    private func runProcess(_ executable: String, args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        try p.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let stdout = String(decoding: outData, as: UTF8.self)
        let stderr = String(decoding: errData, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw NSError(
                domain: "HyperFramesLiveSmokeTests",
                code: Int(p.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "\(executable) exited \(p.terminationStatus): \(stderr.prefix(600))"]
            )
        }
        return stdout
    }
}
