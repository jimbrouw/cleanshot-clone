import Foundation
import XCTest
@testable import CatchCore

final class PodcastClipsLiveSmokeTests: XCTestCase {
    /// Opt-in live end-to-end smoke test exercising real FFmpeg, real HyperFrames 9:16 renders
    /// (`zoom_to_speaker` and `blur_pad`), real `ffprobe`, real `tools/video-qa` Layer 1 + Layer 2,
    /// per-card verification PNG stills, and deliverables bundle export.
    ///
    /// Run via:
    /// `CATCH_LIVE_PODCAST_CLIPS_SMOKE=1 swift test --filter PodcastClipsLiveSmokeTests`
    func testRealEndToEndPodcastTo9x16ClipsPipeline() throws {
        guard ProcessInfo.processInfo.environment["CATCH_LIVE_PODCAST_CLIPS_SMOKE"] == "1" else {
            throw XCTSkip("Set CATCH_LIVE_PODCAST_CLIPS_SMOKE=1 to run live 9:16 Podcast-to-Clips smoke test.")
        }

        let runtime = LocalMacVideoEditingRuntime()
        let ffmpegDiag = runtime.resolve(.ffmpeg)
        let ffprobeDiag = runtime.resolve(.ffprobe)
        let hfDiag = runtime.resolve(.hyperframes)
        let qaDiag = runtime.resolve(.videoQA)

        guard ffmpegDiag.isAvailable, let ffmpegPath = ffmpegDiag.path,
              ffprobeDiag.isAvailable, let ffprobePath = ffprobeDiag.path else {
            XCTFail("ffmpeg and ffprobe must be installed for live smoke test")
            return
        }
        guard hfDiag.isAvailable else {
            XCTFail("HyperFrames CLI must be installed for live smoke test")
            return
        }
        guard qaDiag.isAvailable else {
            XCTFail("tools/video-qa node_modules must be installed for live smoke test")
            return
        }

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("catch-podcast-live-smoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        // 1. Synthesize a 45-second 16:9 podcast episode MP4 with 2 clear spoken sections separated by silence:
        //    [0.0..1.0s silence], [1.0..21.5s speech A], [21.5..23.5s silence], [23.5..44.0s speech B], [44.0..45.0s silence]
        let episodeURL = tmpRoot.appendingPathComponent("Podcast-Episode-Smoke.mp4")
        let audioWavURL = tmpRoot.appendingPathComponent("episode-audio.wav")

        try runProcess(ffmpegPath, args: [
            "-y",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=1.0",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=20.5",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=2.0",
            "-f", "lavfi", "-i", "sine=frequency=523:sample_rate=48000:duration=20.5",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=1.0",
            "-filter_complex", "[0:a]volume=0.0[a0];[1:a]volume=2.2[a1];[2:a]volume=0.0[a2];[3:a]volume=2.2[a3];[4:a]volume=0.0[a4];[a0][a1][a2][a3][a4]concat=n=5:v=0:a=1[outa]",
            "-map", "[outa]", "-ac", "2", "-ar", "48000", "-c:a", "pcm_s16le",
            audioWavURL.path
        ])

        try runProcess(ffmpegPath, args: [
            "-y",
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=45",
            "-i", audioWavURL.path,
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "20",
            "-g", "30", "-keyint_min", "30", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "192k", "-shortest", "-movflags", "+faststart",
            episodeURL.path
        ])
        let rawEpisodeBytesBefore = try Data(contentsOf: episodeURL)

        // Write realistic SRT transcript covering both 20.5s spoken segments
        let srtURL = tmpRoot.appendingPathComponent("Podcast-Episode-Smoke.srt")
        let srtContent = """
        1
        00:00:01,150 --> 00:00:07,500
        Why do 90 percent of podcast teams spend six hours cutting weekly clips by hand?

        2
        00:00:07,700 --> 00:00:14,500
        Most people scrub through long timelines manually instead of scoring every hook locally on their Mac.

        3
        00:00:14,700 --> 00:00:21,300
        With waveform snapped boundaries and saved brand kits you ship polished vertical shorts in minutes.

        4
        00:00:23,650 --> 00:00:30,500
        Here is the biggest mistake creators make when turning 16 by 9 podcasts into vertical reels.

        5
        00:00:30,700 --> 00:00:37,500
        Instead of black letterbox bars, compare zoom to speaker against blur pad framing in one batch.

        6
        00:00:37,700 --> 00:00:43,800
        Automated video quality checks verify audio levels and captions before any clip is exported.
        """
        try srtContent.write(to: srtURL, atomically: true, encoding: .utf8)

        // 2. Non-destructive external import + HistoryStore registration
        let historyStore = HistoryStore(rootDirectory: tmpRoot.appendingPathComponent("History", isDirectory: true))
        let importResult = try ExternalMediaImporter.importFile(
            at: episodeURL,
            title: "Live Smoke Podcast Episode",
            transcriptPath: srtURL.path,
            historyStore: historyStore,
            runtime: runtime
        )
        let projectDir = try XCTUnwrap(importResult.projectDir)
        XCTAssertEqual(importResult.probe.width, 1280)
        XCTAssertEqual(importResult.probe.height, 720)
        XCTAssertGreaterThan(importResult.attachedTranscriptWordCount ?? 0, 50)

        // 3. Save Brand Kit + generate one-page HTML specimen
        let brandStore = BrandKitStore(directory: tmpRoot.appendingPathComponent("BrandKits", isDirectory: true))
        let kit = BrandKit(
            slug: "smoke-studio",
            name: "Smoke Studio Brand",
            primaryColor: "#0D44E8",
            secondaryColor: "#0B1020",
            accentColor: "#FACC15",
            textColor: "#F8FAFC",
            cropMode: "zoom_to_speaker"
        )
        let savedKit = try brandStore.saveKit(kit)
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedKit.previewHTMLURL.path))

        // 4. Score episode moments & configure clip-01 as zoom_to_speaker and clip-02 as blur_pad
        let editEngine = CatchEditEngine(runtime: runtime)
        let pipeline = ClipPipelineEngine(runtime: runtime, editEngine: editEngine, brandKitStore: brandStore)

        let scoredPlan = try pipeline.scoreMoments(
            projectDir: projectDir,
            targetCount: 2,
            minDuration: 18.0,
            maxDuration: 30.0,
            skipBrief: true
        )
        XCTAssertEqual(scoredPlan.clips.count, 2, "Expected 2 scored non-overlapping clips from the 2 spoken halves")
        XCTAssertFalse(scoredPlan.clips[0].tightBoundaryWarning, "Clip 1 sits between clear silences")
        XCTAssertFalse(scoredPlan.clips[1].tightBoundaryWarning, "Clip 2 sits between clear silences")

        let updatedPlan = try pipeline.updateClipPlan(
            projectDir: projectDir,
            brandKitID: savedKit.kit.slug,
            patches: [
                ClipPipelineEngine.ClipPatch(id: scoredPlan.clips[0].id, approved: true, cropMode: "zoom_to_speaker"),
                ClipPipelineEngine.ClipPatch(id: scoredPlan.clips[1].id, approved: true, cropMode: "blur_pad")
            ]
        )
        XCTAssertEqual(updatedPlan.clips[0].cropMode, "zoom_to_speaker")
        XCTAssertEqual(updatedPlan.clips[1].cropMode, "blur_pad")

        // 5. Real batch render (9:16 1080x1920) + real tools/video-qa + real PNG evidence stills
        let summary = try pipeline.renderApprovedClips(
            projectDir: projectDir,
            brandKitID: savedKit.kit.slug,
            allowDefaultBrand: false,
            quality: "draft",
            includeHorizontal: false
        )
        XCTAssertEqual(summary.renderedCount, 2)
        XCTAssertEqual(summary.passedCount, 2, "Both rendered clips should pass Layer 1+2 QA")
        XCTAssertEqual(summary.blockedByQACount, 0)

        // 6. Probe BOTH rendered MP4s with real ffprobe
        var probeSummaries: [String] = []
        for outcome in summary.outcomes {
            XCTAssertFalse(outcome.blockedByQA)
            XCTAssertTrue(outcome.qaVerdict == "PASS" || outcome.qaVerdict == "PASS_WITH_WARNINGS",
                          "Unexpected QA verdict for \(outcome.clipID): \(outcome.qaVerdict)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: outcome.mp4Path))
            XCTAssertGreaterThanOrEqual(outcome.cardStillPaths.count, 3,
                                        "Expected at least 3 extracted PNG verification stills for \(outcome.clipID)")
            for still in outcome.cardStillPaths {
                XCTAssertTrue(FileManager.default.fileExists(atPath: still))
            }

            let probeOut = try runProcess(ffprobePath, args: [
                "-v", "error",
                "-show_entries", "format=duration,size:stream=codec_type,codec_name,width,height,pix_fmt,r_frame_rate,sample_rate,channels",
                "-of", "json",
                outcome.mp4Path
            ])
            let probeJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(probeOut.utf8)) as? [String: Any])
            let streams = try XCTUnwrap(probeJSON["streams"] as? [[String: Any]])
            let format = try XCTUnwrap(probeJSON["format"] as? [String: Any])
            let vStream = try XCTUnwrap(streams.first { ($0["codec_type"] as? String) == "video" })
            let aStream = try XCTUnwrap(streams.first { ($0["codec_type"] as? String) == "audio" })

            XCTAssertEqual(vStream["width"] as? Int, 1080)
            XCTAssertEqual(vStream["height"] as? Int, 1920)
            XCTAssertEqual(vStream["codec_name"] as? String, "h264")
            XCTAssertEqual(aStream["codec_name"] as? String, "aac")

            probeSummaries.append(
                "\(outcome.clipID)[\(outcome.cropMode)]: \(vStream["width"] ?? 0)x\(vStream["height"] ?? 0) \(vStream["codec_name"] ?? "?")/\(aStream["codec_name"] ?? "?") dur=\(format["duration"] ?? "?")s size=\(format["size"] ?? "?")B qa=\(outcome.qaVerdict) stills=\(outcome.cardStillPaths.count)"
            )
        }

        // 7. Export deliverables bundle (MP4 + SRT + VTT + Premiere CSV/MD + Revision Ledger + QA Stills)
        let exportDir = tmpRoot.appendingPathComponent("DeliverablesBundle", isDirectory: true)
        let deliverables = try pipeline.exportClipDeliverables(projectDir: projectDir, destinationDir: exportDir)
        XCTAssertEqual(deliverables.exportedClipCount, 2)
        XCTAssertEqual(deliverables.skippedBlockedCount, 0)
        XCTAssertEqual(deliverables.exportedMP4Paths.count, 2)
        XCTAssertEqual(deliverables.exportedSRTPaths.count, 2)
        XCTAssertEqual(deliverables.exportedVTTPaths.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: deliverables.premiereCSVPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: deliverables.premiereMarkdownPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: deliverables.revisionLedgerPath))

        // 8. Verify strict non-destructive rule: raw 45s source episode is byte-for-byte unchanged
        XCTAssertEqual(try Data(contentsOf: episodeURL), rawEpisodeBytesBefore, "Raw episode MP4 was mutated!")

        print("""
        PODCAST_CLIPS_LIVE_SMOKE_SUMMARY:
        episode_duration=45.000s
        clips_scored=\(scoredPlan.clips.count)
        \(probeSummaries.joined(separator: "\n"))
        exported_mp4s=\(deliverables.exportedMP4Paths.count)
        exported_srts=\(deliverables.exportedSRTPaths.count)
        exported_vtts=\(deliverables.exportedVTTPaths.count)
        raw_episode_unchanged=true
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
                domain: "PodcastClipsLiveSmokeTests",
                code: Int(p.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "\(executable) exited \(p.terminationStatus): \(stderr.prefix(600))"]
            )
        }
        return stdout
    }
}
