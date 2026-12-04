import AppKit
import AVFoundation
import CoreImage
import Foundation

// MARK: - Visual Crop A/B Preview Pair (Zoom to Speaker vs Blur-Pad)

public struct VisualCropPreviewPair: @unchecked Sendable {
    public let timestampSeconds: Double
    public let zoomToSpeakerImage: NSImage
    public let blurPadImage: NSImage

    public init(timestampSeconds: Double, zoomToSpeakerImage: NSImage, blurPadImage: NSImage) {
        self.timestampSeconds = timestampSeconds
        self.zoomToSpeakerImage = zoomToSpeakerImage
        self.blurPadImage = blurPadImage
    }
}

/// Extracts a real frame from a take or clip via `AVAssetImageGenerator` and renders side-by-side
/// `9:16` `Zoom to Speaker` (`zoom_to_speaker`) and `Blur-Pad` (`blur_pad`) preview images so the
/// user chooses visually instead of guessing from text.
public final class VisualCropPreviewService: @unchecked Sendable {
    public static let shared = VisualCropPreviewService()

    private final class Box: NSObject {
        let pair: VisualCropPreviewPair
        init(_ pair: VisualCropPreviewPair) { self.pair = pair }
    }

    private let cache = NSCache<NSString, Box>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public init(countLimit: Int = 60) {
        cache.countLimit = countLimit
    }

    public func clearCache() {
        cache.removeAllObjects()
    }

    public func generatePreviewPair(
        for videoURL: URL,
        at timestampSeconds: Double? = nil,
        canvasWidth: Int = 270,
        canvasHeight: Int = 480
    ) async -> VisualCropPreviewPair? {
        let std = videoURL.standardizedFileURL
        let key = cacheKey(url: std, timestamp: timestampSeconds, width: canvasWidth, height: canvasHeight)
        if let hit = cache.object(forKey: key as NSString) {
            return hit.pair
        }

        let pair = await Task.detached(priority: .userInitiated) { [ciContext] () -> VisualCropPreviewPair? in
            await Self.renderPairAsync(
                videoURL: std,
                requestedTimestamp: timestampSeconds,
                canvasWidth: canvasWidth,
                canvasHeight: canvasHeight,
                ciContext: ciContext
            )
        }.value

        if let pair {
            cache.setObject(Box(pair), forKey: key as NSString)
        }
        return pair
    }

    public static func renderPairAsync(
        videoURL: URL,
        requestedTimestamp: Double? = nil,
        canvasWidth: Int = 270,
        canvasHeight: Int = 480,
        ciContext: CIContext = CIContext()
    ) async -> VisualCropPreviewPair? {
        guard FileManager.default.fileExists(atPath: videoURL.path) else { return nil }
        let asset = AVURLAsset(url: videoURL)
        let loadedDuration = (try? await asset.load(.duration)) ?? .zero
        let durSec = loadedDuration.seconds
        let safeDur = (durSec.isFinite && durSec > 0) ? durSec : 1.0
        let sampleTime: Double = {
            if let requestedTimestamp, requestedTimestamp.isFinite {
                return min(max(0, requestedTimestamp), max(0, safeDur - 0.05))
            }
            return min(max(0.2, safeDur * 0.35), max(0, safeDur - 0.05))
        }()

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.35, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.35, preferredTimescale: 600)

        let cmTime = CMTime(seconds: sampleTime, preferredTimescale: 600)
        guard let sourceCG = (try? generator.copyCGImage(at: cmTime, actualTime: nil))
            ?? (try? generator.copyCGImage(at: .zero, actualTime: nil)) else {
            return nil
        }

        let targetSize = CGSize(width: max(90, canvasWidth), height: max(160, canvasHeight))
        guard let zoomImg = renderZoomToSpeaker(from: sourceCG, targetSize: targetSize),
              let blurImg = renderBlurPad(from: sourceCG, targetSize: targetSize, ciContext: ciContext) else {
            return nil
        }

        return VisualCropPreviewPair(
            timestampSeconds: sampleTime,
            zoomToSpeakerImage: zoomImg,
            blurPadImage: blurImg
        )
    }

    public static func renderZoomToSpeaker(from sourceCG: CGImage, targetSize: CGSize) -> NSImage? {
        let width = Int(targetSize.width)
        let height = Int(targetSize.height)
        guard let ctx = makeBitmapContext(width: width, height: height) else { return nil }

        let srcW = CGFloat(sourceCG.width)
        let srcH = CGFloat(sourceCG.height)
        guard srcW > 0, srcH > 0 else { return nil }

        // Aspect-fill with slight 1.06x punch-in biased toward upper-center speaker framing (matching CatchEditEngine)
        let fillScale = max(targetSize.width / srcW, targetSize.height / srcH) * 1.06
        let drawW = srcW * fillScale
        let drawH = srcH * fillScale
        let drawX = (targetSize.width - drawW) * 0.5
        // Bias vertically toward top 35% of frame where face usually sits
        let drawY = (targetSize.height - drawH) * 0.65

        ctx.setFillColor(CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0))
        ctx.fill(CGRect(origin: .zero, size: targetSize))
        ctx.interpolationQuality = .high
        ctx.draw(sourceCG, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))

        guard let outCG = ctx.makeImage() else { return nil }
        return NSImage(cgImage: outCG, size: NSSize(width: width, height: height))
    }

    public static func renderBlurPad(
        from sourceCG: CGImage,
        targetSize: CGSize,
        ciContext: CIContext = CIContext()
    ) -> NSImage? {
        let width = Int(targetSize.width)
        let height = Int(targetSize.height)
        guard let ctx = makeBitmapContext(width: width, height: height) else { return nil }

        let srcW = CGFloat(sourceCG.width)
        let srcH = CGFloat(sourceCG.height)
        guard srcW > 0, srcH > 0 else { return nil }

        // 1. Blurred full-bleed backdrop via CoreImage
        let ciSource = CIImage(cgImage: sourceCG)
        let bgScale = max(targetSize.width / srcW, targetSize.height / srcH) * 1.12
        let scaledBG = ciSource
            .transformed(by: CGAffineTransform(scaleX: bgScale, y: bgScale))
        let bgExtent = scaledBG.extent
        let cropOriginX = bgExtent.midX - targetSize.width / 2
        let cropOriginY = bgExtent.midY - targetSize.height / 2
        let targetRect = CGRect(x: cropOriginX, y: cropOriginY, width: targetSize.width, height: targetSize.height)

        let blurred = scaledBG
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 16.0)
            .cropped(to: targetRect)

        // Darken backdrop slightly so the crisp foreground pops
        let darkened: CIImage
        if let colorControls = CIFilter(name: "CIColorControls") {
            colorControls.setValue(blurred, forKey: kCIInputImageKey)
            colorControls.setValue(-0.18, forKey: kCIInputBrightnessKey)
            colorControls.setValue(1.12, forKey: kCIInputSaturationKey)
            darkened = colorControls.outputImage ?? blurred
        } else {
            darkened = blurred
        }

        ctx.setFillColor(CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0))
        ctx.fill(CGRect(origin: .zero, size: targetSize))

        if let bgCG = ciContext.createCGImage(darkened, from: targetRect) {
            ctx.draw(bgCG, in: CGRect(origin: .zero, size: targetSize))
        }

        // 2. Crisp aspect-fit foreground centered with soft drop shadow
        let fitScale = min(targetSize.width / srcW, targetSize.height / srcH)
        let fgW = srcW * fitScale
        let fgH = srcH * fitScale
        let fgRect = CGRect(
            x: (targetSize.width - fgW) * 0.5,
            y: (targetSize.height - fgH) * 0.5,
            width: fgW,
            height: fgH
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 18, color: CGColor(gray: 0, alpha: 0.65))
        ctx.interpolationQuality = .high
        ctx.draw(sourceCG, in: fgRect)
        ctx.restoreGState()

        guard let outCG = ctx.makeImage() else { return nil }
        return NSImage(cgImage: outCG, size: NSSize(width: width, height: height))
    }

    private static func makeBitmapContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private func cacheKey(url: URL, timestamp: Double?, width: Int, height: Int) -> String {
        let tsBucket = timestamp.map { String(format: "%.2f", $0) } ?? "auto"
        return "\(url.path)@\(tsBucket)#\(width)x\(height)"
    }
}
