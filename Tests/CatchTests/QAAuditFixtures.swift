import AVFoundation
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import XCTest
@testable import CatchCore

/// Shared real-media fixtures and runtime/executor doubles for the QA audit (2026-12-11) regression tests.
enum QAAuditFixtures {
    static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes a video-only H.264 MP4 whose frames are exactly `frameDuration` apart
    /// (e.g. 1001/30000 for 29.97 NTSC), so AVFoundation and ffprobe report the true rational rate.
    static func writeVideoOnlyMP4(
        to url: URL,
        frameDuration: CMTime,
        frameCount: Int,
        width: Int = 320,
        height: Int = 180
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = frameDuration.timescale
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
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(for: .milliseconds(2))
            }
            let pb = try XCTUnwrap(ScreenRecordingStudio.makeSolidPixelBuffer(width: width, height: height))
            let pts = CMTimeMultiply(frameDuration, multiplier: Int32(i))
            XCTAssertTrue(adaptor.append(pb, withPresentationTime: pts))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTimeMultiply(frameDuration, multiplier: Int32(frameCount)))
        let ok: Bool = await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume(returning: writer.status == .completed) }
        }
        XCTAssertTrue(ok, writer.error.map { "\($0)" } ?? "writer failed")
    }

    /// Writes a mono 16-bit PCM WAV of digital silence (audio-only fixture; no encoder required).
    static func writeSilentMonoWAV(to url: URL, seconds: Double, sampleRate: Double = 48_000) throws {
        try? FileManager.default.removeItem(at: url)
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true))
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try file.write(from: buffer)
    }

    static func sha256(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func inode(_ url: URL) -> UInt64? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return UInt64(st.st_ino)
    }

    static func writeTranscript(words: [TranscriptWord], source: URL, projectDir: URL) throws {
        let doc = CatchTranscriptDocument(engine: "synthetic", language: "en", sourceAudioPath: source.path, words: words)
        try JSONEncoder().encode(doc).write(to: CatchEditEngine.sourceTranscriptURL(in: projectDir))
    }
}

/// A runtime whose tools resolve to fake paths so a test can force specific executor outcomes.
final class QAFakeRuntime: VideoEditingRuntime, @unchecked Sendable {
    let runtimeKind: VideoEditingRuntimeKind = .localMac
    let base = LocalMacVideoEditingRuntime()
    var overrides: [VideoEditingToolID: ResolvedRuntimeTool] = [:]
    var unavailable: Set<VideoEditingToolID> = []

    func diagnose() -> VideoEditingDoctorReport { base.diagnose() }
    func subprocessEnvironment() -> [String: String] { base.subprocessEnvironment() }

    func resolve(_ tool: VideoEditingToolID) -> ResolvedRuntimeTool {
        if let override = overrides[tool] { return override }
        if unavailable.contains(tool) {
            return ResolvedRuntimeTool(toolID: tool, path: nil, source: .settingsOverride, isAvailable: false)
        }
        return base.resolve(tool)
    }
}

/// Records every command and answers through a caller-supplied handler (nil = command failed to launch).
final class QARecordingExecutor: EditCommandExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(executable: String, arguments: [String])] = []
    let handler: (String, [String]) -> RuntimeProbeOutput?

    init(handler: @escaping (String, [String]) -> RuntimeProbeOutput?) {
        self.handler = handler
    }

    var calls: [(executable: String, arguments: [String])] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func execute(
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) -> RuntimeProbeOutput? {
        lock.lock(); _calls.append((executable, arguments)); lock.unlock()
        return handler(executable, arguments)
    }
}
