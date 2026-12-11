import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import XCTest
@testable import CatchCore

final class HyperFramesReviewUITests: XCTestCase {

    // MARK: - Test Doubles

    private final class StubRuntime: VideoEditingRuntime, @unchecked Sendable {
        let runtimeKind: VideoEditingRuntimeKind = .localMac
        let base = LocalMacVideoEditingRuntime()
        let fakeHFPath: String
        let fakeQADir: String
        let fakeNodePath: String

        init(fakeHFPath: String, fakeQADir: String, fakeNodePath: String) {
            self.fakeHFPath = fakeHFPath
            self.fakeQADir = fakeQADir
            self.fakeNodePath = fakeNodePath
        }

        func diagnose() -> VideoEditingDoctorReport { base.diagnose() }
        func subprocessEnvironment() -> [String: String] { base.subprocessEnvironment() }

        func resolve(_ tool: VideoEditingToolID) -> ResolvedRuntimeTool {
            switch tool {
            case .hyperframes:
                return ResolvedRuntimeTool(toolID: .hyperframes, path: fakeHFPath, source: .settingsOverride, isAvailable: true)
            case .videoQA:
                return ResolvedRuntimeTool(toolID: .videoQA, path: fakeQADir, source: .settingsOverride, isAvailable: true)
            case .node:
                return ResolvedRuntimeTool(toolID: .node, path: fakeNodePath, source: .settingsOverride, version: "22.0.0", isAvailable: true)
            default:
                return base.resolve(tool)
            }
        }
    }

    private final class MockEditExecutor: EditCommandExecutor, @unchecked Sendable {
        let fakeHFPath: String
        let fakeQADir: String
        let renderedFixtureURL: URL
        var failRender = false
        var renderDelaySeconds: TimeInterval = 0
        var qaVerdictToReturn = "PASS"
        let canceller: CancellableProcessExecutor

        init(fakeHFPath: String, fakeQADir: String, renderedFixtureURL: URL, canceller: CancellableProcessExecutor) {
            self.fakeHFPath = fakeHFPath
            self.fakeQADir = fakeQADir
            self.renderedFixtureURL = renderedFixtureURL
            self.canceller = canceller
        }

        func execute(
            executable: String,
            arguments: [String],
            workingDirectory: URL?,
            environment: [String: String],
            timeoutSeconds: TimeInterval
        ) -> RuntimeProbeOutput? {
            if canceller.isCancelled { return nil }

            if executable == fakeHFPath {
                if renderDelaySeconds > 0 {
                    let end = Date().addingTimeInterval(renderDelaySeconds)
                    while Date() < end {
                        if canceller.isCancelled { return nil }
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
                if failRender {
                    return RuntimeProbeOutput(exitCode: 2, stdout: "", stderr: "Simulated HyperFrames render failure")
                }
                if let outIdx = arguments.firstIndex(of: "--output"), outIdx + 1 < arguments.count {
                    let dst = URL(fileURLWithPath: arguments[outIdx + 1])
                    try? FileManager.default.copyItem(at: renderedFixtureURL, to: dst)
                    return RuntimeProbeOutput(exitCode: 0, stdout: "rendered \(dst.lastPathComponent)")
                }
                return RuntimeProbeOutput(exitCode: 1, stdout: "", stderr: "missing --output")
            }

            if executable.hasPrefix(fakeQADir) || arguments.contains(where: { $0.contains("qa-video.ts") }) {
                if let outIdx = arguments.firstIndex(of: "--out"), outIdx + 1 < arguments.count {
                    let outDir = URL(fileURLWithPath: arguments[outIdx + 1], isDirectory: true)
                    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                    let reportObj: [String: Any] = [
                        "verdict": qaVerdictToReturn,
                        "layers": ["technical": ["status": "pass"]],
                        "issues": []
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: reportObj, options: [.prettyPrinted]) {
                        try? data.write(to: outDir.appendingPathComponent("qa-report.json"))
                        try? "# QA \(qaVerdictToReturn)\n".write(to: outDir.appendingPathComponent("qa-report.md"), atomically: true, encoding: .utf8)
                        let exit: Int32 = qaVerdictToReturn == "PASS" ? 0 : (qaVerdictToReturn == "PASS_WITH_WARNINGS" ? 1 : 2)
                        return RuntimeProbeOutput(exitCode: exit, stdout: String(decoding: data, as: UTF8.self))
                    }
                }
            }

            return canceller.execute(
                executable: executable,
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment,
                timeoutSeconds: timeoutSeconds
            )
        }
    }

    private func writeSyntheticMP4(to url: URL, width: Int = 320, height: Int = 240, durationSeconds: Double = 2.0) async throws {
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

    private func makeFixture() async throws -> (
        root: URL,
        bundle: RecordedTakeBundle,
        history: HistoryStore,
        runtime: StubRuntime,
        canceller: CancellableProcessExecutor,
        executor: MockEditExecutor,
        renderFixture: URL
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatchReviewUI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let takeDir = root.appendingPathComponent("TakeDemo", isDirectory: true)
        let fakeBin = root.appendingPathComponent("fakebin", isDirectory: true)
        let fakeQA = root.appendingPathComponent("fakeqa", isDirectory: true)
        try FileManager.default.createDirectory(at: takeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeQA, withIntermediateDirectories: true)

        let screenURL = takeDir.appendingPathComponent("TakeDemo-screen.mp4")
        let cameraURL = takeDir.appendingPathComponent("TakeDemo-camera.mp4")
        let compositeURL = takeDir.appendingPathComponent("TakeDemo-composite.mp4")
        let renderFixture = root.appendingPathComponent("render-fixture.mp4")

        try await writeSyntheticMP4(to: screenURL, width: 640, height: 360, durationSeconds: 2.5)
        try await writeSyntheticMP4(to: cameraURL, width: 320, height: 240, durationSeconds: 2.5)
        try await writeSyntheticMP4(to: compositeURL, width: 640, height: 360, durationSeconds: 2.5)
        try await writeSyntheticMP4(to: renderFixture, width: 640, height: 360, durationSeconds: 1.8)

        let cues = [
            CaptionCue(start: 0.0, end: 0.5, text: "Hello Catch"),
            CaptionCue(start: 0.55, end: 0.8, text: "um"),
            CaptionCue(start: 1.8, end: 2.4, text: "HyperFrames rocks")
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
            script: "Hello Catch, HyperFrames rocks.",
            editNotes: "Tighten pauses and add clean demo polish."
        )
        try TakeHandoffStore.write(handoff, for: screenURL)

        let fakeHF = fakeBin.appendingPathComponent("hyperframes")
        let fakeNode = fakeBin.appendingPathComponent("node")
        try "#!/bin/sh\nexit 0\n".write(to: fakeHF, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nexit 0\n".write(to: fakeNode, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeHF.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeNode.path)

        let history = HistoryStore(rootDirectory: root.appendingPathComponent("History", isDirectory: true))
        let runtime = StubRuntime(fakeHFPath: fakeHF.path, fakeQADir: fakeQA.path, fakeNodePath: fakeNode.path)
        let canceller = CancellableProcessExecutor()
        let executor = MockEditExecutor(fakeHFPath: fakeHF.path, fakeQADir: fakeQA.path, renderedFixtureURL: renderFixture, canceller: canceller)

        return (root, bundle, history, runtime, canceller, executor, renderFixture)
    }

    // MARK: - Tests

    @MainActor
    func testQuickPresetsVersionSwitchingQABadgesAndDeliveryTarget() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        let rawStampBefore = try TakeMediaStamp.from(url: fx.bundle.primaryVideoURL, requireMP4: true)
        let engine = CatchEditEngine(runtime: fx.runtime, executor: fx.executor)
        let controller = HyperFramesEditController(
            bundle: fx.bundle,
            runtime: fx.runtime,
            historyStore: fx.history,
            engine: engine,
            executor: fx.canceller
        )
        let reviewModel = TakeReviewModel(bundle: fx.bundle, hyperFramesController: controller)

        // Pre-filled custom instructions from .handoff.json edit_notes
        XCTAssertEqual(controller.customInstructions, "Tighten pauses and add clean demo polish.")
        XCTAssertEqual(reviewModel.selectedTrack, .composite)
        XCTAssertEqual(reviewModel.deliveryTarget, .rawTake)

        // 1. Tighten Silences preset -> creates v1, runs QA, switches Review Take playback & delivery target to v1
        await controller.runPresetAndWait(.tightenSilences)
        if case .completed(let msg) = controller.jobState {
            XCTAssertTrue(msg.contains("v1"), "Unexpected completion message: \(msg)")
        } else {
            XCTFail("Expected completed state, got \(controller.jobState)")
        }
        XCTAssertEqual(controller.versions.count, 1)
        XCTAssertEqual(controller.selectedVersion, .editedVersion("v1"))
        XCTAssertEqual(controller.activeQAVerdict, "PASS")
        XCTAssertEqual(reviewModel.deliveryTarget, .editedVersion)
        XCTAssertEqual(reviewModel.resolvedDeliveryURL.lastPathComponent, "v1.mp4")
        XCTAssertEqual(reviewModel.source.lastPathComponent, "v1.mp4")

        // 2. Polish Screen Demo preset -> creates v2
        await controller.runPresetAndWait(.polishScreenDemo)
        XCTAssertEqual(controller.versions.count, 2)
        XCTAssertEqual(controller.selectedVersion, .editedVersion("v2"))
        XCTAssertEqual(reviewModel.source.lastPathComponent, "v2.mp4")

        // 3. Burn Karaoke Captions preset -> creates v3
        await controller.runPresetAndWait(.burnKaraokeCaptions)
        XCTAssertEqual(controller.versions.count, 3)
        XCTAssertEqual(controller.selectedVersion, .editedVersion("v3"))
        XCTAssertEqual(reviewModel.source.lastPathComponent, "v3.mp4")

        // 4. Run QA Check on v3 with PASS_WITH_WARNINGS -> updates badge on v3
        fx.executor.qaVerdictToReturn = "PASS_WITH_WARNINGS"
        await controller.runPresetAndWait(.runQACheck)
        XCTAssertEqual(controller.activeQAVerdict, "PASS_WITH_WARNINGS")
        XCTAssertNotNil(controller.activeQAReportPath)

        // 5. Switch cleanly back to Raw Take and between tracks, then back to v1
        controller.selectVersion(.rawTake, rawFallback: reviewModel.rawTrackURL)
        XCTAssertFalse(reviewModel.isViewingEditedVersion)
        XCTAssertEqual(reviewModel.deliveryTarget, .rawTake)
        XCTAssertEqual(reviewModel.source, fx.bundle.compositePreviewURL)

        reviewModel.switchTrack(to: .camera)
        XCTAssertEqual(reviewModel.source, fx.bundle.cameraVideoURL)
        XCTAssertEqual(reviewModel.resolvedDeliveryURL, fx.bundle.cameraVideoURL)

        controller.selectVersion(.editedVersion("v1"), rawFallback: reviewModel.rawTrackURL)
        XCTAssertTrue(reviewModel.isViewingEditedVersion)
        XCTAssertEqual(reviewModel.source.lastPathComponent, "v1.mp4")
        XCTAssertEqual(reviewModel.resolvedDeliveryURL.lastPathComponent, "v1.mp4")

        // Raw source take is completely untouched
        XCTAssertEqual(try TakeMediaStamp.from(url: fx.bundle.primaryVideoURL, requireMP4: true), rawStampBefore)
    }

    @MainActor
    func testJobCancellationAndFailureRecoveryKeepRawTakeIntactAndPlayable() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        let rawStampBefore = try TakeMediaStamp.from(url: fx.bundle.primaryVideoURL, requireMP4: true)
        let engine = CatchEditEngine(runtime: fx.runtime, executor: fx.executor)
        let controller = HyperFramesEditController(
            bundle: fx.bundle,
            runtime: fx.runtime,
            historyStore: fx.history,
            engine: engine,
            executor: fx.canceller
        )
        let reviewModel = TakeReviewModel(bundle: fx.bundle, hyperFramesController: controller)

        // 1. Test Cancellation during a slow render
        fx.executor.renderDelaySeconds = 3.0
        controller.startPreset(.polishScreenDemo)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(controller.jobState.isRunning)
        controller.cancelCurrentJob()
        if case .cancelled = controller.jobState {
            // expected
        } else {
            XCTFail("Expected cancelled state, got \(controller.jobState)")
        }
        XCTAssertEqual(controller.selectedVersion, .rawTake)
        XCTAssertTrue(controller.versions.isEmpty)

        // 2. Test Render Failure Recovery
        fx.executor.renderDelaySeconds = 0
        fx.executor.failRender = true
        await controller.runPresetAndWait(.polishScreenDemo)
        if case .failed(let msg) = controller.jobState {
            XCTAssertTrue(msg.contains("HyperFrames render exited 2"))
        } else {
            XCTFail("Expected failed state, got \(controller.jobState)")
        }
        XCTAssertEqual(controller.selectedVersion, .rawTake)
        XCTAssertTrue(controller.versions.isEmpty)
        XCTAssertEqual(reviewModel.source, fx.bundle.compositePreviewURL)

        // Raw take remains byte-identical and playable
        XCTAssertEqual(try TakeMediaStamp.from(url: fx.bundle.primaryVideoURL, requireMP4: true), rawStampBefore)
        let playable = await ScreenRecordingStudio.isPlayableVideo(at: fx.bundle.primaryVideoURL)
        XCTAssertTrue(playable)
    }

    @MainActor
    func testAgentEditHandoffSavesInstructionsAndAutoImportsRenderedVersion() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        let engine = CatchEditEngine(runtime: fx.runtime, executor: fx.executor)
        let controller = HyperFramesEditController(
            bundle: fx.bundle,
            runtime: fx.runtime,
            historyStore: fx.history,
            engine: engine,
            executor: fx.canceller
        )
        let reviewModel = TakeReviewModel(bundle: fx.bundle, hyperFramesController: controller)

        controller.customInstructions = "Zoom into the terminal at 0.8s and add a callout."

        // Local CLI script simulating an agent that writes renders/v_agent.mp4 inside $CATCH_PROJECT_DIR
        let agentScript = fx.root.appendingPathComponent("mock-agent.sh")
        try """
        #!/bin/sh
        cp "\(fx.renderFixture.path)" "$CATCH_PROJECT_DIR/renders/v_agent.mp4"
        echo "agent rendered v_agent.mp4"
        """.write(to: agentScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agentScript.path)

        await controller.runAgentEditHandoffAndWait(
            enableBridgeAndSelect: false,
            copyPromptToPasteboard: false,
            localAgentCommand: ["/bin/sh", agentScript.path]
        )

        if case .completed(let summary) = controller.jobState {
            XCTAssertTrue(summary.contains("v_agent"))
        } else {
            XCTFail("Expected completed state, got \(controller.jobState)")
        }
        XCTAssertEqual(controller.selectedVersion, .editedVersion("v_agent"))
        XCTAssertEqual(reviewModel.source.lastPathComponent, "v_agent.mp4")
        XCTAssertNotNil(controller.lastMCPPrompt)
        let projectDir = try XCTUnwrap(controller.activeProjectDir)
        let savedInstructions = try String(contentsOf: projectDir.appendingPathComponent("agent-instructions.md"), encoding: .utf8)
        XCTAssertEqual(savedInstructions, "Zoom into the terminal at 0.8s and add a callout.")
    }

    @MainActor
    func testLinkedPlayheadStartEndScrubbingAndFrameActions() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        let engine = CatchEditEngine(runtime: fx.runtime, executor: fx.executor)
        let controller = HyperFramesEditController(
            bundle: fx.bundle,
            runtime: fx.runtime,
            historyStore: fx.history,
            engine: engine,
            executor: fx.canceller
        )
        let reviewModel = TakeReviewModel(bundle: fx.bundle, hyperFramesController: controller)
        for _ in 0..<40 where !reviewModel.playable {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(reviewModel.playable)
        reviewModel.nominalFPS = 30.0

        // 1. Scrubbing Start slider moves the linked video playhead; End never falls behind Start
        reviewModel.updateStart(1.0, scrubPlayer: true)
        XCTAssertEqual(reviewModel.start, 1.0, accuracy: 0.001)
        XCTAssertEqual(reviewModel.playhead, 1.0, accuracy: 0.001)
        XCTAssertEqual(reviewModel.currentFrameNumber, 30)

        // 2. Step forward/backward by 1 frame and bind Start / End from the video playhead
        reviewModel.stepFrame(by: 3)
        XCTAssertEqual(reviewModel.playhead, 1.1, accuracy: 0.002)
        reviewModel.setStartToPlayhead()
        XCTAssertEqual(reviewModel.start, 1.1, accuracy: 0.002)

        reviewModel.seek(to: 2.0, pause: true)
        reviewModel.setEndToPlayhead()
        XCTAssertEqual(reviewModel.end, 2.0, accuracy: 0.001)

        // 3. Add a timecoded Comment at the current frame -> appends to instructions & persists marker
        let commentMarker = await controller.performAddFrameAction(
            kind: .comment,
            at: reviewModel.playhead,
            fps: reviewModel.nominalFPS,
            text: "Tighten reaction here"
        )
        XCTAssertNotNil(commentMarker)
        XCTAssertTrue(controller.customInstructions.contains("[00:02.0 · f60] Tighten reaction here"))
        XCTAssertEqual(controller.frameMarkers.count, 1)

        // 4. Add Callout, Zoom, and Cut Range actions directly onto the HyperFrames project
        let calloutMarker = await controller.performAddFrameAction(
            kind: .callout,
            at: 0.5,
            fps: 30.0,
            text: "Watch this"
        )
        let zoomMarker = await controller.performAddFrameAction(
            kind: .zoom,
            at: 1.0,
            fps: 30.0,
            text: "Punch in"
        )
        let cutMarker = await controller.performAddFrameAction(
            kind: .cutRange,
            at: reviewModel.start,
            endTime: reviewModel.end,
            fps: 30.0,
            text: "Remove filler"
        )
        XCTAssertNotNil(calloutMarker)
        XCTAssertNotNil(zoomMarker)
        XCTAssertNotNil(cutMarker)
        XCTAssertEqual(controller.frameMarkers.count, 4)

        let projectDir = try XCTUnwrap(controller.activeProjectDir)
        let state = try engine.loadState(in: projectDir)
        let edl = try engine.loadOrCreateEDL(state: state, in: projectDir)
        XCTAssertEqual(state.callouts.count, 1)
        XCTAssertEqual(state.callouts.first?.text, "Watch this")
        XCTAssertEqual(state.zooms.count, 1)
        XCTAssertEqual(state.zooms.first?.scale, 1.35)
        XCTAssertEqual(edl.cuts.count, 1)
        XCTAssertEqual(edl.cuts.first?.start ?? -1, 1.1, accuracy: 0.01)
        XCTAssertEqual(edl.cuts.first?.end ?? -1, 2.0, accuracy: 0.01)

        // 5. Removing a marker persists cleanly
        if let id = commentMarker?.id {
            controller.removeFrameMarker(id)
        }
        XCTAssertEqual(controller.frameMarkers.count, 3)
    }
}

// MARK: - QA Audit 2026-12-11 Regressions (P1-3 failed cut staging, P2-4 window release)

extension HyperFramesReviewUITests {
    func testFailedCutRenderThrowsKeepsPreviousStagedBytesAndCreatesNoReadyVersion() async throws {
        let root = try QAAuditFixtures.makeTempDir("failed-cut")
        defer { try? FileManager.default.removeItem(at: root) }
        let take = root.appendingPathComponent("take.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: take, frameDuration: CMTime(value: 1, timescale: 30), frameCount: 90)

        let runtime = QAFakeRuntime()
        runtime.overrides[.ffmpeg] = ResolvedRuntimeTool(toolID: .ffmpeg, path: "/fake/ffmpeg", source: .settingsOverride, isAvailable: true)
        let executor = QARecordingExecutor { executable, arguments in
            if executable == "/fake/ffmpeg" {
                return RuntimeProbeOutput(exitCode: 1, stdout: "", stderr: "forced trim/concat failure")
            }
            return ProcessEditCommandExecutor().execute(executable: executable, arguments: arguments, workingDirectory: nil, environment: [:], timeoutSeconds: 30)
        }
        let engine = CatchEditEngine(runtime: runtime, executor: executor)
        let (state, _) = try engine.initEditProject(takeURL: take)
        let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
        let staged = CatchEditEngine.compositionDirURL(in: dir).appendingPathComponent("media/screen.mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))
        let stagedHashBefore = try QAAuditFixtures.sha256(staged)
        let stagedInodeBefore = QAAuditFixtures.inode(staged)

        XCTAssertThrowsError(try engine.cutByTranscript(projectDir: dir, removeRanges: [(start: 1.0, end: 2.0, reason: "test")])) { error in
            guard case CatchEditError.commandFailed(let message) = error else {
                return XCTFail("Expected commandFailed, got \(error)")
            }
            XCTAssertTrue(message.contains("uncut source was not staged"))
        }
        XCTAssertTrue(executor.calls.contains { $0.executable == "/fake/ffmpeg" }, "the trim executor must have been attempted")
        XCTAssertEqual(try QAAuditFixtures.sha256(staged), stagedHashBefore, "last staged output must survive")
        XCTAssertEqual(QAAuditFixtures.inode(staged), stagedInodeBefore)

        // Rendering must stop before producing a version while the cut cannot be applied.
        XCTAssertThrowsError(try engine.renderTake(projectDir: dir, version: "v1", dryRun: true))
        let renders = (try? FileManager.default.contentsOfDirectory(atPath: CatchEditEngine.rendersDirURL(in: dir).path)) ?? []
        XCTAssertFalse(renders.contains { $0.hasSuffix(".mp4") })
    }

    @MainActor
    func testClosingReviewStudioReleasesWindowAndStopsPlaybackWithoutOpeningAnother() async throws {
        let root = try QAAuditFixtures.makeTempDir("review-close")
        defer { try? FileManager.default.removeItem(at: root) }
        let take = root.appendingPathComponent("review.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: take, frameDuration: CMTime(value: 1, timescale: 30), frameCount: 30)

        let controller = TakeReviewWindowController()
        weak var weakWindow: NSWindow?
        weak var weakModel: TakeReviewModel?
        var player: AVPlayer?
        autoreleasepool {
            let (window, model) = controller.makeWindow(bundle: TakeReviewWindowController.discoverBundle(for: take))
            weakWindow = window
            weakModel = model
            player = model.player
            model.player.play()
            XCTAssertEqual(controller.retainedWindowCount, 1)
            window.close()
        }
        for _ in 0..<50 where weakWindow != nil || weakModel != nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            await Task.yield()
        }
        XCTAssertEqual(controller.retainedWindowCount, 0, "closed window must be dropped immediately")
        XCTAssertEqual(player?.rate ?? 0, 0, "playback must stop on close")
        XCTAssertNil(weakModel, "review model must be released after close")
        XCTAssertNil(weakWindow, "review window must be released after close")
    }
}
