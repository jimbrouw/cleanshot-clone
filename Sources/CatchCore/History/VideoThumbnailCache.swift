import AppKit
import AVFoundation
import Foundation
import SwiftUI

// MARK: - Video Thumbnail Metadata & Cache

public struct VideoThumbnailMetadata: Equatable, Sendable {
    public let durationSeconds: Double
    public let naturalWidth: Int
    public let naturalHeight: Int
    public let aspectRatioLabel: String
    public let durationLabel: String

    public init(durationSeconds: Double, naturalWidth: Int, naturalHeight: Int) {
        self.durationSeconds = max(0, durationSeconds.isFinite ? durationSeconds : 0)
        self.naturalWidth = max(0, naturalWidth)
        self.naturalHeight = max(0, naturalHeight)
        self.aspectRatioLabel = Self.computeAspectRatioLabel(width: self.naturalWidth, height: self.naturalHeight)
        self.durationLabel = Self.formatDuration(self.durationSeconds)
    }

    public static func formatDuration(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let total = Int(clamped.rounded())
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    public static func computeAspectRatioLabel(width: Int, height: Int) -> String {
        guard width > 0, height > 0 else { return "Video" }
        let ratio = Double(width) / Double(height)
        let presets: [(label: String, value: Double)] = [
            ("16:9", 16.0 / 9.0),
            ("9:16", 9.0 / 16.0),
            ("1:1", 1.0),
            ("4:5", 4.0 / 5.0),
            ("4:3", 4.0 / 3.0),
            ("3:4", 3.0 / 4.0),
            ("21:9", 21.0 / 9.0)
        ]
        for preset in presets {
            if abs(ratio - preset.value) <= 0.08 {
                return preset.label
            }
        }
        return width >= height ? "Landscape" : "Portrait"
    }
}

public struct VideoThumbnailEntry: @unchecked Sendable {
    public let image: NSImage?
    public let metadata: VideoThumbnailMetadata
    public let modifiedAt: TimeInterval
    public let fileSize: Int64

    public init(image: NSImage?, metadata: VideoThumbnailMetadata, modifiedAt: TimeInterval, fileSize: Int64 = 0) {
        self.image = image
        self.metadata = metadata
        self.modifiedAt = modifiedAt
        self.fileSize = fileSize
    }
}

public struct VideoEditBadgeInfo: Equatable, Sendable {
    public let label: String
    public let version: String?
    public let qaVerdict: String?

    public var isEdited: Bool { version != nil }

    public init(label: String, version: String?, qaVerdict: String?) {
        self.label = label
        self.version = version
        self.qaVerdict = qaVerdict
    }
}

/// Async `AVAssetImageGenerator`-backed thumbnail and metadata cache for video items across
/// History, Video Studio Home, and Review Take.
public final class VideoThumbnailCache: @unchecked Sendable {
    public static let shared = VideoThumbnailCache()

    private final class Box: NSObject {
        let entry: VideoThumbnailEntry
        init(_ entry: VideoThumbnailEntry) { self.entry = entry }
    }

    private let cache = NSCache<NSString, Box>()
    private let lock = NSLock()
    private var inFlight: [String: Task<VideoThumbnailEntry, Never>] = [:]

    public init(countLimit: Int = 180) {
        cache.countLimit = countLimit
    }

    public func clear() {
        lock.lock()
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        lock.unlock()
        cache.removeAllObjects()
    }

    public func cachedEntry(for url: URL, maxPixelDimension: CGFloat = 480) -> VideoThumbnailEntry? {
        let std = url.standardizedFileURL
        let key = cacheKey(for: std, maxPixelDimension: maxPixelDimension)
        guard let boxed = cache.object(forKey: key as NSString) else { return nil }
        let stamp = Self.fileStamp(for: std)
        if abs(boxed.entry.modifiedAt - stamp.modifiedAt) < 0.001 && boxed.entry.fileSize == stamp.fileSize {
            return boxed.entry
        }
        cache.removeObject(forKey: key as NSString)
        return nil
    }

    public func thumbnail(for url: URL, maxPixelDimension: CGFloat = 480) async -> VideoThumbnailEntry {
        let std = url.standardizedFileURL
        if let hit = cachedEntry(for: std, maxPixelDimension: maxPixelDimension) {
            return hit
        }

        let key = cacheKey(for: std, maxPixelDimension: maxPixelDimension)
        let task = lock.withLock { () -> Task<VideoThumbnailEntry, Never> in
            if let existing = inFlight[key] {
                return existing
            }
            let created = Task.detached(priority: .userInitiated) { [weak self] () -> VideoThumbnailEntry in
                let generated = await Self.generateEntry(for: std, maxPixelDimension: maxPixelDimension)
                if let self {
                    self.cache.setObject(Box(generated), forKey: key as NSString)
                    _ = self.lock.withLock {
                        self.inFlight.removeValue(forKey: key)
                    }
                }
                return generated
            }
            inFlight[key] = created
            return created
        }
        return await task.value
    }

    public static func editBadge(
        for filePath: String,
        projectPath: String? = nil,
        historyStore: HistoryStore = .shared
    ) -> VideoEditBadgeInfo {
        let versions = historyStore.editedVersions(forSourceTakePath: filePath)
        if let latest = versions.last {
            return formatBadge(version: latest.version, qaVerdict: latest.qaVerdict)
        }

        // Also check if this file itself is an edited version or has a .catch-edit state
        let url = URL(fileURLWithPath: filePath)
        let projectDir: URL = {
            if let projectPath, !projectPath.isEmpty {
                return URL(fileURLWithPath: projectPath, isDirectory: true)
            }
            return CatchEditEngine.defaultProjectDirectory(for: url)
        }()
        let stateURL = CatchEditEngine.stateFileURL(in: projectDir)
        if FileManager.default.fileExists(atPath: stateURL.path),
           let data = try? Data(contentsOf: stateURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let state = try? decoder.decode(CatchEditProjectState.self, from: data),
               let latest = state.versions.last {
                return formatBadge(version: latest.version, qaVerdict: latest.qa_verdict)
            }
        }

        return VideoEditBadgeInfo(label: "Raw", version: nil, qaVerdict: nil)
    }

    private static func formatBadge(version: String, qaVerdict: String?) -> VideoEditBadgeInfo {
        guard let qaVerdict, !qaVerdict.isEmpty else {
            return VideoEditBadgeInfo(label: version, version: version, qaVerdict: nil)
        }
        let shortQA: String
        switch qaVerdict.uppercased() {
        case "PASS": shortQA = "QA PASS"
        case "PASS_WITH_WARNINGS": shortQA = "QA WARN"
        case "FAIL": shortQA = "QA FAIL"
        default: shortQA = "QA \(qaVerdict.uppercased())"
        }
        return VideoEditBadgeInfo(label: "\(version) · \(shortQA)", version: version, qaVerdict: qaVerdict)
    }

    private func cacheKey(for url: URL, maxPixelDimension: CGFloat) -> String {
        "\(url.path)#\(Int(maxPixelDimension.rounded()))"
    }

    private static func fileStamp(for url: URL) -> (modifiedAt: TimeInterval, fileSize: Int64) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mod = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return (mod, size)
    }

    private static func generateEntry(for url: URL, maxPixelDimension: CGFloat) async -> VideoThumbnailEntry {
        let stamp = fileStamp(for: url)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return VideoThumbnailEntry(
                image: nil,
                metadata: VideoThumbnailMetadata(durationSeconds: 0, naturalWidth: 0, naturalHeight: 0),
                modifiedAt: stamp.modifiedAt,
                fileSize: stamp.fileSize
            )
        }

        let asset = AVURLAsset(url: url)
        let durationCM = (try? await asset.load(.duration)) ?? .zero
        let duration = durationCM.seconds.isFinite && durationCM.seconds > 0 ? durationCM.seconds : 0

        var width = 0
        var height = 0
        if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first {
            let natural = (try? await videoTrack.load(.naturalSize)) ?? .zero
            let transform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            let rect = CGRect(origin: .zero, size: natural).applying(transform)
            width = Int(abs(rect.width).rounded())
            height = Int(abs(rect.height).rounded())
        }

        let metadata = VideoThumbnailMetadata(
            durationSeconds: duration,
            naturalWidth: width,
            naturalHeight: height
        )

        guard width > 0, height > 0 else {
            return VideoThumbnailEntry(image: nil, metadata: metadata, modifiedAt: stamp.modifiedAt, fileSize: stamp.fileSize)
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelDimension, height: maxPixelDimension)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.35, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.35, preferredTimescale: 600)

        let seekSeconds = duration > 1.0 ? min(1.0, duration * 0.15) : min(0.15, duration * 0.5)
        let targetTime = CMTime(seconds: max(0, seekSeconds), preferredTimescale: 600)

        var nsImage: NSImage?
        if let cgImage = try? generator.copyCGImage(at: targetTime, actualTime: nil) {
            nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        } else if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
            nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }

        return VideoThumbnailEntry(image: nsImage, metadata: metadata, modifiedAt: stamp.modifiedAt, fileSize: stamp.fileSize)
    }
}

// MARK: - Reusable Async Video Thumbnail View

public struct VideoThumbnailView: View {
    public let videoURL: URL
    public let fallbackWidth: Int
    public let fallbackHeight: Int
    public let editBadge: VideoEditBadgeInfo
    public let height: CGFloat

    @State private var entry: VideoThumbnailEntry?
    @State private var loaded = false

    public init(
        videoURL: URL,
        fallbackWidth: Int = 0,
        fallbackHeight: Int = 0,
        editBadge: VideoEditBadgeInfo,
        height: CGFloat = 128
    ) {
        self.videoURL = videoURL
        self.fallbackWidth = fallbackWidth
        self.fallbackHeight = fallbackHeight
        self.editBadge = editBadge
        self.height = height
    }

    public var body: some View {
        let aspectLabel = entry?.metadata.aspectRatioLabel
            ?? VideoThumbnailMetadata.computeAspectRatioLabel(width: fallbackWidth, height: fallbackHeight)
        let durationLabel = entry?.metadata.durationLabel

        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.85))

            if let image = entry?.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: height)
            } else if loaded {
                VStack(spacing: 4) {
                    Image(systemName: "film")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Video Preview")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            }

            // Top badges: Aspect Ratio (leading) + Edit Version / QA (trailing)
            VStack {
                HStack(spacing: 6) {
                    Text(aspectLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.68)))

                    Spacer()

                    Text(editBadge.label)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(badgeForeground)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(badgeBackground))
                }
                Spacer()
                HStack {
                    Spacer()
                    if let durationLabel, entry?.metadata.durationSeconds ?? 0 > 0 {
                        Text(durationLabel)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.black.opacity(0.76)))
                    }
                }
            }
            .padding(6)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: videoURL) {
            if let cached = VideoThumbnailCache.shared.cachedEntry(for: videoURL) {
                entry = cached
                loaded = true
            } else {
                entry = await VideoThumbnailCache.shared.thumbnail(for: videoURL)
                loaded = true
            }
        }
    }

    private var badgeForeground: Color {
        guard let verdict = editBadge.qaVerdict?.uppercased() else {
            return editBadge.isEdited ? .white : Color.white.opacity(0.92)
        }
        switch verdict {
        case "PASS": return Color(red: 0.72, green: 0.98, blue: 0.80)
        case "PASS_WITH_WARNINGS": return Color(red: 1.0, green: 0.88, blue: 0.56)
        case "FAIL": return Color(red: 1.0, green: 0.68, blue: 0.72)
        default: return .white
        }
    }

    private var badgeBackground: Color {
        guard let verdict = editBadge.qaVerdict?.uppercased() else {
            return editBadge.isEdited ? Color.accentColor.opacity(0.85) : Color.black.opacity(0.68)
        }
        switch verdict {
        case "PASS": return Color.green.opacity(0.45)
        case "PASS_WITH_WARNINGS": return Color.orange.opacity(0.48)
        case "FAIL": return Color.red.opacity(0.55)
        default: return Color.black.opacity(0.7)
        }
    }
}
