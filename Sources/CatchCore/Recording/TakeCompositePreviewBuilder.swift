import AVFoundation
import CoreGraphics
import Foundation

/// Builds a non-destructive playable composite preview MP4 (screen + PiP camera overlay)
/// from synchronized separate screen and camera streams, leaving the raw streams untouched
/// so HyperFrames can switch layouts post-recording.
public enum TakeCompositePreviewBuilder {
    public struct Configuration: Equatable, Sendable {
        /// Normalized PiP rect in top-left origin coordinates (0...1).
        public let cameraNormalizedRect: TakeRectMetadata
        public let frameRate: Int32

        public init(
            cameraNormalizedRect: TakeRectMetadata = TakeRectMetadata(x: 0.03, y: 0.70, width: 0.22, height: 0.26),
            frameRate: Int32 = 30
        ) {
            self.cameraNormalizedRect = cameraNormalizedRect
            self.frameRate = max(15, min(60, frameRate))
        }
    }

    public enum CompositeError: LocalizedError, Equatable {
        case sameSourceAndDestination
        case missingVideoTracks
        case zeroDuration
        case exportSessionUnavailable
        case exportFailed(String)

        public var errorDescription: String? {
            switch self {
            case .sameSourceAndDestination:
                return "Composite preview output path must differ from raw source streams."
            case .missingVideoTracks:
                return "Both screen and camera video tracks are required to build a composite preview."
            case .zeroDuration:
                return "Source streams have zero usable duration."
            case .exportSessionUnavailable:
                return "Could not initialize AVAssetExportSession for composite preview."
            case .exportFailed(let reason):
                return "Composite preview export failed: \(reason)"
            }
        }
    }

    /// Computes the CoreGraphics affine transform placing a `cameraSize` track inside `canvasSize`
    /// according to `normalizedRect` (top-left origin in 0...1 coordinates).
    public static func cameraLayerTransform(
        cameraNaturalSize: CGSize,
        cameraPreferredTransform: CGAffineTransform,
        canvasSize: CGSize,
        normalizedRect: TakeRectMetadata
    ) -> CGAffineTransform {
        let transformedRect = CGRect(origin: .zero, size: cameraNaturalSize).applying(cameraPreferredTransform)
        let srcW = max(1.0, abs(transformedRect.width))
        let srcH = max(1.0, abs(transformedRect.height))

        let targetW = max(2.0, canvasSize.width * CGFloat(max(0.05, min(0.95, normalizedRect.width))))
        let targetH = max(2.0, canvasSize.height * CGFloat(max(0.05, min(0.95, normalizedRect.height))))
        let targetX = canvasSize.width * CGFloat(max(0.0, min(0.95, normalizedRect.x)))
        let targetY = canvasSize.height * CGFloat(max(0.0, min(0.95, normalizedRect.y)))

        // Preserve camera aspect ratio (fit inside target PiP rect, centered)
        let scale = min(targetW / srcW, targetH / srcH)
        let fittedW = srcW * scale
        let fittedH = srcH * scale
        let offsetX = targetX + (targetW - fittedW) / 2.0
        let offsetY = targetY + (targetH - fittedH) / 2.0

        // Normalize preferredTransform origin to (0, 0), then scale and translate into PiP slot
        let normalizeOrigin = CGAffineTransform(translationX: -transformedRect.origin.x, y: -transformedRect.origin.y)
        let normalizedPreferred = cameraPreferredTransform.concatenating(normalizeOrigin)
        let scaleTransform = CGAffineTransform(scaleX: scale, y: scale)
        let translateTransform = CGAffineTransform(translationX: offsetX, y: offsetY)
        return normalizedPreferred.concatenating(scaleTransform).concatenating(translateTransform)
    }

    public static func buildCompositePreview(
        screenURL: URL,
        cameraURL: URL,
        outputURL: URL,
        configuration: Configuration = Configuration()
    ) async throws -> URL {
        let stdOut = outputURL.standardizedFileURL
        guard stdOut != screenURL.standardizedFileURL, stdOut != cameraURL.standardizedFileURL else {
            throw CompositeError.sameSourceAndDestination
        }

        let screenAsset = AVURLAsset(url: screenURL)
        let cameraAsset = AVURLAsset(url: cameraURL)

        let screenVideoTracks = try await screenAsset.loadTracks(withMediaType: .video)
        let cameraVideoTracks = try await cameraAsset.loadTracks(withMediaType: .video)
        guard let screenVideo = screenVideoTracks.first,
              let cameraVideo = cameraVideoTracks.first else {
            throw CompositeError.missingVideoTracks
        }

        let screenDuration = try await screenAsset.load(.duration)
        let cameraDuration = try await cameraAsset.load(.duration)
        let sharedDuration = CMTimeMinimum(screenDuration, cameraDuration)
        guard sharedDuration.isValid, sharedDuration.isNumeric, CMTimeGetSeconds(sharedDuration) > 0 else {
            throw CompositeError.zeroDuration
        }

        let timeRange = CMTimeRange(start: .zero, duration: sharedDuration)
        let composition = AVMutableComposition()

        guard let compCameraVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let compScreenVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CompositeError.missingVideoTracks
        }
        try compCameraVideo.insertTimeRange(timeRange, of: cameraVideo, at: .zero)
        try compScreenVideo.insertTimeRange(timeRange, of: screenVideo, at: .zero)

        // Include synchronized audio tracks (prefer screen asset's audio tracks; fallback to camera's)
        let screenAudioTracks = (try? await screenAsset.loadTracks(withMediaType: .audio)) ?? []
        let audioSources = !screenAudioTracks.isEmpty
            ? screenAudioTracks
            : ((try? await cameraAsset.loadTracks(withMediaType: .audio)) ?? [])
        for audioTrack in audioSources {
            if let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let trackDuration = (try? await audioTrack.load(.timeRange).duration) ?? sharedDuration
                let audioRange = CMTimeRange(start: .zero, duration: CMTimeMinimum(sharedDuration, trackDuration))
                if CMTimeGetSeconds(audioRange.duration) > 0 {
                    try? compAudio.insertTimeRange(audioRange, of: audioTrack, at: .zero)
                }
            }
        }

        let screenNaturalSize = try await screenVideo.load(.naturalSize)
        let screenTransform = try await screenVideo.load(.preferredTransform)
        let screenRect = CGRect(origin: .zero, size: screenNaturalSize).applying(screenTransform)
        let canvasWidth = max(2, (Int(abs(screenRect.width).rounded()) / 2) * 2)
        let canvasHeight = max(2, (Int(abs(screenRect.height).rounded()) / 2) * 2)
        let canvasSize = CGSize(width: canvasWidth, height: canvasHeight)

        let cameraNaturalSize = try await cameraVideo.load(.naturalSize)
        let cameraTransform = try await cameraVideo.load(.preferredTransform)

        let cameraLayer = AVMutableVideoCompositionLayerInstruction(assetTrack: compCameraVideo)
        let pipTransform = cameraLayerTransform(
            cameraNaturalSize: cameraNaturalSize,
            cameraPreferredTransform: cameraTransform,
            canvasSize: canvasSize,
            normalizedRect: configuration.cameraNormalizedRect
        )
        cameraLayer.setTransform(pipTransform, at: .zero)

        let screenLayer = AVMutableVideoCompositionLayerInstruction(assetTrack: compScreenVideo)
        let normalizeScreen = CGAffineTransform(translationX: -screenRect.origin.x, y: -screenRect.origin.y)
        screenLayer.setTransform(screenTransform.concatenating(normalizeScreen), at: .zero)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = timeRange
        // First layer instruction draws on top (camera PiP over screen)
        instruction.layerInstructions = [cameraLayer, screenLayer]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instruction]
        videoComposition.renderSize = canvasSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: configuration.frameRate)

        try? FileManager.default.removeItem(at: outputURL)
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CompositeError.exportSessionUnavailable
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.videoComposition = videoComposition
        exporter.shouldOptimizeForNetworkUse = true

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            exporter.exportAsynchronously {
                if exporter.status == .completed {
                    continuation.resume()
                } else {
                    try? FileManager.default.removeItem(at: outputURL)
                    let msg = exporter.error?.localizedDescription ?? "status \(exporter.status.rawValue)"
                    continuation.resume(throwing: CompositeError.exportFailed(msg))
                }
            }
        }
        return outputURL
    }
}
