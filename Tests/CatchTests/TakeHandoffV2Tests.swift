import AVFoundation
import CoreMedia
import CoreVideo
import XCTest
@testable import CatchCore

final class TakeHandoffV2Tests: XCTestCase {

    private func makeVideoSampleBuffer(width: Int, height: Int, pts: CMTime) throws -> CMSampleBuffer {
        let pixelBuffer = try XCTUnwrap(ScreenRecordingStudio.makeSolidPixelBuffer(width: width, height: height))
        var formatDesc: CMVideoFormatDescription?
        XCTAssertEqual(
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescriptionOut: &formatDesc
            ),
            noErr
        )
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        XCTAssertEqual(
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescription: try XCTUnwrap(formatDesc),
                sampleTiming: &timing,
                sampleBufferOut: &sample
            ),
            noErr
        )
        return try XCTUnwrap(sample)
    }

    private func makeAudioSampleBuffer(pts: CMTime, frameCount: Int = 1024, channels: UInt32 = 1) throws -> CMSampleBuffer {
        let bytesPerFrame = channels * 4
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        XCTAssertEqual(
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDesc
            ),
            noErr
        )
        let byteCount = max(Int(bytesPerFrame), frameCount * Int(bytesPerFrame))
        var blockBuffer: CMBlockBuffer?
        XCTAssertEqual(
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: 0,
                blockBufferOut: &blockBuffer
            ),
            noErr
        )
        if let blockBuffer {
            _ = CMBlockBufferFillDataBytes(with: 0, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount)
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        XCTAssertEqual(
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: blockBuffer,
                formatDescription: formatDesc,
                sampleCount: frameCount,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sample
            ),
            noErr
        )
        return try XCTUnwrap(sample)
    }

    private func writeSyntheticMP4(to url: URL, width: Int, height: Int, preferHEVC: Bool, withAudio: Bool) async throws {
        let writer = try XCTUnwrap(CameraTrackWriter(
            outputURL: url,
            width: width,
            height: height,
            frameRate: 30,
            includeMicrophoneAudio: withAudio,
            preferHEVC: preferHEVC
        ))
        let startPTS = CMTime(seconds: 10.0, preferredTimescale: 600)
        XCTAssertTrue(writer.startSession(at: startPTS))
        for i in 0..<15 {
            let pts = CMTimeAdd(startPTS, CMTime(value: CMTimeValue(i), timescale: 30))
            writer.appendVideo(try makeVideoSampleBuffer(width: width, height: height, pts: pts))
        }
        if withAudio {
            for i in 0..<20 {
                let pts = CMTimeAdd(startPTS, CMTime(value: CMTimeValue(i * 1024), timescale: 48_000))
                writer.appendAudio(try makeAudioSampleBuffer(pts: pts, frameCount: 1024, channels: 1))
            }
        }
        let result = await writer.finish()
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.url, url)
    }

    private func writeSyntheticWAV(to url: URL, channels: Int) async throws {
        let writer = try XCTUnwrap(AudioStemWriter(outputURL: url, channelCount: channels))
        let startPTS = CMTime(seconds: 10.0, preferredTimescale: 48_000)
        XCTAssertTrue(writer.startSession(at: startPTS))
        for i in 0..<15 {
            let pts = CMTimeAdd(startPTS, CMTime(value: CMTimeValue(i * 1024), timescale: 48_000))
            writer.append(try makeAudioSampleBuffer(pts: pts, frameCount: 1024, channels: UInt32(channels)))
        }
        let finished = await writer.finish()
        XCTAssertEqual(finished, url)
    }

    // MARK: - Tests

    func testMultiStreamOutputPlanCompositePreviewAndRichHandoffV2RoundTrip() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatchHandoffV2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = ScreenRecordingStudio.makeTakeOutputPlan(
            rootDirectory: root,
            baseName: "Take-Multi-01",
            captureMode: .fullscreen,
            cameraRecordingMode: .separateFullResFile,
            includeCamera: true,
            includeMicrophone: true,
            includeSystemAudio: true,
            exportAudioStems: true
        )
        let takeDir = try XCTUnwrap(plan.takeDirectoryURL)
        try FileManager.default.createDirectory(at: takeDir, withIntermediateDirectories: true)

        let screenURL = try XCTUnwrap(plan.screenVideoURL)
        let cameraURL = try XCTUnwrap(plan.cameraVideoURL)
        let compositeURL = try XCTUnwrap(plan.compositePreviewURL)
        let micURL = try XCTUnwrap(plan.microphoneStemURL)
        let sysURL = try XCTUnwrap(plan.systemAudioStemURL)

        XCTAssertEqual(compositeURL.lastPathComponent, "Take-Multi-01-composite.mp4")

        try await writeSyntheticMP4(to: screenURL, width: 640, height: 360, preferHEVC: false, withAudio: true)
        try await writeSyntheticMP4(to: cameraURL, width: 320, height: 240, preferHEVC: true, withAudio: true)
        try await writeSyntheticWAV(to: micURL, channels: 1)
        try await writeSyntheticWAV(to: sysURL, channels: 2)

        let rawScreenStampBefore = try TakeMediaStamp.from(url: screenURL, requireMP4: true)
        let rawCameraStampBefore = try TakeMediaStamp.from(url: cameraURL, requireMP4: true)

        // Non-destructive guard: composite builder must refuse overwriting raw source files
        do {
            _ = try await TakeCompositePreviewBuilder.buildCompositePreview(
                screenURL: screenURL,
                cameraURL: cameraURL,
                outputURL: screenURL
            )
            XCTFail("Expected composite builder to reject overwriting raw screen source")
        } catch let error as TakeCompositePreviewBuilder.CompositeError {
            XCTAssertEqual(error, .sameSourceAndDestination)
        }

        // Build playable composite preview alongside separate raw streams
        let builtComposite = try await TakeCompositePreviewBuilder.buildCompositePreview(
            screenURL: screenURL,
            cameraURL: cameraURL,
            outputURL: compositeURL,
            configuration: .init(
                cameraNormalizedRect: TakeRectMetadata(x: 0.04, y: 0.68, width: 0.24, height: 0.28),
                frameRate: 30
            )
        )
        XCTAssertEqual(builtComposite, compositeURL)
        let isCompositePlayable = await ScreenRecordingStudio.isPlayableVideo(at: compositeURL)
        XCTAssertTrue(isCompositePlayable)

        // Verify raw streams were completely untouched
        XCTAssertEqual(try TakeMediaStamp.from(url: screenURL, requireMP4: true), rawScreenStampBefore)
        XCTAssertEqual(try TakeMediaStamp.from(url: cameraURL, requireMP4: true), rawCameraStampBefore)

        // Write caption sidecars for the take
        let cues = [
            CaptionCue(start: 0.0, end: 1.2, text: "Welcome to Catch Studio"),
            CaptionCue(start: 1.3, end: 2.5, text: "Separate streams stay crisp")
        ]
        try TakeCaptions.save(cues, for: screenURL)
        let srtURL = screenURL.deletingPathExtension().appendingPathExtension("srt")
        try TakeCaptions.srt(cues).write(to: srtURL, atomically: true, encoding: .utf8)

        let metadata = TakeCaptureMetadata(
            takeID: "take-fixture-01",
            recordedAt: Date(timeIntervalSince1970: 1_764_757_800),
            captureMode: RecordingAreaMode.fullscreen.rawValue,
            cameraMode: CameraRecordingMode.separateFullResFile.rawValue,
            timing: TakeTimingMetadata(
                clock_domain: "CMClockGetHostTimeClock",
                shared_start_pts_seconds: 10.0,
                duration_seconds: 0.5,
                removed_pause_seconds: 1.25,
                stream_offsets_seconds: ["screen": 0.0, "camera": 0.0, "mic": 0.0, "system_audio": 0.0, "composite": 0.0]
            ),
            geometry: TakeGeometryMetadata(
                display_width: 640,
                display_height: 360,
                backing_scale_factor: 2.0,
                capture_rect: TakeRectMetadata(x: 0, y: 0, width: 640, height: 360),
                camera_width: 320,
                camera_height: 240,
                camera_aspect_ratio: CameraAspectRatioPreference.fullSensor.rawValue,
                camera_bubble_shape: "circle",
                camera_bubble_normalized_rect: TakeRectMetadata(x: 0.04, y: 0.68, width: 0.24, height: 0.28),
                camera_mirrored_in_preview: true
            )
        )

        let bundle = RecordedTakeBundle(
            primaryVideoURL: screenURL,
            compositePreviewURL: compositeURL,
            screenVideoURL: screenURL,
            cameraVideoURL: cameraURL,
            cameraResolution: "320×240",
            microphoneStemURL: micURL,
            systemAudioStemURL: sysURL,
            takeDirectoryURL: takeDir,
            captureMetadata: metadata
        )

        let handoff = try TakeHandoffStore.buildHandoff(
            for: screenURL,
            bundle: bundle,
            script: "Welcome to Catch Studio.",
            editNotes: "Switch to camera full-screen for intro.",
            captureMetadata: metadata
        )
        try TakeHandoffStore.write(handoff, for: screenURL)

        // Read back with media verification
        let loaded = try TakeHandoffStore.read(for: screenURL, verifyMediaStamp: true)
        XCTAssertEqual(loaded.version, 2)
        XCTAssertEqual(loaded.schema, TakeHandoff.schemaIdentifier)
        XCTAssertEqual(loaded.take_id, "take-fixture-01")
        XCTAssertEqual(loaded.mp4, screenURL.lastPathComponent)
        XCTAssertEqual(loaded.composite_mp4, compositeURL.lastPathComponent)
        XCTAssertEqual(loaded.screen_mp4, screenURL.lastPathComponent)
        XCTAssertEqual(loaded.camera_mp4, cameraURL.lastPathComponent)
        XCTAssertEqual(loaded.mic_wav, micURL.lastPathComponent)
        XCTAssertEqual(loaded.system_audio_wav, sysURL.lastPathComponent)
        XCTAssertEqual(loaded.capture_mode, "fullscreen")
        XCTAssertEqual(loaded.camera_mode, "separateFullResFile")

        // Structured streams metadata
        XCTAssertEqual(loaded.streams?.screen?.width, 640)
        XCTAssertEqual(loaded.streams?.screen?.height, 360)
        XCTAssertEqual(loaded.streams?.camera?.width, 320)
        XCTAssertEqual(loaded.streams?.camera?.height, 240)
        XCTAssertEqual(loaded.streams?.composite?.width, 640)
        XCTAssertEqual(loaded.streams?.mic?.sample_rate, 48_000)
        XCTAssertEqual(loaded.streams?.mic?.channels, 1)
        XCTAssertEqual(loaded.streams?.system_audio?.channels, 2)
        XCTAssertEqual(loaded.streams?.screen?.media, rawScreenStampBefore)
        XCTAssertEqual(loaded.streams?.camera?.media, rawCameraStampBefore)

        // Timing & geometry
        XCTAssertEqual(loaded.timing?.shared_start_pts_seconds ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(loaded.timing?.removed_pause_seconds ?? -1, 1.25, accuracy: 0.001)
        XCTAssertEqual(loaded.geometry?.camera_bubble_shape, "circle")
        XCTAssertEqual(loaded.geometry?.backing_scale_factor, 2.0)

        // Captions sidecar references
        XCTAssertEqual(loaded.captions?.catch_captions_json, TakeCaptions.sidecar(for: screenURL).lastPathComponent)
        XCTAssertEqual(loaded.captions?.srt, srtURL.lastPathComponent)
        XCTAssertEqual(loaded.captions?.cue_count, 2)

        // Review Take bundle discovery finds composite + screen + camera + stems + cameraResolution from handoff
        let discovered = TakeReviewWindowController.discoverBundle(for: screenURL)
        XCTAssertEqual(discovered.compositePreviewURL, compositeURL)
        XCTAssertEqual(discovered.screenVideoURL, screenURL)
        XCTAssertEqual(discovered.cameraVideoURL, cameraURL)
        XCTAssertEqual(discovered.microphoneStemURL, micURL)
        XCTAssertEqual(discovered.systemAudioStemURL, sysURL)
        XCTAssertEqual(discovered.cameraResolution, "320×240")
        XCTAssertTrue(discovered.hasMultipleAssets)
    }

    func testBackwardsCompatibilityWithLegacySingleFileHandoffAndTamperDetection() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatchLegacyHandoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp4URL = dir.appendingPathComponent("LegacyTake.mp4")
        try await writeSyntheticMP4(to: mp4URL, width: 320, height: 240, preferHEVC: false, withAudio: false)
        let stamp = try TakeMediaStamp.from(url: mp4URL, requireMP4: true)

        // Write an early v2 JSON payload without any of the new rich v2 fields
        let legacyPayload: [String: Any] = [
            "version": 2,
            "mp4": mp4URL.lastPathComponent,
            "script": "Legacy script text",
            "edit_notes": "Legacy notes",
            "media": [
                "bytes": stamp.bytes,
                "modified": stamp.modified.timeIntervalSinceReferenceDate,
                "inode": stamp.inode,
                "device": stamp.device
            ]
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyPayload, options: [.prettyPrinted])
        try legacyData.write(to: TakeHandoffStore.handoffURL(for: mp4URL))

        let decoded = try TakeHandoffStore.read(for: mp4URL, verifyMediaStamp: true)
        XCTAssertEqual(decoded.version, 2)
        XCTAssertEqual(decoded.script, "Legacy script text")
        XCTAssertEqual(decoded.edit_notes, "Legacy notes")
        XCTAssertNil(decoded.schema)
        XCTAssertNil(decoded.streams)
        XCTAssertNil(decoded.composite_mp4)

        // Single-file discovery remains clean
        let bundle = TakeReviewWindowController.discoverBundle(for: mp4URL)
        XCTAssertEqual(bundle.primaryVideoURL, mp4URL)
        XCTAssertNil(bundle.compositePreviewURL)
        XCTAssertFalse(bundle.hasMultipleAssets)

        // Mutating the primary MP4 must be caught by media stamp verification
        var modifiedData = try Data(contentsOf: mp4URL)
        modifiedData.append(0x00)
        try modifiedData.write(to: mp4URL)
        XCTAssertThrowsError(try TakeHandoffStore.read(for: mp4URL, verifyMediaStamp: true))
    }
}
