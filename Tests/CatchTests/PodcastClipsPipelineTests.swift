import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import XCTest
@testable import CatchCore

final class PodcastClipsPipelineTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(_ prefix: String = "catch-podcast-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSyntheticMP4(to url: URL, width: Int = 320, height: Int = 180, durationSeconds: Double = 2.0) async throws {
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
            writer.finishWriting { continuation.resume(returning: writer.status == .completed) }
        }
        XCTAssertTrue(ok)
    }

    // MARK: - Milestone A: External Media Import

    func testExternalMediaImportReferencesInPlaceAndWritesHandoffV2() async throws {
        let root = try makeTempDir("ext-import")
        defer { try? FileManager.default.removeItem(at: root) }

        let episodeURL = root.appendingPathComponent("Episode-01.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 2.0)
        let originalBytes = try Data(contentsOf: episodeURL)
        let stampBefore = try TakeMediaStamp.from(url: episodeURL, requireMP4: false)

        let srtURL = root.appendingPathComponent("Episode-01.srt")
        let srt = """
        1
        00:00:00,200 --> 00:00:01,100
        Three lessons from building local tools

        2
        00:00:01,200 --> 00:00:01,900
        Zero cloud uploads required
        """
        try srt.write(to: srtURL, atomically: true, encoding: .utf8)

        let history = HistoryStore(rootDirectory: root.appendingPathComponent("History", isDirectory: true))
        let result = try ExternalMediaImporter.importFile(
            at: episodeURL,
            title: "Episode 01 — Local Workflows",
            transcriptPath: srtURL.path,
            historyStore: history
        )

        // Source file referenced in place, never copied or mutated
        XCTAssertEqual(result.sourceURL.standardizedFileURL.path, episodeURL.standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: episodeURL), originalBytes)
        XCTAssertEqual(try TakeMediaStamp.from(url: episodeURL, requireMP4: false), stampBefore)
        XCTAssertEqual(result.historyItem.filePath, episodeURL.standardizedFileURL.path)

        // Handoff v2 persisted and passes stamp verification
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.handoffURL.path))
        let loadedHandoff = try TakeHandoffStore.read(for: episodeURL, verifyMediaStamp: true)
        XCTAssertEqual(loadedHandoff.version, 2)
        XCTAssertEqual(loadedHandoff.capture_mode, "external_import")
        XCTAssertEqual(loadedHandoff.mp4, "Episode-01.mp4")
        XCTAssertEqual(loadedHandoff.media, stampBefore)

        // Attached transcript parsed into .catch-edit sidecar
        let projectDir = try XCTUnwrap(result.projectDir)
        XCTAssertEqual(result.attachedTranscriptWordCount, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: CatchEditEngine.sourceTranscriptURL(in: projectDir).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: CatchEditEngine.outputTranscriptURL(in: projectDir).path))

        // History registration is idempotent on re-import
        let second = try ExternalMediaImporter.importFile(
            at: episodeURL,
            title: "Episode 01 — Updated Title",
            historyStore: history
        )
        XCTAssertEqual(second.historyItem.id, result.historyItem.id)
        XCTAssertEqual(history.videoTakes(limit: 20).count, 1)
    }

    func testExternalMediaImportRejectsTraversalAndUnsupportedExtensions() throws {
        let root = try makeTempDir("ext-reject")
        defer { try? FileManager.default.removeItem(at: root) }
        let history = HistoryStore(rootDirectory: root.appendingPathComponent("History", isDirectory: true))

        let traversalURL = URL(fileURLWithPath: root.path + "/../escape.mp4")
        XCTAssertThrowsError(try ExternalMediaImporter.importFile(at: traversalURL, historyStore: history))

        let txtFile = root.appendingPathComponent("notes.txt")
        try "not a video".write(to: txtFile, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ExternalMediaImporter.importFile(at: txtFile, historyStore: history))
    }

    func testExternalTranscriptParsersHandleVTTAndTimestampedText() throws {
        let vtt = """
        WEBVTT

        00:00:01.000 --> 00:00:02.500
        <i>Hello</i> world from VTT
        """
        let vttWords = ExternalMediaImporter.parseVTT(vtt)
        XCTAssertEqual(vttWords.map(\.text), ["Hello", "world", "from", "VTT"])
        XCTAssertEqual(vttWords.first?.start ?? 0, 1.0, accuracy: 0.01)
        XCTAssertEqual(vttWords.last?.end ?? 0, 2.5, accuracy: 0.01)

        let stamped = """
        [00:00:00] First line here
        [00:00:04] Second line follows
        """
        let txtWords = ExternalMediaImporter.parsePlainText(stamped, totalDuration: 8.0)
        XCTAssertEqual(txtWords.count, 6)
        XCTAssertEqual(txtWords[0].start, 0.0, accuracy: 0.01)
        XCTAssertEqual(txtWords[3].start, 4.0, accuracy: 0.01)
    }

    // MARK: - Milestone A: Brand Kit CRUD, Preview, Export/Import & Safeguard

    func testBrandKitCRUDDatedRulesExportImportAndPreviewHTML() throws {
        let root = try makeTempDir("brand-kits")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = BrandKitStore(directory: root.appendingPathComponent("BrandKits", isDirectory: true))
        XCTAssertTrue(store.listKits().isEmpty)

        // Create & save kit
        let kit = BrandKit(
            slug: "studio-alpha",
            name: "Studio Alpha",
            primaryColor: "#1D4ED8",
            secondaryColor: "#0B1120",
            accentColor: "#F59E0B",
            textColor: "#FFFFFF",
            cropMode: "blur_pad",
            musicGainDB: -16.5,
            datedRules: [
                BrandKitRule(date: "2026-12-04", rule: "Keep hooks under 8 words.", source: "review")
            ]
        )
        let saved = try store.saveKit(kit)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.fileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.previewHTMLURL.path))

        // Preview HTML contains palette, font, hook card, karaoke caption, safe zones & dated rule
        let html = try String(contentsOf: saved.previewHTMLURL, encoding: .utf8)
        XCTAssertTrue(html.contains("Studio Alpha"))
        XCTAssertTrue(html.contains("#1D4ED8"))
        XCTAssertTrue(html.contains("#F59E0B"))
        XCTAssertTrue(html.contains("9:16 Safe-Zone Guide"))
        XCTAssertTrue(html.contains("BOTTOM PLATFORM UI (26%)"))
        XCTAssertTrue(html.contains("TOP EXCLUSION (14%)"))
        XCTAssertTrue(html.contains("Keep hooks under 8 words."))

        // Append dated rule and reload
        let withRule = try store.addDatedRule(
            rule: "Avoid placing callouts over bottom 26%.",
            source: "qa",
            date: "2026-12-04",
            to: "studio-alpha"
        )
        XCTAssertEqual(withRule.datedRules.count, 2)
        XCTAssertEqual(store.loadKit(idOrSlug: "studio-alpha")?.datedRules.count, 2)

        // Export & import into a second isolated BrandKitStore
        let exportFolder = root.appendingPathComponent("SharedDrive", isDirectory: true)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        let exportedFile = try store.exportKit(withRule, to: exportFolder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportedFile.path))

        let store2 = BrandKitStore(directory: root.appendingPathComponent("BrandKits2", isDirectory: true))
        let imported = try store2.importKit(from: exportedFile)
        XCTAssertEqual(imported.slug, "studio-alpha")
        XCTAssertEqual(imported.cropMode, "blur_pad")
        XCTAssertEqual(imported.datedRules.count, 2)
    }

    func testNoBrandNoEditSafeguardBlocksWhenMissingAndAllowsExplicitDefault() throws {
        let root = try makeTempDir("brand-safeguard")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BrandKitStore(directory: root.appendingPathComponent("BrandKits", isDirectory: true))

        // Must refuse when no Brand Kit is assigned
        do {
            _ = try store.requireBrandKit(idOrSlug: nil, allowDefaultBrand: false)
            XCTFail("Expected missingBrandKit safeguard error")
        } catch BrandKitError.missingBrandKit(let payload) {
            XCTAssertEqual(payload.code, "missing_brand_kit")
            XCTAssertGreaterThanOrEqual(payload.recommendedQuestions.count, 4)
            XCTAssertEqual(payload.availableKitSlugs, [])
        }

        // Must refuse unknown kit ID even if store has kits
        let starter = store.ensureStarterKit()
        XCTAssertEqual(starter.slug, "catch-creator")
        do {
            _ = try store.requireBrandKit(idOrSlug: "nonexistent-brand", allowDefaultBrand: false)
            XCTFail("Expected missingBrandKit for unknown slug")
        } catch BrandKitError.missingBrandKit(let payload) {
            XCTAssertEqual(payload.availableKitSlugs, ["catch-creator"])
        }

        // Explicitly opting into default succeeds
        let fallback = try store.requireBrandKit(idOrSlug: nil, allowDefaultBrand: true)
        XCTAssertEqual(fallback.slug, "catch-creator")
    }

    func testBackwardsCompatibleDecodingForEditModelsWithoutBrandKitOrCropMode() throws {
        let legacyFramingJSON = """
        {
          "background": { "type": "solid", "value": "#0F172A" },
          "padding": 40,
          "cornerRadius": 20,
          "shadow": true,
          "aspectRatio": "16:9",
          "defaultLayout": "screen_only"
        }
        """
        let framing = try JSONDecoder().decode(CatchFramingConfig.self, from: Data(legacyFramingJSON.utf8))
        XCTAssertNil(framing.cropMode)
        XCTAssertEqual(framing.aspectRatio, "16:9")
    }

    @MainActor
    func testMainMenuContainsImportVideoEpisodeCommandI() {
        let menu = CatchAppRunner.shared.buildMainMenu()
        let fileMenu = menu.item(withTitle: "File")?.submenu
        let importItem = fileMenu?.item(withTitle: "Import Video / Episode…")
        XCTAssertNotNil(importItem)
        XCTAssertEqual(importItem?.keyEquivalent, "i")
    }

    // MARK: - Milestone B: Moment Scorer, Waveform Snapper, 9:16 Composition & Deliverables Export

    private final class MockClipRuntime: VideoEditingRuntime, @unchecked Sendable {
        let runtimeKind: VideoEditingRuntimeKind = .localMac
        let base = LocalMacVideoEditingRuntime()
        let fakeHF: String
        let fakeQADir: String
        let fakeNode: String

        init(fakeHF: String, fakeQADir: String, fakeNode: String) {
            self.fakeHF = fakeHF
            self.fakeQADir = fakeQADir
            self.fakeNode = fakeNode
        }

        func diagnose() -> VideoEditingDoctorReport { base.diagnose() }
        func subprocessEnvironment() -> [String: String] { base.subprocessEnvironment() }

        func resolve(_ tool: VideoEditingToolID) -> ResolvedRuntimeTool {
            switch tool {
            case .hyperframes:
                return ResolvedRuntimeTool(toolID: .hyperframes, path: fakeHF, source: .settingsOverride, isAvailable: true)
            case .videoQA:
                return ResolvedRuntimeTool(toolID: .videoQA, path: fakeQADir, source: .settingsOverride, isAvailable: true)
            case .node:
                return ResolvedRuntimeTool(toolID: .node, path: fakeNode, source: .settingsOverride, version: "22.0.0", isAvailable: true)
            default:
                return base.resolve(tool)
            }
        }
    }

    private struct MockClipExecutor: EditCommandExecutor {
        let fakeHF: String
        let fakeQADir: String
        let fixtureMP4: URL
        let failClipIDs: Set<String>

        func execute(
            executable: String,
            arguments: [String],
            workingDirectory: URL?,
            environment: [String: String],
            timeoutSeconds: TimeInterval
        ) -> RuntimeProbeOutput? {
            if executable == fakeHF {
                if let outIdx = arguments.firstIndex(of: "--output"), outIdx + 1 < arguments.count {
                    let dst = URL(fileURLWithPath: arguments[outIdx + 1])
                    try? FileManager.default.removeItem(at: dst)
                    try? FileManager.default.copyItem(at: fixtureMP4, to: dst)
                    return RuntimeProbeOutput(exitCode: 0, stdout: "ok")
                }
                return RuntimeProbeOutput(exitCode: 1, stdout: "", stderr: "missing --output")
            }
            if executable.hasPrefix(fakeQADir) || arguments.contains(where: { $0.contains("qa-video.ts") }) {
                if let outIdx = arguments.firstIndex(of: "--out"), outIdx + 1 < arguments.count {
                    let outDir = URL(fileURLWithPath: arguments[outIdx + 1], isDirectory: true)
                    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                    let shouldFail = failClipIDs.contains { outDir.path.contains("/\($0)/") }
                    let verdict = shouldFail ? "FAIL" : "PASS"
                    let reportObj: [String: Any] = [
                        "verdict": verdict,
                        "layers": ["technical": ["status": shouldFail ? "fail" : "pass"]],
                        "issues": shouldFail ? [["severity": "critical", "message": "Clipped audio seam"]] : []
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: reportObj, options: [.prettyPrinted]) {
                        try? data.write(to: outDir.appendingPathComponent("qa-report.json"))
                        try? "# QA: \(verdict)\n".write(to: outDir.appendingPathComponent("qa-report.md"), atomically: true, encoding: .utf8)
                        return RuntimeProbeOutput(exitCode: shouldFail ? 2 : 0, stdout: String(decoding: data, as: UTF8.self))
                    }
                }
                return RuntimeProbeOutput(exitCode: 2, stdout: "", stderr: "missing --out")
            }
            return ProcessEditCommandExecutor().execute(
                executable: executable,
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment,
                timeoutSeconds: timeoutSeconds
            )
        }
    }

    private func makeSyntheticTranscriptWords(segments: [(start: Double, text: String, wordDur: Double)]) -> [TranscriptWord] {
        var words: [TranscriptWord] = []
        for seg in segments {
            var cursor = seg.start
            let parts = seg.text.split { $0.isWhitespace || $0.isNewline }.map(String.init)
            for p in parts {
                words.append(TranscriptWord(text: p, start: (cursor * 1000).rounded() / 1000, end: ((cursor + seg.wordDur) * 1000).rounded() / 1000))
                cursor += seg.wordDur + 0.05
            }
        }
        return words
    }

    func testLocalMomentScorerProducesRankedNonOverlappingCandidates() async throws {
        let root = try makeTempDir("moment-scorer")
        defer { try? FileManager.default.removeItem(at: root) }

        let episodeURL = root.appendingPathComponent("PodcastEp10.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 2.0)

        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: episodeURL)
        let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
        var mutableState = state
        mutableState.sourceDuration = 160.0
        try engine.saveState(mutableState, in: projectDir)

        // Build 3 distinct 28-35s spoken segments across a 160s episode
        let seg1Text = "Why do 90 percent of creators burn out editing podcasts every week? Most people spend six hours manually hunting for hooks instead of letting local transcripts score the sharpest moments. When you automate the first pass, you ship three times faster and keep full creative control."
        let seg2Text = "Here is the biggest mistake teams make with vertical video crops. They slap black bars on widescreen footage and wonder why retention drops after two seconds. Switching between zoom to speaker and blur pad immediately lifts watch time across every channel."
        let seg3Text = "Actually the secret to clean podcast cuts is never trusting raw transcript timestamps alone. Always pad each boundary and snap to the audio waveform silence gap so no consonant is ever clipped at the start or end of a short."

        let words = makeSyntheticTranscriptWords(segments: [
            (start: 2.0, text: seg1Text, wordDur: 0.55),
            (start: 56.0, text: seg2Text, wordDur: 0.55),
            (start: 112.0, text: seg3Text, wordDur: 0.55)
        ])
        let doc = CatchTranscriptDocument(engine: "synthetic", language: "en", sourceAudioPath: episodeURL.path, words: words)
        try JSONEncoder().encode(doc).write(to: CatchEditEngine.sourceTranscriptURL(in: projectDir))

        let pipeline = ClipPipelineEngine(editEngine: engine)
        let plan = try pipeline.scoreMoments(projectDir: projectDir, targetCount: 3, minDuration: 20.0, maxDuration: 65.0)

        XCTAssertEqual(plan.clips.count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ClipPipelineEngine.clipsPlanURL(in: projectDir).path))

        // Verify chronological ordering, duration bounds, non-overlap, and hook scoring
        for i in 0..<plan.clips.count {
            let clip = plan.clips[i]
            XCTAssertGreaterThanOrEqual(clip.rawEnd - clip.rawStart, 20.0)
            XCTAssertLessThanOrEqual(clip.rawEnd - clip.rawStart, 65.0)
            XCTAssertGreaterThan(clip.score, 40.0)
            XCTAssertFalse(clip.hookText.isEmpty)
            if i > 0 {
                XCTAssertGreaterThanOrEqual(clip.rawStart, plan.clips[i - 1].rawEnd - 1.0)
            }
        }
    }

    func testWaveformBoundarySnapperSnapsToSilenceAndFlagsTightBoundaries() throws {
        let runtime = LocalMacVideoEditingRuntime()
        guard runtime.resolve(.ffmpeg).isAvailable, let ffmpegPath = runtime.resolve(.ffmpeg).path else {
            throw XCTSkip("ffmpeg required for waveform silence snapping test")
        }

        let root = try makeTempDir("waveform-snap")
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = ProcessEditCommandExecutor()

        // 1. Audio with clear silence gaps: [0..1.0s silence], [1.0..4.0s tone], [4.0..5.0s silence]
        let gappedWav = root.appendingPathComponent("gapped.wav")
        let p1 = exec.execute(
            executable: ffmpegPath,
            arguments: [
                "-y",
                "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=1.0",
                "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=3.0",
                "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=1.0",
                "-filter_complex", "[0:a][1:a][2:a]concat=n=3:v=0:a=1[outa]",
                "-map", "[outa]", "-c:a", "pcm_s16le", gappedWav.path
            ],
            workingDirectory: nil,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 20
        )
        XCTAssertEqual(p1?.exitCode, 0)

        let pipeline = ClipPipelineEngine(runtime: runtime, executor: exec)
        let cleanSnap = pipeline.snapClipBoundaries(
            sourceURL: gappedWav,
            rawStart: 1.0,
            rawEnd: 4.0,
            sourceDuration: 5.0,
            paddingMs: 120.0,
            searchWindowMs: 200.0
        )
        XCTAssertFalse(cleanSnap.tightBoundaryWarning)
        XCTAssertNil(cleanSnap.note)
        XCTAssertLessThanOrEqual(cleanSnap.snappedStart, 1.0)
        XCTAssertGreaterThanOrEqual(cleanSnap.snappedEnd, 4.0)

        // 2. Continuous uninterrupted tone with zero silence -> must flag tightBoundaryWarning
        let continuousWav = root.appendingPathComponent("continuous.wav")
        let p2 = exec.execute(
            executable: ffmpegPath,
            arguments: [
                "-y", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=5.0",
                "-c:a", "pcm_s16le", continuousWav.path
            ],
            workingDirectory: nil,
            environment: runtime.subprocessEnvironment(),
            timeoutSeconds: 20
        )
        XCTAssertEqual(p2?.exitCode, 0)

        let tightSnap = pipeline.snapClipBoundaries(
            sourceURL: continuousWav,
            rawStart: 1.2,
            rawEnd: 3.8,
            sourceDuration: 5.0,
            paddingMs: 120.0,
            searchWindowMs: 200.0
        )
        XCTAssertTrue(tightSnap.tightBoundaryWarning)
        XCTAssertEqual(tightSnap.note, "tight — check audio")
    }

    func test9x16CompositionSupportsBlurPadAndZoomToSpeakerAndLogo() async throws {
        let root = try makeTempDir("comp-9x16")
        defer { try? FileManager.default.removeItem(at: root) }

        let episodeURL = root.appendingPathComponent("Talk.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 2.0)

        // Create a dummy PNG logo file
        let logoURL = root.appendingPathComponent("logo.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: logoURL)

        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: episodeURL)
        let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)

        var kit = BrandKit.catchCreatorDefault()
        kit.logoPath = logoURL.path
        kit.cropMode = "blur_pad"

        _ = try engine.applyBrandKit(kit, projectDir: projectDir, aspectRatio: "9:16", cropMode: "blur_pad")
        let blurHTML = try String(contentsOf: CatchEditEngine.compositionDirURL(in: projectDir).appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(blurHTML.contains("data-width=\"1080\""))
        XCTAssertTrue(blurHTML.contains("data-height=\"1920\""))
        XCTAssertTrue(blurHTML.contains("data-crop-mode=\"blur_pad\""))
        XCTAssertTrue(blurHTML.contains("id=\"stream-backdrop\""))
        XCTAssertTrue(blurHTML.contains("id=\"brand-logo\""))
        XCTAssertTrue(blurHTML.contains("wd.text || wd.word"))

        _ = try engine.applyBrandKit(kit, projectDir: projectDir, aspectRatio: "9:16", cropMode: "zoom_to_speaker")
        let zoomHTML = try String(contentsOf: CatchEditEngine.compositionDirURL(in: projectDir).appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(zoomHTML.contains("data-crop-mode=\"zoom_to_speaker\""))
        XCTAssertFalse(zoomHTML.contains("id=\"stream-backdrop\""))
    }

    func testBatchRenderBlocksQAFailAndExportsDeliverablesWithPremiereTimecodes() async throws {
        let root = try makeTempDir("batch-deliverables")
        defer { try? FileManager.default.removeItem(at: root) }

        let episodeURL = root.appendingPathComponent("Episode-42.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 4.0)
        let fixtureRenderURL = root.appendingPathComponent("rendered-fixture.mp4")
        try await writeSyntheticMP4(to: fixtureRenderURL, width: 360, height: 640, durationSeconds: 1.5)

        let fakeHF = root.appendingPathComponent("fake-hf").path
        let fakeQADir = root.appendingPathComponent("fake-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeQADir, withIntermediateDirectories: true)
        let runtime = MockClipRuntime(fakeHF: fakeHF, fakeQADir: fakeQADir.path, fakeNode: "/usr/bin/true")
        let executor = MockClipExecutor(
            fakeHF: fakeHF,
            fakeQADir: fakeQADir.path,
            fixtureMP4: fixtureRenderURL,
            failClipIDs: ["clip-02"]
        )
        let brandStore = BrandKitStore(directory: root.appendingPathComponent("BrandKits", isDirectory: true))
        let editEngine = CatchEditEngine(runtime: runtime, executor: executor)
        let pipeline = ClipPipelineEngine(runtime: runtime, executor: executor, editEngine: editEngine, brandKitStore: brandStore)

        let (state, _) = try editEngine.initEditProject(takeURL: episodeURL, fps: 30.0)
        let projectDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)

        let words = makeSyntheticTranscriptWords(segments: [
            (start: 0.2, text: "First clip hook with clear audio.", wordDur: 0.2),
            (start: 2.1, text: "Second clip that fails QA verification.", wordDur: 0.2)
        ])
        try JSONEncoder().encode(CatchTranscriptDocument(engine: "test", sourceAudioPath: episodeURL.path, words: words))
            .write(to: CatchEditEngine.sourceTranscriptURL(in: projectDir))

        let plan = EpisodeClipPlan(
            episodePath: episodeURL.path,
            brandKitID: nil,
            sourceFPS: 30.0,
            clips: [
                ClipCandidate(id: "clip-01", title: "Clean Opener", hookText: "First clip hook", rawStart: 0.2, rawEnd: 1.6, snappedStart: 0.1, snappedEnd: 1.7, score: 88.0, approved: true, cropMode: "zoom_to_speaker"),
                ClipCandidate(id: "clip-02", title: "Failed Audio", hookText: "Second clip hook", rawStart: 2.1, rawEnd: 3.5, snappedStart: 2.0, snappedEnd: 3.6, score: 75.0, approved: true, cropMode: "blur_pad")
            ]
        )
        try pipeline.saveClipPlan(plan, in: projectDir)

        // 1. No Brand, No Edit safeguard must refuse without a Brand Kit
        XCTAssertThrowsError(try pipeline.renderApprovedClips(projectDir: projectDir, brandKitID: nil, allowDefaultBrand: false)) { err in
            guard case BrandKitError.missingBrandKit(let payload) = err else {
                XCTFail("Expected BrandKitError.missingBrandKit, got \(err)")
                return
            }
            XCTAssertEqual(payload.code, "missing_brand_kit")
        }

        // 2. Save a Brand Kit and render batch
        let savedKit = try brandStore.saveKit(BrandKit.catchCreatorDefault()).kit
        let summary = try pipeline.renderApprovedClips(
            projectDir: projectDir,
            brandKitID: savedKit.slug,
            quality: "draft",
            includeHorizontal: false
        )
        XCTAssertEqual(summary.renderedCount, 2)
        XCTAssertEqual(summary.passedCount, 1)
        XCTAssertEqual(summary.blockedByQACount, 1)
        XCTAssertFalse(summary.outcomes[0].blockedByQA)
        XCTAssertTrue(summary.outcomes[1].blockedByQA)

        // 3. Export deliverables: clip-02 must be skipped, clip-01 exported with SRT/VTT/Premiere list/ledger
        let exportDir = root.appendingPathComponent("Deliverables", isDirectory: true)
        let bundle = try pipeline.exportClipDeliverables(projectDir: projectDir, destinationDir: exportDir)
        XCTAssertEqual(bundle.exportedClipCount, 1)
        XCTAssertEqual(bundle.skippedBlockedCount, 1)
        XCTAssertEqual(bundle.exportedMP4Paths.count, 1)
        XCTAssertEqual(bundle.exportedSRTPaths.count, 1)
        XCTAssertEqual(bundle.exportedVTTPaths.count, 1)

        let srtText = try String(contentsOfFile: bundle.exportedSRTPaths[0], encoding: .utf8)
        let vttText = try String(contentsOfFile: bundle.exportedVTTPaths[0], encoding: .utf8)
        XCTAssertTrue(srtText.contains("00:00:00,"))
        XCTAssertTrue(vttText.hasPrefix("WEBVTT"))

        let csvText = try String(contentsOfFile: bundle.premiereCSVPath, encoding: .utf8)
        let mdText = try String(contentsOfFile: bundle.premiereMarkdownPath, encoding: .utf8)
        XCTAssertTrue(csvText.contains("clip-01"))
        XCTAssertFalse(csvText.contains("clip-02"))
        XCTAssertTrue(csvText.contains("00:00:00:03"))
        XCTAssertTrue(mdText.contains("| `clip-01` |"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.revisionLedgerPath))
    }

    func testPremiereTimecodeAndSRTVTTFormattingAccuracy() {
        XCTAssertEqual(ClipPipelineEngine.formatPremiereTimecode(0.0, fps: 30.0), "00:00:00:00")
        XCTAssertEqual(ClipPipelineEngine.formatPremiereTimecode(65.5, fps: 30.0), "00:01:05:15")
        XCTAssertEqual(ClipPipelineEngine.formatPremiereTimecode(3661.25, fps: 24.0), "01:01:01:06")

        let words = [
            TranscriptWord(text: "Hello", start: 0.0, end: 0.4),
            TranscriptWord(text: "podcast", start: 0.45, end: 0.9),
            TranscriptWord(text: "world", start: 0.95, end: 1.4)
        ]
        let srt = ClipPipelineEngine.formatSRT(words: words, maxWordsPerLine: 2)
        XCTAssertTrue(srt.contains("1\n00:00:00,000 --> 00:00:00,900\nHello podcast"))
        XCTAssertTrue(srt.contains("2\n00:00:00,950 --> 00:00:01,400\nworld"))

        let vtt = ClipPipelineEngine.formatVTT(words: words, maxWordsPerLine: 3)
        XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\n"))
        XCTAssertTrue(vtt.contains("00:00:00.000 --> 00:00:01.400\nHello podcast world"))
    }
}
