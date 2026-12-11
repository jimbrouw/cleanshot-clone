import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import XCTest
@testable import CatchCore

final class VideoStudioUXv2Tests: XCTestCase {

    // MARK: - Synthetic MP4 Helper

    private func writeSyntheticMP4(
        to url: URL,
        width: Int = 640,
        height: Int = 360,
        durationSeconds: Double = 3.0
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let steps = max(2, Int((durationSeconds / 0.1).rounded()))
        for i in 0...steps {
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(for: .milliseconds(2))
            }
            let pb = try XCTUnwrap(ScreenRecordingStudio.makeSolidPixelBuffer(width: width, height: height))
            XCTAssertTrue(adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i * 60), timescale: 600)))
        }
        input.markAsFinished()
        let ok: Bool = await withCheckedContinuation { cont in
            writer.finishWriting { cont.resume(returning: writer.status == .completed) }
        }
        XCTAssertTrue(ok)
    }

    // MARK: - 1. SkillLaneCatalog & Prompt Builder Tests

    func testSkillLaneCatalogResolvesVendoredSkillsAndBuildsStructuredPrompt() {
        XCTAssertEqual(SkillLaneCatalog.lanes.count, 9)
        let expectedIDs = Set(SkillLaneID.allCases)
        XCTAssertEqual(Set(SkillLaneCatalog.lanes.map(\.id)), expectedIDs)

        let runtime = LocalMacVideoEditingRuntime(overridesProvider: { VideoEditingRuntimeOverrides() })
        let toolkitPath = runtime.resolve(.toolkit).path
        XCTAssertNotNil(toolkitPath, "Expected vendored Tools/video-editor-agent toolkit to be discovered")

        if let toolkitPath {
            let root = URL(fileURLWithPath: toolkitPath, isDirectory: true)
            XCTAssertTrue(
                SkillLaneCatalog.missingSkillPaths(toolkitRoot: root).isEmpty,
                "All 9 skill lanes must map to existing vendored SKILL.md files"
            )
            // Negative guard: an empty toolkit directory must report missing SKILL.md paths
            let emptyDir = FileManager.default.temporaryDirectory.appendingPathComponent("CatchEmptyToolkit-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: emptyDir) }
            XCTAssertFalse(
                SkillLaneCatalog.missingSkillPaths(toolkitRoot: emptyDir).isEmpty,
                "missingSkillPaths must detect missing SKILL.md files"
            )

            let kit = BrandKit.catchCreatorDefault()
            let sampleNote = RevisionLedgerNote(
                id: "note-abc12345",
                version: "v1",
                t: 7.2,
                frame: 216,
                fps: 30,
                text: "Move card above face at 0:07",
                author: "Reviewer",
                status: .open,
                createdAt: "2026-12-04T12:00:00Z",
                frameGrabPath: "/tmp/grab-f216.png"
            )
            let cloneLane = SkillLaneCatalog.lane(for: .cloneReferenceReel)
            let prompt = SkillLaneCatalog.buildStructuredPrompt(context: SkillEditPromptContext(
                lane: cloneLane,
                takeURL: URL(fileURLWithPath: "/tmp/demo-take.mp4"),
                projectDir: URL(fileURLWithPath: "/tmp/demo-take.catch-edit"),
                toolkitRoot: root,
                brandKit: kit,
                referenceReel: "/tmp/ref-reel.mp4",
                cropMode: "zoom_to_speaker",
                aspectRatio: "9:16",
                customInstructions: "Tighten opener and punch in on hook.",
                openRevisionNotes: [sampleNote],
                isRevisionRound: true,
                revisionFrameGrabPaths: [sampleNote.id: "/tmp/grab-f216.png"],
                pythonExecutablePath: "/opt/homebrew/bin/python3"
            ))

            XCTAssertTrue(prompt.contains("Stage 6 Revision Round"))
            XCTAssertTrue(prompt.contains("reel-style-clone/SKILL.md"))
            XCTAssertTrue(prompt.contains("branded-ad-edit/SKILL.md"))
            XCTAssertTrue(prompt.contains("Catch Creator"))
            XCTAssertTrue(prompt.contains("STYLE-GUIDE.md"))
            XCTAssertTrue(prompt.contains("zoom_to_speaker"))
            XCTAssertTrue(prompt.contains("note-abc12345"))
            XCTAssertTrue(prompt.contains("/tmp/grab-f216.png"))
            XCTAssertTrue(prompt.contains("catch-studio"))
            XCTAssertTrue(prompt.contains("## Catch Studio MCP Configuration"))
            XCTAssertTrue(prompt.contains("catch-studio-mcp.py"))
            XCTAssertTrue(prompt.contains("mcpServers"))
        }
    }

    // MARK: - 2. Visual Crop Preview Generation (Zoom to Speaker vs Blur-Pad)

    func testVisualCropPreviewServiceGeneratesAndCachesBoth9x16Variants() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchCropPreview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let videoURL = tmp.appendingPathComponent("episode-16x9.mp4")
        try await writeSyntheticMP4(to: videoURL, width: 640, height: 360, durationSeconds: 2.0)

        let service = VisualCropPreviewService()
        let pair = await service.generatePreviewPair(for: videoURL, at: 0.8, canvasWidth: 180, canvasHeight: 320)
        let unwrapped = try XCTUnwrap(pair)

        XCTAssertEqual(Int(unwrapped.zoomToSpeakerImage.size.width), 180)
        XCTAssertEqual(Int(unwrapped.zoomToSpeakerImage.size.height), 320)
        XCTAssertEqual(Int(unwrapped.blurPadImage.size.width), 180)
        XCTAssertEqual(Int(unwrapped.blurPadImage.size.height), 320)
        XCTAssertEqual(unwrapped.timestampSeconds, 0.8, accuracy: 0.01)

        // Second lookup returns cached preview pair immediately
        let cached = await service.generatePreviewPair(for: videoURL, at: 0.8, canvasWidth: 180, canvasHeight: 320)
        XCTAssertNotNil(cached)
        XCTAssertEqual(cached?.timestampSeconds, unwrapped.timestampSeconds)
    }

    // MARK: - 3. Bidirectional Revision Ledger (`revision-ledger.json`) Sync

    func testRevisionLedgerBidirectionalSyncWithCanvasV2ExportAndFrameGrabs() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchLedger-\(UUID().uuidString)", isDirectory: true)
        let projectDir = tmp.appendingPathComponent("Demo.catch-edit", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let videoURL = tmp.appendingPathComponent("Demo.mp4")
        try await writeSyntheticMP4(to: videoURL, width: 320, height: 240, durationSeconds: 2.5)

        // 1. Capture frame grab PNG and add in-app note
        let grabURL = RevisionLedgerStore.frameGrabsDirURL(in: projectDir).appendingPathComponent("grab-1.png")
        XCTAssertTrue(RevisionLedgerStore.captureFrameGrabPNG(from: videoURL, at: 1.0, destinationURL: grabURL))
        XCTAssertTrue(FileManager.default.fileExists(atPath: grabURL.path))

        let (doc1, note1) = try RevisionLedgerStore.addNote(
            in: projectDir,
            version: "v1",
            time: 1.0,
            fps: 30.0,
            duration: 2.5,
            text: "Card overlaps face here.",
            author: "Reviewer",
            frameGrabPath: grabURL.path
        )
        XCTAssertEqual(doc1.schemaVersion, 2)
        XCTAssertEqual(doc1.notes.count, 1)
        XCTAssertEqual(note1.frame, 30)
        XCTAssertEqual(note1.status, .open)

        // 2. Add reply + before/after evidence + resolve
        _ = try RevisionLedgerStore.addReply(in: projectDir, commentId: note1.id, text: "Moving card above eyeline.", author: "Editor")
        _ = try RevisionLedgerStore.addEvidence(
            in: projectDir,
            commentId: note1.id,
            summary: "Rendered v2 with card moved up",
            beforeVersion: "v1",
            beforeFrame: 30,
            beforeTime: 1.0,
            beforeImagePath: grabURL.path,
            afterVersion: "v2",
            afterFrame: 30,
            afterTime: 1.0,
            afterImagePath: grabURL.path
        )
        let resolvedDoc = try RevisionLedgerStore.setStatus(in: projectDir, commentId: note1.id, status: .resolved)
        XCTAssertEqual(resolvedDoc.notes.first?.status, .resolved)
        XCTAssertEqual(resolvedDoc.notes.first?.replies.count, 1)
        XCTAssertEqual(resolvedDoc.notes.first?.evidence.count, 1)

        // 3. Merge external video-review-canvas browser JSON export (preserving existing notes + adding browser note)
        let browserExportURL = tmp.appendingPathComponent("browser-review.json")
        let browserJSON = """
        {
          "schemaVersion": 2,
          "exportedAt": "2026-12-04T15:00:00Z",
          "comments": [
            {
              "id": "browser-note-2",
              "createdAt": "2026-12-04T14:55:00Z",
              "data": {
                "version": "v2",
                "t": 1.5,
                "frame": 45,
                "fps": 30,
                "text": "Tighten pause before CTA.",
                "author": "Client"
              }
            }
          ],
          "events": []
        }
        """
        try browserJSON.write(to: browserExportURL, atomically: true, encoding: .utf8)

        let merged = try RevisionLedgerStore.mergeExternalReviewJSON(from: browserExportURL, into: projectDir)
        XCTAssertEqual(merged.notes.count, 2)
        XCTAssertTrue(merged.notes.contains { $0.id == note1.id && $0.status == .resolved })
        XCTAssertTrue(merged.notes.contains { $0.id == "browser-note-2" && $0.status == .open && $0.frame == 45 })

        // Verify persistence reload from disk
        let reloaded = RevisionLedgerStore.load(in: projectDir)
        XCTAssertEqual(reloaded.notes.count, 2)
    }

    // MARK: - 4. Unified Interactive Transcript → Cumulative EDL Cutting

    @MainActor
    func testUnifiedTranscriptWordSpanCutUpdatesCumulativeEDLNonDestructively() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchTxCut-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let takeURL = tmp.appendingPathComponent("Talk.mp4")
        try await writeSyntheticMP4(to: takeURL, width: 640, height: 360, durationSeconds: 4.0)
        let rawStampBefore = try TakeMediaStamp.from(url: takeURL, requireMP4: true)

        let cues = [
            CaptionCue(start: 0.0, end: 1.0, text: "Hello everyone"),
            CaptionCue(start: 1.0, end: 2.0, text: "um false start"),
            CaptionCue(start: 2.0, end: 3.8, text: "welcome to Catch")
        ]
        try TakeCaptions.save(cues, for: takeURL)

        let history = HistoryStore(rootDirectory: tmp.appendingPathComponent("History", isDirectory: true))
        let controller = HyperFramesEditController(
            bundle: RecordedTakeBundle(primaryVideoURL: takeURL),
            historyStore: history
        )

        XCTAssertFalse(controller.sourceWords.isEmpty)
        let initialWordCount = controller.sourceWords.count
        XCTAssertGreaterThanOrEqual(initialWordCount, 5)

        // Cut words 2..4 ("um false start") via cumulative source-time EDL
        let ok = await controller.cutTranscriptWordIndices([2, 3, 4])
        XCTAssertTrue(ok)
        XCTAssertEqual(controller.edl?.cuts.count, 1)
        XCTAssertLessThan(controller.edl?.output_duration ?? 4.0, 4.0)
        XCTAssertLessThan(controller.outputWords.count, initialWordCount)

        // Raw source video remains byte-for-byte untouched
        XCTAssertEqual(try TakeMediaStamp.from(url: takeURL, requireMP4: true), rawStampBefore)
    }

    // MARK: - 5. VideoThumbnailCache (`AVAssetImageGenerator`) + Badges

    func testVideoThumbnailCacheGeneratesPosterMetadataAndEditBadges() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchThumb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let landscapeURL = tmp.appendingPathComponent("landscape.mp4")
        let verticalURL = tmp.appendingPathComponent("vertical.mp4")
        try await writeSyntheticMP4(to: landscapeURL, width: 640, height: 360, durationSeconds: 2.2)
        try await writeSyntheticMP4(to: verticalURL, width: 360, height: 640, durationSeconds: 1.4)

        // Verify cache miss before first load, cache hit after load, and invalidation when file changes
        let cache = VideoThumbnailCache()
        XCTAssertNil(cache.cachedEntry(for: landscapeURL, maxPixelDimension: 320), "Expected cache miss before first load")

        let entry1 = await cache.thumbnail(for: landscapeURL, maxPixelDimension: 320)
        XCTAssertNotNil(entry1.image)
        XCTAssertEqual(entry1.metadata.aspectRatioLabel, "16:9")
        XCTAssertGreaterThan(entry1.metadata.durationSeconds, 1.5)
        XCTAssertNotNil(cache.cachedEntry(for: landscapeURL, maxPixelDimension: 320), "Expected cache hit after first load")

        // Overwrite file with different geometry & bump mtime -> cache must invalidate
        try await writeSyntheticMP4(to: landscapeURL, width: 360, height: 640, durationSeconds: 3.2)
        let futureDate = Date().addingTimeInterval(5.0)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: landscapeURL.path)
        XCTAssertNil(cache.cachedEntry(for: landscapeURL, maxPixelDimension: 320), "Expected cache invalidation after file changed")

        let reloadedEntry = await cache.thumbnail(for: landscapeURL, maxPixelDimension: 320)
        XCTAssertEqual(reloadedEntry.metadata.aspectRatioLabel, "9:16")
        XCTAssertGreaterThan(reloadedEntry.metadata.durationSeconds, 2.5)
        // Restore original landscape clip for subsequent assertions
        try await writeSyntheticMP4(to: landscapeURL, width: 640, height: 360, durationSeconds: 2.2)

        let entry2 = await cache.thumbnail(for: verticalURL, maxPixelDimension: 320)
        XCTAssertNotNil(entry2.image)
        XCTAssertEqual(entry2.metadata.aspectRatioLabel, "9:16")

        XCTAssertEqual(VideoThumbnailMetadata.formatDuration(74), "01:14")
        XCTAssertEqual(VideoThumbnailMetadata.formatDuration(3665), "1:01:05")

        // Verify Raw vs Edited QA badge
        let history = HistoryStore(rootDirectory: tmp.appendingPathComponent("History", isDirectory: true))
        let rawBadge = VideoThumbnailCache.editBadge(for: landscapeURL.path, historyStore: history)
        XCTAssertEqual(rawBadge.label, "Raw")

        let renderURL = tmp.appendingPathComponent("v2.mp4")
        try FileManager.default.copyItem(at: landscapeURL, to: renderURL)
        _ = history.recordEditedVersion(
            EditedTakeVersion(
                sourceTakePath: landscapeURL.path,
                version: "v2",
                renderedMP4Path: renderURL.path,
                projectDirPath: tmp.appendingPathComponent("landscape.catch-edit").path,
                qaVerdict: "PASS"
            ),
            registerInHistory: false
        )
        let editedBadge = VideoThumbnailCache.editBadge(for: landscapeURL.path, historyStore: history)
        XCTAssertEqual(editedBadge.label, "v2 · QA PASS")
        XCTAssertTrue(editedBadge.isEdited)
    }

    // MARK: - 6. Agent CLI Detection, In-App Skill Edit Runner, Stage 6 Revision Loop & Podcast Audition Helpers

    @MainActor
    func testAgentCLIDetectionStreamingSkillRunnerAndStage6RevisionLoop() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchAgentRunner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let binDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let fakeClaude = binDir.appendingPathComponent("claude")
        let takeURL = tmp.appendingPathComponent("Take.mp4")
        let renderFixture = tmp.appendingPathComponent("render-fixture.mp4")
        try await writeSyntheticMP4(to: takeURL, width: 640, height: 360, durationSeconds: 2.0)
        try await writeSyntheticMP4(to: renderFixture, width: 640, height: 360, durationSeconds: 2.0)

        try """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo "claude 2.1.0"
          exit 0
        fi
        mkdir -p "$CATCH_PROJECT_DIR/renders"
        if [ "$CATCH_REVISION_ROUND" = "1" ]; then
          cp "\(renderFixture.path)" "$CATCH_PROJECT_DIR/renders/v2.mp4"
          echo "stage6: rendered v2.mp4"
        else
          cp "\(renderFixture.path)" "$CATCH_PROJECT_DIR/renders/v1.mp4"
          echo "skill-edit: rendered v1.mp4"
        fi
        """.write(to: fakeClaude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)

        var overrides = VideoEditingRuntimeOverrides()
        overrides[.claude] = fakeClaude.path
        let frozenOverrides = overrides
        let runtime = LocalMacVideoEditingRuntime(overridesProvider: { frozenOverrides })

        let resolvedClaude = runtime.resolve(.claude)
        XCTAssertTrue(resolvedClaude.isAvailable)
        XCTAssertEqual(resolvedClaude.source, .settingsOverride)
        XCTAssertEqual(runtime.preferredAgentCLI(preferred: .claude)?.path, fakeClaude.path)

        let history = HistoryStore(rootDirectory: tmp.appendingPathComponent("History", isDirectory: true))
        let controller = HyperFramesEditController(
            bundle: RecordedTakeBundle(primaryVideoURL: takeURL),
            runtime: runtime,
            historyStore: history
        )
        controller.selectedSkillLane = .brandedAdEdit
        controller.preferredAgentCLI = .claude
        controller.customInstructions = "Add punchy opener card."

        // 1. Run primary in-app Skill Edit -> launches fake claude CLI, streams logs, auto-imports v1
        await controller.runSkillEditAndWait(enableBridgeAndSelect: false)
        XCTAssertEqual(controller.selectedVersion, .editedVersion("v1"))
        XCTAssertTrue(controller.jobLogs.contains { $0.contains("skill-edit: rendered v1.mp4") })

        // 2. Pin an open revision note at 0.8s and run Stage 6 Revision Round -> renders v2 + populates before/after evidence
        let pinned = controller.addRevisionNote(
            text: "Lift lower-third higher",
            at: 0.8,
            fps: 30,
            duration: 2.0,
            videoURL: takeURL
        )
        XCTAssertNotNil(pinned)
        XCTAssertEqual(controller.openRevisionNotes.count, 1)

        await controller.runRevisionRoundAndWait(currentPlaybackURL: takeURL, enableBridgeAndSelect: false)
        XCTAssertEqual(controller.selectedVersion, .editedVersion("v2"))
        let updatedNote = controller.revisionLedger.notes.first(where: { $0.id == pinned?.id })
        XCTAssertEqual(updatedNote?.evidence.count, 1)
        XCTAssertEqual(updatedNote?.evidence.first?.afterVersion, "v2")
        XCTAssertNotNil(updatedNote?.evidence.first?.beforeImagePath)
        XCTAssertNotNil(updatedNote?.evidence.first?.afterImagePath)

        // 3. Verify 6-stage checkpoints & PodcastClips boundary (-2s) math
        let stagesBeforeBrief = ProjectStageReader.readStages(in: controller.resolvedProjectDir)
        XCTAssertEqual(stagesBeforeBrief.count, 6)
        XCTAssertEqual(stagesBeforeBrief.first(where: { $0.stage == .ingest })?.status, .pending)
        _ = try ProjectMemoryStore.markCutBriefSkipped(in: controller.resolvedProjectDir)
        let stages = ProjectStageReader.readStages(in: controller.resolvedProjectDir)
        XCTAssertEqual(stages.first(where: { $0.stage == .ingest })?.status, .complete)

        let sampleClip = ClipCandidate(
            id: "clip-01",
            title: "Great Hook",
            hookText: "Wait until you see this",
            rawStart: 12.0,
            rawEnd: 42.0,
            snappedStart: 12.0,
            snappedEnd: 42.0,
            tightBoundaryWarning: true,
            score: 88
        )
        let inBoundary = PodcastClipsSheetModel.boundaryAuditionRange(for: sampleClip, leadInSeconds: 2.0, checkOutBoundary: false)
        XCTAssertEqual(inBoundary.start, 10.0, accuracy: 0.01)
        XCTAssertEqual(PodcastClipsSheetModel.midpointTimestamp(for: sampleClip), 27.0, accuracy: 0.01)
    }

    func testTrimConcatFFmpegStagingEnforcesZeroBFramesCFRAnd48kHzAudio() {
        let args = CatchEditEngine.buildTrimConcatFFmpegArguments(
            sourcePath: "/tmp/source.mp4",
            outputPath: "/tmp/staged.mp4",
            windows: [(0.0, 4.5), (5.5, 10.0)],
            includeVideo: true,
            includeAudio: true,
            fps: 30
        )

        guard let filterIdx = args.firstIndex(of: "-filter_complex"), filterIdx + 1 < args.count else {
            return XCTFail("Missing -filter_complex in staged FFmpeg arguments")
        }
        let filterGraph = args[filterIdx + 1]
        XCTAssertTrue(filterGraph.contains("[outv_raw]fps=30,setpts=PTS-STARTPTS[outv]"), "Video must lock to CFR 30fps and reset PTS")
        XCTAssertTrue(filterGraph.contains("loudnorm=I=-14:TP=-1.5:LRA=11,aresample=48000:async=1:first_pts=0[outanorm]"), "Audio loudnorm must resample back to 48 kHz anchored at PTS 0")

        // Verify zero B-frames and explicit 48 kHz AAC output
        guard let bfIdx = args.firstIndex(of: "-bf"), bfIdx + 1 < args.count else {
            return XCTFail("Missing -bf 0 flag to eliminate B-frame negative DTS lag")
        }
        XCTAssertEqual(args[bfIdx + 1], "0")

        guard let arIdx = args.firstIndex(of: "-ar"), arIdx + 1 < args.count else {
            return XCTFail("Missing -ar 48000 flag to prevent 96 kHz loudnorm upsampling")
        }
        XCTAssertEqual(args[arIdx + 1], "48000")
    }

    // MARK: - 7. Review Window Keyboard Shortcuts & Text-Field Focus Suppression

    @MainActor
    func testKeyboardShortcutsFireWhenUnfocusedAndAreSuppressedWhileTextFieldHasFocus() {
        // Unfocused (no firstResponder): every studio shortcut routes cleanly
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 49, charactersIgnoringModifiers: " ", modifierFlags: [], firstResponder: nil, isCommentComposerOpen: false), .togglePlayPause)
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 123, charactersIgnoringModifiers: nil, modifierFlags: [], firstResponder: nil, isCommentComposerOpen: false), .stepFrame(-1))
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 124, charactersIgnoringModifiers: nil, modifierFlags: [], firstResponder: nil, isCommentComposerOpen: false), .stepFrame(1))
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 123, charactersIgnoringModifiers: nil, modifierFlags: [.shift], firstResponder: nil, isCommentComposerOpen: false), .stepSeconds(-1.0))
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 124, charactersIgnoringModifiers: nil, modifierFlags: [.shift], firstResponder: nil, isCommentComposerOpen: false), .stepSeconds(1.0))
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 34, charactersIgnoringModifiers: "i", modifierFlags: [], firstResponder: nil, isCommentComposerOpen: false), .setInPoint)
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 31, charactersIgnoringModifiers: "o", modifierFlags: [], firstResponder: nil, isCommentComposerOpen: false), .setOutPoint)
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 8, charactersIgnoringModifiers: "c", modifierFlags: [], firstResponder: nil, isCommentComposerOpen: false), .openCommentComposer)
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 14, charactersIgnoringModifiers: "e", modifierFlags: [.command], firstResponder: nil, isCommentComposerOpen: false), .openTimelineStudio)

        // When NSTextField or NSTextView (AppKit field editor) has focus, ALL shortcuts must be suppressed
        let textField = NSTextField()
        let textView = NSTextView()
        for responder in [textField as NSResponder, textView as NSResponder] {
            XCTAssertTrue(TakeReviewKeyboardRouter.isTextInputFocused(responder))
            XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 49, charactersIgnoringModifiers: " ", modifierFlags: [], firstResponder: responder, isCommentComposerOpen: false), .passThrough)
            XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 123, charactersIgnoringModifiers: nil, modifierFlags: [], firstResponder: responder, isCommentComposerOpen: false), .passThrough)
            XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 124, charactersIgnoringModifiers: nil, modifierFlags: [.shift], firstResponder: responder, isCommentComposerOpen: false), .passThrough)
            XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 34, charactersIgnoringModifiers: "i", modifierFlags: [], firstResponder: responder, isCommentComposerOpen: false), .passThrough)
            XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 31, charactersIgnoringModifiers: "o", modifierFlags: [], firstResponder: responder, isCommentComposerOpen: false), .passThrough)
            XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 8, charactersIgnoringModifiers: "c", modifierFlags: [], firstResponder: responder, isCommentComposerOpen: false), .passThrough)
            // Escape still closes the inline composer when open
            XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 53, charactersIgnoringModifiers: nil, modifierFlags: [], firstResponder: responder, isCommentComposerOpen: true), .closeCommentComposer)
        }

        // When another window or a sheet is active (isTargetWindowKey == false), shortcuts must not fire
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 49, charactersIgnoringModifiers: " ", modifierFlags: [], firstResponder: nil, isCommentComposerOpen: false, isTargetWindowKey: false), .passThrough)
        XCTAssertEqual(TakeReviewKeyboardRouter.route(keyCode: 8, charactersIgnoringModifiers: "c", modifierFlags: [], firstResponder: nil, isCommentComposerOpen: false, isTargetWindowKey: false), .passThrough)
    }

    // MARK: - 8. Stage Stepper Derived From .catch-edit Checkpoints & editor.py

    func testStageStepperDerivesAllSixStagesFromCheckpointsAndEditorPy() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchStages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let takeURL = tmp.appendingPathComponent("Lesson.mp4")
        try await writeSyntheticMP4(to: takeURL, width: 640, height: 360, durationSeconds: 2.0)

        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: takeURL, lane: "branded-ad-edit")
        let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)

        // Initially: ingest stays pending until a Cut Brief is saved or explicitly skipped
        let initialStages = ProjectStageReader.readStages(in: projectDir, invokeEditorPy: false)
        XCTAssertEqual(initialStages.count, 6)
        XCTAssertEqual(initialStages.first(where: { $0.stage == .ingest })?.status, .pending)
        XCTAssertEqual(initialStages.first(where: { $0.stage == .qa })?.status, .pending)

        // Saving a Cut Brief marks Intake complete
        _ = try ProjectMemoryStore.setCutBrief(CutBrief(), in: projectDir)
        let afterBriefStages = ProjectStageReader.readStages(in: projectDir, invokeEditorPy: false)
        XCTAssertEqual(afterBriefStages.first(where: { $0.stage == .ingest })?.status, .complete)

        // Add STYLE-GUIDE.md, storyboard callout, render v1.mp4, QA report, and review index.html
        try "# Style Guide".write(to: projectDir.appendingPathComponent("STYLE-GUIDE.md"), atomically: true, encoding: .utf8)
        _ = try engine.addCallout(projectDir: projectDir, callout: CatchCalloutOverlay(start: 0.2, end: 1.5, text: "Key point"))
        let renderV1 = CatchEditEngine.rendersDirURL(in: projectDir).appendingPathComponent("v1.mp4")
        try FileManager.default.copyItem(at: takeURL, to: renderV1)
        let qaV1Dir = CatchEditEngine.qaDirURL(in: projectDir).appendingPathComponent("v1", isDirectory: true)
        try FileManager.default.createDirectory(at: qaV1Dir, withIntermediateDirectories: true)
        try "{\"verdict\":\"PASS\",\"layers\":{},\"issues\":[]}".write(to: qaV1Dir.appendingPathComponent("qa-report.json"), atomically: true, encoding: .utf8)
        try "<html></html>".write(to: CatchEditEngine.reviewDirURL(in: projectDir).appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let completedStages = ProjectStageReader.readStages(in: projectDir, invokeEditorPy: false)
        XCTAssertEqual(completedStages.first(where: { $0.stage == .style })?.status, .complete)
        XCTAssertEqual(completedStages.first(where: { $0.stage == .storyboard })?.status, .complete)
        XCTAssertEqual(completedStages.first(where: { $0.stage == .sound })?.status, .complete)
        XCTAssertEqual(completedStages.first(where: { $0.stage == .qa })?.status, .complete)
        XCTAssertEqual(completedStages.first(where: { $0.stage == .review })?.status, .complete)

        // Adding an open revision note marks Review stage as stale
        _ = try RevisionLedgerStore.addNote(in: projectDir, version: "v1", time: 0.5, fps: 30, text: "Adjust timing")
        let staleStages = ProjectStageReader.readStages(in: projectDir, invokeEditorPy: false)
        XCTAssertEqual(staleStages.first(where: { $0.stage == .review })?.status, .stale)

        // Also verify live `editor.py project status --json` integration when python3 & toolkit exist
        let runtime = LocalMacVideoEditingRuntime.shared
        if runtime.resolve(.python3).isAvailable && runtime.resolve(.toolkit).isAvailable {
            let pyStages = ProjectStageReader.readStages(in: projectDir, invokeEditorPy: true, runtime: runtime)
            XCTAssertEqual(pyStages.count, 6)
        }
    }

    // MARK: - 9. 4-Layer QA Report Schema (`timeWindow.start` & `layer.reason`) & Word Transcript Drag Hit-Testing

    func testQAReportParserExtractsVideoQATimeWindowAndLayerReasons() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchQAParse-\(UUID().uuidString)", isDirectory: true)
        let qaDir = tmp.appendingPathComponent("qa/v1", isDirectory: true)
        let inspectDir = qaDir.appendingPathComponent("inspect", isDirectory: true)
        try FileManager.default.createDirectory(at: inspectDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let reportURL = qaDir.appendingPathComponent("qa-report.json")
        let sampleJSON = """
        {
          "verdict": "PASS_WITH_WARNINGS",
          "layers": {
            "technical": { "status": "pass", "stats": { "integratedLufs": -14.2, "truePeak": -1.4 }, "issues": [] },
            "transcript": { "status": "warn", "issues": [] },
            "semantic": { "status": "skipped", "reason": "GEMINI_API_KEY not set", "issues": [] },
            "frames": { "status": "skipped", "reason": "TYPESAFE_API_KEY not set", "issues": [] }
          },
          "issues": [
            {
              "id": "L2-seam-1",
              "source": "transcript",
              "severity": "MEDIUM",
              "timeWindow": { "start": 12.45, "end": 12.90 },
              "message": "Possible clipped consonant at seam"
            }
          ]
        }
        """
        try sampleJSON.write(to: reportURL, atomically: true, encoding: .utf8)

        let parsed = try XCTUnwrap(StudioReviewArtifactsLoader.loadQAReport(at: reportURL.path, version: "v1"))
        XCTAssertEqual(parsed.verdict, "PASS_WITH_WARNINGS")
        XCTAssertEqual(parsed.issues.count, 1)
        XCTAssertEqual(parsed.issues[0].timeSeconds ?? -1, 12.45, accuracy: 0.001)
        XCTAssertEqual(parsed.issues[0].message, "Possible clipped consonant at seam")
        XCTAssertEqual(parsed.layers.count, 4)
        let sem = parsed.layers.first(where: { $0.id == "semantic" })
        XCTAssertEqual(sem?.metrics.first, "GEMINI_API_KEY not set")
    }

    func testWordTranscriptDragHitTesterSelectsExpectedWordSpan() {
        let frames: [Int: CGRect] = [
            0: CGRect(x: 0, y: 0, width: 40, height: 20),
            1: CGRect(x: 44, y: 0, width: 50, height: 20),
            2: CGRect(x: 98, y: 0, width: 45, height: 20),
            3: CGRect(x: 0, y: 25, width: 60, height: 20)
        ]
        XCTAssertEqual(WordTranscriptHitTester.wordIndex(at: CGPoint(x: 10, y: 10), frames: frames), 0)
        XCTAssertEqual(WordTranscriptHitTester.wordIndex(at: CGPoint(x: 110, y: 10), frames: frames), 2)
        XCTAssertEqual(WordTranscriptHitTester.wordIndex(at: CGPoint(x: 20, y: 35), frames: frames), 3)
        // Gap between word 0 and word 1 still resolves cleanly
        XCTAssertNotNil(WordTranscriptHitTester.wordIndex(at: CGPoint(x: 42, y: 10), frames: frames))
    }

    @MainActor
    func testStreamingSkillEditCancellationLeavesRawTakeUntouched() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchCancelSkill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let takeURL = tmp.appendingPathComponent("CancelTake.mp4")
        try await writeSyntheticMP4(to: takeURL, width: 640, height: 360, durationSeconds: 2.0)
        let rawStampBefore = try TakeMediaStamp.from(url: takeURL, requireMP4: true)

        let slowScript = tmp.appendingPathComponent("slow-agent.sh")
        try "#!/bin/sh\necho starting\nsleep 10\n".write(to: slowScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowScript.path)

        let history = HistoryStore(rootDirectory: tmp.appendingPathComponent("History", isDirectory: true))
        let controller = HyperFramesEditController(
            bundle: RecordedTakeBundle(primaryVideoURL: takeURL),
            historyStore: history
        )
        controller.startSkillEdit(enableBridgeAndSelect: false, localAgentCommandOverride: [slowScript.path])
        try? await Task.sleep(for: .milliseconds(250))
        controller.cancelCurrentJob()

        if case .cancelled = controller.jobState {
            // Expected
        } else {
            XCTFail("Expected cancelled job state, got \(controller.jobState)")
        }
        XCTAssertEqual(try TakeMediaStamp.from(url: takeURL, requireMP4: true), rawStampBefore)
    }
}

// MARK: - QA Audit 2026-12-11 Regression (P2-8 configured Python runtime)

extension VideoStudioUXv2Tests {
    func testExternalAgentPromptUsesConfiguredPythonAndRoundTripsQuotedPaths() throws {
        let python = "/opt/My Tools/py \"3.12\"/bin/python3"
        let script = "/opt/Catch Scripts/it's \"quoted\"/catch-studio-mcp.py"
        let prompt = SkillLaneCatalog.buildStructuredPrompt(context: SkillEditPromptContext(
            lane: SkillLaneCatalog.lane(for: .podcastHookSplitter),
            takeURL: URL(fileURLWithPath: "/tmp/demo-take.mp4"),
            projectDir: URL(fileURLWithPath: "/tmp/demo-take.catch-edit"),
            mcpScriptPath: script,
            pythonExecutablePath: python
        ))
        XCTAssertFalse(prompt.contains("/opt/homebrew/bin/python3"))
        let jsonBlock = try XCTUnwrap(prompt.components(separatedBy: "```json\n").dropFirst().first?.components(separatedBy: "\n```").first)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonBlock.utf8)) as? [String: Any])
        let server = try XCTUnwrap((parsed["mcpServers"] as? [String: Any])?["catch-studio"] as? [String: Any])
        XCTAssertEqual(server["command"] as? String, python)
        XCTAssertEqual(server["args"] as? [String], [script])

        // No validated runtime: the prompt surfaces that instead of handing off a broken config.
        let unavailable = SkillLaneCatalog.buildStructuredPrompt(context: SkillEditPromptContext(
            lane: SkillLaneCatalog.lane(for: .podcastHookSplitter),
            takeURL: URL(fileURLWithPath: "/tmp/demo-take.mp4"),
            projectDir: URL(fileURLWithPath: "/tmp/demo-take.catch-edit"),
            mcpScriptPath: script
        ))
        XCTAssertFalse(unavailable.contains("\"mcpServers\""))
        XCTAssertTrue(unavailable.contains("no validated Python 3 runtime"))
    }
}

// MARK: - Gemini CLI as a Skill Edit agent

extension VideoStudioUXv2Tests {
    @MainActor
    func testGeminiCLIIsDetectedSelectableAndRunsSkillEditHeadlessly() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CatchGeminiRunner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fakeGemini = tmp.appendingPathComponent("gemini")
        let argsLog = tmp.appendingPathComponent("gemini-args.txt")
        let takeURL = tmp.appendingPathComponent("Take.mp4")
        let renderFixture = tmp.appendingPathComponent("render-fixture.mp4")
        try await writeSyntheticMP4(to: takeURL, width: 640, height: 360, durationSeconds: 2.0)
        try await writeSyntheticMP4(to: renderFixture, width: 640, height: 360, durationSeconds: 2.0)
        try """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo "0.20.0"
          exit 0
        fi
        for a in "$@"; do printf '%s\\n' "$a" >> "\(argsLog.path)"; done
        mkdir -p "$CATCH_PROJECT_DIR/renders"
        cp "\(renderFixture.path)" "$CATCH_PROJECT_DIR/renders/v1.mp4"
        echo "gemini: rendered v1.mp4"
        """.write(to: fakeGemini, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGemini.path)

        var overrides = VideoEditingRuntimeOverrides()
        overrides[.gemini] = fakeGemini.path
        XCTAssertEqual(overrides.geminiPath, fakeGemini.path)
        // Settings persistence round-trip (older saved overrides without geminiPath still decode).
        let decoded = try JSONDecoder().decode(VideoEditingRuntimeOverrides.self, from: JSONEncoder().encode(overrides))
        XCTAssertEqual(decoded[.gemini], fakeGemini.path)
        XCTAssertNil(try JSONDecoder().decode(VideoEditingRuntimeOverrides.self, from: Data(#"{"codexPath":"/x"}"#.utf8))[.gemini])

        let frozen = overrides
        let runtime = LocalMacVideoEditingRuntime(overridesProvider: { frozen })
        let resolved = runtime.resolve(.gemini)
        XCTAssertTrue(resolved.isAvailable)
        XCTAssertEqual(resolved.source, .settingsOverride)
        XCTAssertTrue(runtime.availableAgentCLIs().contains { $0.toolID == .gemini })
        XCTAssertEqual(runtime.preferredAgentCLI(preferred: .gemini)?.toolID, .gemini)
        let check = try XCTUnwrap(runtime.diagnose().checks.first { $0.id == .gemini })
        XCTAssertTrue(check.isAvailable)
        XCTAssertEqual(check.displayName, "Gemini CLI")

        let controller = HyperFramesEditController(
            bundle: RecordedTakeBundle(primaryVideoURL: takeURL),
            runtime: runtime,
            historyStore: HistoryStore(rootDirectory: tmp.appendingPathComponent("History", isDirectory: true))
        )
        controller.selectedSkillLane = .brandedAdEdit
        controller.preferredAgentCLI = .gemini
        XCTAssertEqual(controller.resolvedAgentCLI?.toolID, .gemini)

        await controller.runSkillEditAndWait(enableBridgeAndSelect: false)
        XCTAssertEqual(controller.selectedVersion, .editedVersion("v1"))
        XCTAssertTrue(controller.jobLogs.contains { $0.contains("gemini: rendered v1.mp4") })

        let args = try String(contentsOf: argsLog, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(args.first, "-p", "Gemini must run one prompt headlessly")
        XCTAssertTrue(args.contains("--approval-mode"))
        XCTAssertTrue(args.contains("auto_edit"))
        XCTAssertFalse(args.contains("--yolo"), "shell commands must not be auto-approved")
    }
}
