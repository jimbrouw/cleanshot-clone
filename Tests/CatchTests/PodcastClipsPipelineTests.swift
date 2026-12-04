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
}
