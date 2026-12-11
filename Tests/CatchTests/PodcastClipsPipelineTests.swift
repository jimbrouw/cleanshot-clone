import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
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
        let plan = try pipeline.scoreMoments(projectDir: projectDir, targetCount: 3, minDuration: 20.0, maxDuration: 65.0, skipBrief: true)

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

    // MARK: - Milestone C: MCP Contract Tests (7 New Tools, Security Boundary & Safeguard)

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

    @MainActor
    func testAllSevenPodcastClipsMCPToolsAndSecurityBoundary() async throws {
        let root = try makeTempDir("mcp-podcast-clips")
        defer { try? FileManager.default.removeItem(at: root) }

        let episodeURL = root.appendingPathComponent("Podcast-Episode.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 640, height: 360, durationSeconds: 4.0)
        let rawEpisodeBefore = try Data(contentsOf: episodeURL)

        let renderedFixture = root.appendingPathComponent("rendered-9x16.mp4")
        try await writeSyntheticMP4(to: renderedFixture, width: 360, height: 640, durationSeconds: 1.5)

        let srtURL = root.appendingPathComponent("Podcast-Episode.srt")
        let srt = """
        1
        00:00:00,200 --> 00:00:01,800
        Why do 90 percent of podcast editors waste four hours on manual clips?

        2
        00:00:02,100 --> 00:00:03,800
        Here is the secret local workflow that cuts every short with waveform precision.
        """
        try srt.write(to: srtURL, atomically: true, encoding: .utf8)

        let fakeHF = root.appendingPathComponent("fake-hf").path
        let fakeQADir = root.appendingPathComponent("fake-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeQADir, withIntermediateDirectories: true)

        let runtime = MockClipRuntime(fakeHF: fakeHF, fakeQADir: fakeQADir.path, fakeNode: "/usr/bin/true")
        let executor = MockClipExecutor(fakeHF: fakeHF, fakeQADir: fakeQADir.path, fixtureMP4: renderedFixture, failClipIDs: [])
        let history = HistoryStore(rootDirectory: root.appendingPathComponent("History", isDirectory: true))
        let brandStore = BrandKitStore(directory: root.appendingPathComponent("BrandKits", isDirectory: true))
        let editEngine = CatchEditEngine(runtime: runtime, executor: executor)
        let clipPipeline = ClipPipelineEngine(runtime: runtime, executor: executor, editEngine: editEngine, brandKitStore: brandStore)

        let bridge = LocalStudioBridge.shared
        let prevHistory = bridge.historyStore
        let prevEngine = bridge.editEngine
        let prevBrandStore = bridge.brandKitStore
        let prevClipOverride = bridge.clipPipelineEngineOverride
        defer {
            bridge.disable()
            bridge.historyStore = prevHistory
            bridge.editEngine = prevEngine
            bridge.brandKitStore = prevBrandStore
            bridge.clipPipelineEngineOverride = prevClipOverride
        }

        bridge.historyStore = history
        bridge.editEngine = editEngine
        bridge.brandKitStore = brandStore
        bridge.clipPipelineEngineOverride = clipPipeline
        bridge.enable()
        XCTAssertTrue(bridge.enabled)

        // 1. Verify tools/list without CATCH_CAPTURE_KEY exposes all 7 new tools and hides capture tools
        let listReplies = try await sendMCPRequests([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]
        ], captureKey: nil)
        let listResult = try XCTUnwrap(listReplies.first?["result"] as? [String: Any])
        let tools = try XCTUnwrap(listResult["tools"] as? [[String: Any]])
        let toolNames = Set(tools.compactMap { $0["name"] as? String })

        let expectedNewTools: Set<String> = [
            "import_media",
            "list_brand_kits",
            "save_brand_kit",
            "score_episode_moments",
            "update_clip_plan",
            "render_clip_batch",
            "export_clip_deliverables"
        ]
        XCTAssertTrue(expectedNewTools.isSubset(of: toolNames), "Missing tools: \(expectedNewTools.subtracting(toolNames))")
        XCTAssertFalse(toolNames.contains("start"), "Capture tools must remain hidden without CATCH_CAPTURE_KEY")
        XCTAssertFalse(toolNames.contains("screenshot"), "Capture tools must remain hidden without CATCH_CAPTURE_KEY")

        // 2. End-to-end MCP call sequence (no CATCH_CAPTURE_KEY required)
        let exportDir = root.appendingPathComponent("MCPExport", isDirectory: true)
        let replies = try await sendMCPRequests([
            // Path traversal denial on import_media
            ["jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": [
                "name": "import_media",
                "arguments": ["media_path": root.path + "/../evil.mp4"]
            ]],
            // Real non-destructive import_media + transcript
            ["jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": [
                "name": "import_media",
                "arguments": [
                    "media_path": episodeURL.path,
                    "title": "MCP Podcast Episode",
                    "transcript_path": srtURL.path
                ]
            ]],
            // list_brand_kits (initially empty)
            ["jsonrpc": "2.0", "id": 12, "method": "tools/call", "params": [
                "name": "list_brand_kits",
                "arguments": [:]
            ]],
            // score_episode_moments (skip_brief: true for Step 1 regression path)
            ["jsonrpc": "2.0", "id": 13, "method": "tools/call", "params": [
                "name": "score_episode_moments",
                "arguments": [
                    "take_path": episodeURL.path,
                    "target_count": 2,
                    "min_duration": 3.0,
                    "max_duration": 10.0,
                    "skip_brief": true
                ]
            ]],
            // render_clip_batch without a Brand Kit -> must fail with missing_brand_kit safeguard
            ["jsonrpc": "2.0", "id": 14, "method": "tools/call", "params": [
                "name": "render_clip_batch",
                "arguments": [
                    "take_path": episodeURL.path,
                    "quality": "draft"
                ]
            ]],
            // save_brand_kit
            ["jsonrpc": "2.0", "id": 15, "method": "tools/call", "params": [
                "name": "save_brand_kit",
                "arguments": [
                    "name": "Podcast Brand Alpha",
                    "slug": "podcast-alpha",
                    "primary_color": "#0D44E8",
                    "accent_color": "#FACC15",
                    "crop_mode": "blur_pad",
                    "append_rule": "Keep captions above bottom 26% safe zone."
                ]
            ]],
            // update_clip_plan (assign Brand Kit + toggle crop_mode)
            ["jsonrpc": "2.0", "id": 16, "method": "tools/call", "params": [
                "name": "update_clip_plan",
                "arguments": [
                    "take_path": episodeURL.path,
                    "brand_kit_id": "podcast-alpha",
                    "clips": [
                        ["id": "clip-01", "approved": true, "crop_mode": "zoom_to_speaker"]
                    ]
                ]
            ]],
            // render_clip_batch with Brand Kit -> succeeds
            ["jsonrpc": "2.0", "id": 17, "method": "tools/call", "params": [
                "name": "render_clip_batch",
                "arguments": [
                    "take_path": episodeURL.path,
                    "brand_kit_id": "podcast-alpha",
                    "quality": "draft"
                ]
            ]],
            // Path traversal denial on export_clip_deliverables
            ["jsonrpc": "2.0", "id": 18, "method": "tools/call", "params": [
                "name": "export_clip_deliverables",
                "arguments": [
                    "take_path": episodeURL.path,
                    "destination_dir": root.path + "/../escape-export"
                ]
            ]],
            // Valid export_clip_deliverables
            ["jsonrpc": "2.0", "id": 19, "method": "tools/call", "params": [
                "name": "export_clip_deliverables",
                "arguments": [
                    "take_path": episodeURL.path,
                    "destination_dir": exportDir.path
                ]
            ]]
        ], captureKey: nil)

        XCTAssertEqual(replies.count, 10)

        let (r10, err10) = try parseToolPayload(replies[0])
        XCTAssertTrue(err10, "Traversal on import_media must fail: \(r10)")

        let (r11, err11) = try parseToolPayload(replies[1])
        XCTAssertFalse(err11, "import_media failed: \(r11)")
        XCTAssertEqual(r11["ok"] as? Bool, true)
        XCTAssertGreaterThan(r11["attached_transcript_word_count"] as? Int ?? 0, 10)

        let (r12, err12) = try parseToolPayload(replies[2])
        XCTAssertFalse(err12)
        XCTAssertEqual(r12["count"] as? Int, 0)

        let (r13, err13) = try parseToolPayload(replies[3])
        XCTAssertFalse(err13, "score_episode_moments failed: \(r13)")
        XCTAssertGreaterThanOrEqual(r13["clips_count"] as? Int ?? 0, 1)

        // Safeguard check
        let (r14, err14) = try parseToolPayload(replies[4])
        XCTAssertTrue(err14, "render_clip_batch without Brand Kit must be rejected")
        XCTAssertEqual(r14["code"] as? String, "missing_brand_kit")
        XCTAssertNotNil(r14["recommendedQuestions"] as? [[String: Any]])

        let (r15, err15) = try parseToolPayload(replies[5])
        XCTAssertFalse(err15, "save_brand_kit failed: \(r15)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: (r15["preview_html_path"] as? String) ?? ""))

        let (r16, err16) = try parseToolPayload(replies[6])
        XCTAssertFalse(err16, "update_clip_plan failed: \(r16)")
        XCTAssertGreaterThanOrEqual(r16["approved_count"] as? Int ?? 0, 1)

        let (r17, err17) = try parseToolPayload(replies[7])
        XCTAssertFalse(err17, "render_clip_batch failed: \(r17)")
        let summaryDict = try XCTUnwrap(r17["summary"] as? [String: Any])
        XCTAssertGreaterThanOrEqual(summaryDict["passedCount"] as? Int ?? 0, 1)

        let (_, err18) = try parseToolPayload(replies[8])
        XCTAssertTrue(err18, "Path traversal on export_clip_deliverables must fail")

        let (r19, err19) = try parseToolPayload(replies[9])
        XCTAssertFalse(err19, "export_clip_deliverables failed: \(r19)")
        let deliv = try XCTUnwrap(r19["deliverables"] as? [String: Any])
        XCTAssertGreaterThanOrEqual(deliv["exportedClipCount"] as? Int ?? 0, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: (deliv["premiereCSVPath"] as? String) ?? ""))
        XCTAssertTrue(FileManager.default.fileExists(atPath: (deliv["premiereMarkdownPath"] as? String) ?? ""))

        // Verify source file byte-for-byte untouched
        XCTAssertEqual(try Data(contentsOf: episodeURL), rawEpisodeBefore)
    }

    // MARK: - Brand Folder Auto-Import Tests

    private func writeSolidPNG(to url: URL, r: UInt8, g: UInt8, b: UInt8, size: Int = 64) throws {
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = 255
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    func testBrandFolderImporterDetectsLogosFontsColorsStingsMusicAndSFX() async throws {
        let root = try makeTempDir("brand-folder-import")
        defer { try? FileManager.default.removeItem(at: root) }

        let brandFolder = root.appendingPathComponent("Acme Podcast Brand Assets", isDirectory: true)
        let logosDir = brandFolder.appendingPathComponent("Logos", isDirectory: true)
        let fontsDir = brandFolder.appendingPathComponent("Fonts", isDirectory: true)
        let stingsDir = brandFolder.appendingPathComponent("Stings", isDirectory: true)
        let sfxDir = brandFolder.appendingPathComponent("SFX", isDirectory: true)
        let musicDir = brandFolder.appendingPathComponent("Music", isDirectory: true)
        for dir in [logosDir, fontsDir, stingsDir, sfxDir, musicDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // 1. Logo PNG + brand guidelines markdown with hex colors
        let logoURL = logosDir.appendingPathComponent("acme-logo-white.png")
        try writeSolidPNG(to: logoURL, r: 220, g: 38, b: 38) // Vibrant red

        let guideURL = brandFolder.appendingPathComponent("brand-guidelines.md")
        try """
        # Brand Palette
        Primary: #E11D48
        Accent: #22D3EE
        Dark Background: #090D16
        """.write(to: guideURL, atomically: true, encoding: .utf8)

        // 2. Custom font file stub (.woff2 falls back cleanly to filename stem)
        let fontURL = fontsDir.appendingPathComponent("SpaceGrotesk-Bold.woff2")
        try Data("woff2-stub".utf8).write(to: fontURL)

        // 3. Intro & Outro video stings
        let introURL = stingsDir.appendingPathComponent("show-intro-sting.mp4")
        let outroURL = stingsDir.appendingPathComponent("show-outro-endcard.mp4")
        try await writeSyntheticMP4(to: introURL, width: 320, height: 180, durationSeconds: 1.5)
        try await writeSyntheticMP4(to: outroURL, width: 320, height: 180, durationSeconds: 2.0)

        // 4. Music bed + SFX (generate real WAVs via ffmpeg if present, else verify filename classification)
        let musicURL = musicDir.appendingPathComponent("main-theme-music-bed.wav")
        let sfxURL = sfxDir.appendingPathComponent("whoosh-transition-sfx.wav")
        let runtime = LocalMacVideoEditingRuntime()
        if let ffmpeg = runtime.resolve(.ffmpeg).path, runtime.resolve(.ffmpeg).isAvailable {
            let exec = ProcessEditCommandExecutor()
            _ = exec.execute(executable: ffmpeg, arguments: ["-y", "-f", "lavfi", "-i", "sine=frequency=220:duration=20", "-c:a", "pcm_s16le", musicURL.path], workingDirectory: nil, environment: runtime.subprocessEnvironment(), timeoutSeconds: 15)
            _ = exec.execute(executable: ffmpeg, arguments: ["-y", "-f", "lavfi", "-i", "sine=frequency=880:duration=1", "-c:a", "pcm_s16le", sfxURL.path], workingDirectory: nil, environment: runtime.subprocessEnvironment(), timeoutSeconds: 15)
        } else {
            try Data("wav".utf8).write(to: musicURL)
            try Data("wav".utf8).write(to: sfxURL)
        }

        // Scan folder offline
        let scan = try BrandFolderImporter.scanFolder(at: brandFolder)
        XCTAssertEqual(scan.suggestedName, "Acme Podcast")
        XCTAssertEqual(scan.fonts.count, 1)
        XCTAssertEqual(scan.fonts.first?.familyName, "SpaceGrotesk")
        XCTAssertEqual(scan.logoCandidates.first?.fileName, "acme-logo-white.png")
        XCTAssertEqual(scan.introCandidates.first?.fileName, "show-intro-sting.mp4")
        XCTAssertEqual(scan.outroCandidates.first?.fileName, "show-outro-endcard.mp4")
        XCTAssertEqual(scan.musicBedCandidates.first?.fileName, "main-theme-music-bed.wav")
        XCTAssertEqual(scan.sfxFiles.first?.fileName, "whoosh-transition-sfx.wav")
        XCTAssertEqual(scan.sfxLibraryDir, sfxDir.standardizedFileURL.path)
        XCTAssertTrue(scan.extractedHexColors.contains("#E11D48"))
        XCTAssertTrue(scan.extractedHexColors.contains("#22D3EE"))

        // Save kit & verify Preview HTML embeds real logo + @font-face custom font
        let store = BrandKitStore(directory: root.appendingPathComponent("BrandKits", isDirectory: true))
        let saved = try store.saveKit(scan.suggestedKit)
        let previewHTML = try String(contentsOf: saved.previewHTMLURL, encoding: .utf8)
        XCTAssertTrue(previewHTML.contains("@font-face"))
        XCTAssertTrue(previewHTML.contains("SpaceGrotesk-Bold.woff2"))
        XCTAssertTrue(previewHTML.contains("class=\"header-logo\""))
        XCTAssertTrue(previewHTML.contains("show-intro-sting.mp4"))

        // Apply Brand Kit to a HyperFrames project and verify @font-face is staged into composition/index.html
        let episodeURL = root.appendingPathComponent("Episode.mp4")
        try await writeSyntheticMP4(to: episodeURL, width: 320, height: 180, durationSeconds: 2.0)
        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: episodeURL)
        let projDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
        _ = try engine.applyBrandKit(saved.kit, projectDir: projDir, aspectRatio: "9:16", cropMode: "blur_pad")

        let compHTML = try String(contentsOf: CatchEditEngine.compositionDirURL(in: projDir).appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(compHTML.contains("@font-face"))
        XCTAssertTrue(compHTML.contains("media/fonts/SpaceGrotesk-Bold.woff2"))
        XCTAssertTrue(compHTML.contains("id=\"brand-logo\""))
    }

    @MainActor
    func testImportBrandFolderMCPToolAndMainMenu() async throws {
        let menu = CatchAppRunner.shared.buildMainMenu()
        let fileMenu = menu.item(withTitle: "File")?.submenu
        XCTAssertNotNil(fileMenu?.item(withTitle: "Import Brand Folder…"))

        let root = try makeTempDir("mcp-brand-folder")
        defer { try? FileManager.default.removeItem(at: root) }
        let brandDir = root.appendingPathComponent("Creator Studio Brand", isDirectory: true)
        try FileManager.default.createDirectory(at: brandDir, withIntermediateDirectories: true)
        try "Primary #10B981 Accent #F59E0B".write(to: brandDir.appendingPathComponent("colors.txt"), atomically: true, encoding: .utf8)
        try writeSolidPNG(to: brandDir.appendingPathComponent("studio-logo.png"), r: 16, g: 185, b: 129)

        let brandStore = BrandKitStore(directory: root.appendingPathComponent("BrandKits", isDirectory: true))
        let bridge = LocalStudioBridge.shared
        let prevBrandStore = bridge.brandKitStore
        defer {
            bridge.disable()
            bridge.brandKitStore = prevBrandStore
        }
        bridge.brandKitStore = brandStore
        bridge.enable()

        let replies = try await sendMCPRequests([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": [
                "name": "import_brand_folder",
                "arguments": ["folder_path": root.path + "/../escape"]
            ]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
                "name": "import_brand_folder",
                "arguments": ["folder_path": brandDir.path, "save": true]
            ]]
        ], captureKey: nil)

        let (_, err1) = try parseToolPayload(replies[0])
        XCTAssertTrue(err1, "Path traversal on import_brand_folder must fail")

        let (r2, err2) = try parseToolPayload(replies[1])
        XCTAssertFalse(err2, "import_brand_folder failed: \(r2)")
        XCTAssertEqual(r2["ok"] as? Bool, true)
        XCTAssertEqual(r2["logo_candidates_count"] as? Int, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: (r2["preview_html_path"] as? String) ?? ""))
    }

    func testHyperFramesStudioProjectMetadataAndPreviewLifecycle() async throws {
        // 1. JSON parser unit check
        let sampleJSON = """
        {"schemaVersion":1,"operation":"start","ok":true,"result":{"state":"started","mode":"background","projectName":"demo","projectDir":"/tmp/demo","host":"127.0.0.1","port":3045,"pid":4242,"serverUrl":"http://127.0.0.1:3045","studioUrl":"http://127.0.0.1:3045/#project/demo","ready":true}}
        """
        let parsed = try XCTUnwrap(CatchEditEngine.parseHyperFramesPreviewStartJSON(
            sampleJSON,
            projectDirPath: "/tmp/demo.catch-edit",
            compositionDirPath: "/tmp/demo"
        ))
        XCTAssertEqual(parsed.port, 3045)
        XCTAssertEqual(parsed.pid, 4242)
        XCTAssertEqual(parsed.studioURL, "http://127.0.0.1:3045/#project/demo")

        // 2. Verify CatchEditEngine writes hyperframes.json + meta.json and can launch & stop local Studio
        let root = try makeTempDir("hf-studio-test")
        defer { try? FileManager.default.removeItem(at: root) }
        let mp4 = root.appendingPathComponent("StudioDemo.mp4")
        try await writeSyntheticMP4(to: mp4, width: 640, height: 360, durationSeconds: 2.0)

        let runtime = LocalMacVideoEditingRuntime()
        let engine = CatchEditEngine(runtime: runtime)
        let (state, _) = try engine.initEditProject(takeURL: mp4)
        let projDir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
        let compDir = CatchEditEngine.compositionDirURL(in: projDir)

        XCTAssertTrue(FileManager.default.fileExists(atPath: compDir.appendingPathComponent("hyperframes.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: compDir.appendingPathComponent("meta.json").path))

        // If local hyperframes binary is installed, verify real localhost Studio start + stop lifecycle
        let hf = runtime.resolve(.hyperframes)
        if hf.isAvailable && hf.source != .npxFallback {
            let session = try engine.launchHyperFramesStudio(projectDir: projDir)
            defer { engine.stopHyperFramesStudio(compositionDir: compDir) }
            XCTAssertTrue(session.serverURL.hasPrefix("http://127.0.0.1:"))
            XCTAssertGreaterThan(session.port, 0)
        }
    }
}

// MARK: - QA Audit 2026-12-11 Regressions (P1-2, P1-6, P2-5, P2-7)

extension PodcastClipsPipelineTests {
    /// whisper.cpp `-ojf` output for 22 s of digital silence: the `[BLANK_AUDIO]` marker split into tokens.
    private static func whisperSilenceJSON(extraSpeech: Bool = false) -> Data {
        var segments: [[String: Any]] = [[
            "text": " [BLANK_AUDIO]",
            "offsets": ["from": 0, "to": 10100],
            "tokens": [
                ["text": "[_BEG_]", "offsets": ["from": 0, "to": 0]],
                ["text": " [", "offsets": ["from": 0, "to": 900]],
                ["text": "BL", "offsets": ["from": 900, "to": 2500]],
                ["text": "ANK", "offsets": ["from": 2500, "to": 4100]],
                ["text": "_", "offsets": ["from": 4100, "to": 5600]],
                ["text": "AUD", "offsets": ["from": 5600, "to": 7300]],
                ["text": "IO", "offsets": ["from": 7300, "to": 8900]],
                ["text": "]", "offsets": ["from": 8900, "to": 10100]]
            ]
        ]]
        if extraSpeech {
            segments.append([
                "text": " Welcome back to the show (laughs) everyone.",
                "offsets": ["from": 10100, "to": 13000],
                "tokens": [
                    ["text": " Welcome", "offsets": ["from": 10100, "to": 10600]],
                    ["text": " back", "offsets": ["from": 10600, "to": 11000]],
                    ["text": " to", "offsets": ["from": 11000, "to": 11200]],
                    ["text": " the", "offsets": ["from": 11200, "to": 11400]],
                    ["text": " show", "offsets": ["from": 11400, "to": 11900]],
                    ["text": " (", "offsets": ["from": 11900, "to": 12000]],
                    ["text": "laughs", "offsets": ["from": 12000, "to": 12400]],
                    ["text": ")", "offsets": ["from": 12400, "to": 12500]],
                    ["text": " everyone", "offsets": ["from": 12500, "to": 12900]],
                    ["text": ".", "offsets": ["from": 12900, "to": 13000]]
                ]
            ])
        }
        return try! JSONSerialization.data(withJSONObject: ["transcription": segments])
    }

    func testSilentWhisperTranscriptYieldsNoCandidatesAndSpeechIsStillScored() async throws {
        // Parser: a silence-only whisper.cpp response produces no words at all.
        XCTAssertNil(CatchEditEngine.parseWhisperWords(from: Self.whisperSilenceJSON()))
        // Mixed: the marker (and the parenthesised annotation) are dropped, speech survives.
        let mixed = try XCTUnwrap(CatchEditEngine.parseWhisperWords(from: Self.whisperSilenceJSON(extraSpeech: true)))
        let text = mixed.map(\.text).joined(separator: " ")
        XCTAssertTrue(text.contains("Welcome"))
        XCTAssertTrue(text.contains("everyone"))
        XCTAssertFalse(text.contains("BL"))
        XCTAssertFalse(text.contains("laughs"))

        let root = try QAAuditFixtures.makeTempDir("silent-episode")
        defer { try? FileManager.default.removeItem(at: root) }
        let episode = root.appendingPathComponent("Silent Episode.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: episode, frameDuration: CMTime(value: 1, timescale: 30), frameCount: 30)
        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: episode)
        let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
        var s = state
        s.sourceDuration = 22.0
        try engine.saveState(s, in: dir)

        // A transcript saved by an older build still contains the split marker fragments.
        let fragments = ["[", "BL", "ANK", "_", "AUD", "IO", "]"].enumerated().map { idx, t in
            TranscriptWord(text: t, start: Double(idx) * 1.4, end: Double(idx) * 1.4 + 1.3)
        }
        try QAAuditFixtures.writeTranscript(words: fragments, source: episode, projectDir: dir)

        let pipeline = ClipPipelineEngine(editEngine: engine)
        XCTAssertThrowsError(try pipeline.scoreMoments(projectDir: dir, minDuration: 20, maxDuration: 65, skipBrief: true)) { error in
            guard case ClipPipelineError.noSpeechDetected(let message) = error else {
                return XCTFail("Expected noSpeechDetected, got \(error)")
            }
            XCTAssertTrue(message.contains("No speech"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ClipPipelineEngine.clipsPlanURL(in: dir).path),
                       "No plan (and so no approved clip / XML / render) may exist for silence")
    }

    func testVideoOnlyInputAsksForTranscriptWithoutStartingATranscriber() async throws {
        let root = try QAAuditFixtures.makeTempDir("video-only")
        defer { try? FileManager.default.removeItem(at: root) }
        let episode = root.appendingPathComponent("b-roll.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: episode, frameDuration: CMTime(value: 1, timescale: 30), frameCount: 60)

        let runtime = QAFakeRuntime()
        runtime.overrides[.hyperframes] = ResolvedRuntimeTool(toolID: .hyperframes, path: "/fake/hyperframes", source: .settingsOverride, isAvailable: true)
        runtime.overrides[.whisper] = ResolvedRuntimeTool(toolID: .whisper, path: "/fake/whisper-cli", source: .settingsOverride, isAvailable: true)
        let executor = QARecordingExecutor { _, _ in RuntimeProbeOutput(exitCode: 0, stdout: "") }
        let engine = CatchEditEngine(runtime: runtime, executor: executor)
        let (state, _) = try engine.initEditProject(takeURL: episode)
        let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
        let callsBefore = executor.calls.count

        XCTAssertThrowsError(try engine.transcribeTake(projectDir: dir, engine: "auto")) { error in
            guard case CatchEditError.noAudioTrack(let message) = error else {
                return XCTFail("Expected noAudioTrack, got \(error)")
            }
            XCTAssertTrue(message.contains("no audio track"))
            XCTAssertTrue(message.contains("Attach a transcript"))
            XCTAssertFalse(message.contains("whisper-cli"), "must not blame the toolchain")
        }
        let transcriberCalls = executor.calls.dropFirst(callsBefore).filter { $0.executable.hasPrefix("/fake/") }
        XCTAssertTrue(transcriberCalls.isEmpty, "no transcriber may be started for video-only input")

        // Attaching an SRT still enables scoring input.
        let srt = root.appendingPathComponent("b-roll.srt")
        try "1\n00:00:00,000 --> 00:00:01,500\nHello from the attached transcript\n".write(to: srt, atomically: true, encoding: .utf8)
        let attached = try engine.transcribeTake(projectDir: dir, engine: "auto", externalTranscriptPath: srt.path)
        XCTAssertFalse(attached.transcript.words.isEmpty)
    }

    func testScoringImportedEpisodeReferencesOriginalWithoutDuplicatingIt() async throws {
        let root = try QAAuditFixtures.makeTempDir("no-duplicate")
        defer { try? FileManager.default.removeItem(at: root) }
        let episode = root.appendingPathComponent("Episode 7.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: episode, frameDuration: CMTime(value: 1, timescale: 30), frameCount: 90)
        let hashBefore = try QAAuditFixtures.sha256(episode)
        let mtimeBefore = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: episode.path)[.modificationDate] as? Date)

        let engine = CatchEditEngine()
        let (state, _) = try engine.initEditProject(takeURL: episode)
        let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
        let words = makeSyntheticTranscriptWords(segments: [(start: 0.1, text: "A short scored line for the clip", wordDur: 0.3)])
        try QAAuditFixtures.writeTranscript(words: words, source: episode, projectDir: dir)
        _ = try engine.transcribeTake(projectDir: dir) // regenerates composition like the scoring path
        let pipeline = ClipPipelineEngine(editEngine: engine)
        try pipeline.saveClipPlan(EpisodeClipPlan(
            episodePath: episode.path,
            sourceFPS: state.fps,
            clips: [ClipCandidate(id: "clip-01", title: "T", hookText: "H", rawStart: 0.1, rawEnd: 2.0, snappedStart: 0.1, snappedEnd: 2.0, score: 70)]
        ), in: dir)
        let xml = root.appendingPathComponent("out.xml")
        try pipeline.exportTimelineXML(projectDir: dir, destination: xml)

        // No second regular file holding the source bytes anywhere in the sidecar.
        let sourceInode = try XCTUnwrap(QAAuditFixtures.inode(episode))
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) == (try? FileManager.default.attributesOfItem(atPath: episode.path)[.size] as? Int),
                  QAAuditFixtures.inode(url) != sourceInode else { continue }
            XCTAssertNotEqual(try QAAuditFixtures.sha256(url), hashBefore, "Duplicate of the source found at \(url.path)")
        }
        let xmlText = try String(contentsOf: xml, encoding: .utf8)
        XCTAssertTrue(xmlText.contains("Episode%207.mp4"), "XML must reference the original in place")
        XCTAssertEqual(try QAAuditFixtures.sha256(episode), hashBefore)
        let mtimeAfter = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: episode.path)[.modificationDate] as? Date)
        XCTAssertEqual(mtimeAfter, mtimeBefore)
    }

    @MainActor
    func testOutSeamAtEndOfSourceResetsBothPlayControlsAndReplays() async throws {
        let root = try QAAuditFixtures.makeTempDir("out-seam")
        defer { try? FileManager.default.removeItem(at: root) }
        let episode = root.appendingPathComponent("short.mp4")
        try await QAAuditFixtures.writeVideoOnlyMP4(to: episode, frameDuration: CMTime(value: 1, timescale: 30), frameCount: 75)
        let duration = AVURLAsset(url: episode).duration.seconds

        let clip = ClipCandidate(id: "clip-01", title: "End", hookText: "H", rawStart: 0.2, rawEnd: duration, snappedStart: 0.2, snappedEnd: duration, score: 60)
        // The stop point can never be past the playable end.
        let range = PodcastClipsSheetModel.boundaryAuditionRange(for: clip, checkOutBoundary: true, playableDuration: duration)
        XCTAssertLessThanOrEqual(range.end, duration)
        XCTAssertLessThan(range.start, range.end)

        let model = PodcastClipsSheetModel(primaryVideoURL: episode, editEngine: CatchEditEngine())
        model.plan = EpisodeClipPlan(episodePath: episode.path, clips: [clip])
        for _ in 0..<100 where model.auditionPlayer.currentItem?.status != .readyToPlay {
            try await Task.sleep(for: .milliseconds(20))
        }
        model.playBoundarySeam(for: clip, checkOutBoundary: true)
        XCTAssertTrue(model.isAuditionPlaying)
        for _ in 0..<250 where model.isAuditionPlaying {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isAuditionPlaying, "Both Clip Audition and candidate controls must return to Play at EOF")

        // The next click replays the clip from its start instead of sticking at EOF.
        model.toggleAuditionPlayPause()
        XCTAssertTrue(model.isAuditionPlaying)
        XCTAssertEqual(model.auditionPlayhead, clip.snappedStart, accuracy: 0.05)
        model.auditionPlayer.pause()
    }
}

// MARK: - Premiere Pro transcript JSON (start + duration, no end)

extension PodcastClipsPipelineTests {
    func testPremiereProTranscriptJSONWithStartAndDurationParses() throws {
        let json: [String: Any] = [
            "language": "en-us",
            "speakers": [["id": "s1", "name": "Unknown"]],
            "segments": [[
                "start": 0, "duration": 1.2, "language": "en-us", "speaker": "s1",
                "words": [
                    ["text": "Welcome", "start": 0, "duration": 0.365, "type": "word", "confidence": 1, "eos": false, "tags": []],
                    ["text": "to", "start": 0.365, "duration": 0.12, "type": "word", "confidence": 1, "eos": false, "tags": []],
                    ["text": "the", "start": 0.485, "duration": 0.08, "type": "word", "confidence": 1, "eos": false, "tags": []],
                    ["text": "show", "start": 0.565, "duration": 0.4, "type": "word", "confidence": 1, "eos": true, "tags": []]
                ]
            ]]
        ]
        let root = try QAAuditFixtures.makeTempDir("premiere-json")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Premiere Transcript.json")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let doc = try ExternalMediaImporter.parseTranscriptFile(at: url, durationSeconds: 10, sourceAudioPath: "/tmp/ep.mp4")
        XCTAssertEqual(doc.words.map(\.text), ["Welcome", "to", "the", "show"])
        XCTAssertEqual(doc.words[0].end, 0.365, accuracy: 1e-6)
        XCTAssertEqual(doc.words[3].start, 0.565, accuracy: 1e-6)
        XCTAssertEqual(doc.words[3].end, 0.965, accuracy: 1e-6)
    }
}
