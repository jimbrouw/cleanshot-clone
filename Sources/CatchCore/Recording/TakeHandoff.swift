import AVFoundation
import CoreGraphics
import Foundation

// MARK: - Media Identity & Geometry Primitives

public struct TakeMediaStamp: Codable, Equatable, Sendable {
    public let bytes: Int
    public let modified: Date
    public let inode: UInt64
    public let device: UInt64

    public init(bytes: Int, modified: Date, inode: UInt64, device: UInt64) {
        self.bytes = bytes
        self.modified = modified
        self.inode = inode
        self.device = device
    }

    public static func from(url: URL, requireMP4: Bool = false) throws -> TakeMediaStamp {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard url.isFileURL,
              (!requireMP4 || url.pathExtension.lowercased() == "mp4"),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let bytes = attributes[.size] as? Int, bytes > 0,
              let modified = attributes[.modificationDate] as? Date,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let device = attributes[.systemNumber] as? NSNumber else {
            throw TakeHandoffError.invalidMediaFile(url.lastPathComponent)
        }
        return TakeMediaStamp(
            bytes: bytes,
            modified: modified,
            inode: inode.uint64Value,
            device: device.uint64Value
        )
    }
}

public struct TakeRectMetadata: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(cgRect: CGRect) {
        self.x = Double(cgRect.origin.x)
        self.y = Double(cgRect.origin.y)
        self.width = Double(cgRect.size.width)
        self.height = Double(cgRect.size.height)
    }
}

public struct TakeStreamDescriptor: Codable, Equatable, Sendable {
    public let file: String
    public let role: String
    public let media_type: String
    public let codec: String?
    public let width: Int?
    public let height: Int?
    public let fps: Double?
    public let sample_rate: Int?
    public let channels: Int?
    public let duration_seconds: Double?
    public let start_offset_seconds: Double
    public let media: TakeMediaStamp?

    public init(
        file: String,
        role: String,
        media_type: String,
        codec: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        fps: Double? = nil,
        sample_rate: Int? = nil,
        channels: Int? = nil,
        duration_seconds: Double? = nil,
        start_offset_seconds: Double = 0.0,
        media: TakeMediaStamp? = nil
    ) {
        self.file = file
        self.role = role
        self.media_type = media_type
        self.codec = codec
        self.width = width
        self.height = height
        self.fps = fps
        self.sample_rate = sample_rate
        self.channels = channels
        self.duration_seconds = duration_seconds
        self.start_offset_seconds = start_offset_seconds
        self.media = media
    }
}

public struct TakeStreamsMetadata: Codable, Equatable, Sendable {
    public let composite: TakeStreamDescriptor?
    public let screen: TakeStreamDescriptor?
    public let camera: TakeStreamDescriptor?
    public let mic: TakeStreamDescriptor?
    public let system_audio: TakeStreamDescriptor?

    public init(
        composite: TakeStreamDescriptor? = nil,
        screen: TakeStreamDescriptor? = nil,
        camera: TakeStreamDescriptor? = nil,
        mic: TakeStreamDescriptor? = nil,
        system_audio: TakeStreamDescriptor? = nil
    ) {
        self.composite = composite
        self.screen = screen
        self.camera = camera
        self.mic = mic
        self.system_audio = system_audio
    }
}

public struct TakeTimingMetadata: Codable, Equatable, Sendable {
    public let clock_domain: String
    public let shared_start_pts_seconds: Double?
    public let duration_seconds: Double?
    public let removed_pause_seconds: Double
    public let stream_offsets_seconds: [String: Double]

    public init(
        clock_domain: String = "CMClockGetHostTimeClock",
        shared_start_pts_seconds: Double? = nil,
        duration_seconds: Double? = nil,
        removed_pause_seconds: Double = 0.0,
        stream_offsets_seconds: [String: Double] = [:]
    ) {
        self.clock_domain = clock_domain
        self.shared_start_pts_seconds = shared_start_pts_seconds
        self.duration_seconds = duration_seconds
        self.removed_pause_seconds = removed_pause_seconds
        self.stream_offsets_seconds = stream_offsets_seconds
    }
}

public struct TakeGeometryMetadata: Codable, Equatable, Sendable {
    public let display_width: Int?
    public let display_height: Int?
    public let backing_scale_factor: Double?
    public let capture_rect: TakeRectMetadata?
    public let camera_width: Int?
    public let camera_height: Int?
    public let camera_aspect_ratio: String?
    public let camera_bubble_shape: String?
    public let camera_bubble_normalized_rect: TakeRectMetadata?
    public let camera_mirrored_in_preview: Bool?

    public init(
        display_width: Int? = nil,
        display_height: Int? = nil,
        backing_scale_factor: Double? = nil,
        capture_rect: TakeRectMetadata? = nil,
        camera_width: Int? = nil,
        camera_height: Int? = nil,
        camera_aspect_ratio: String? = nil,
        camera_bubble_shape: String? = nil,
        camera_bubble_normalized_rect: TakeRectMetadata? = nil,
        camera_mirrored_in_preview: Bool? = nil
    ) {
        self.display_width = display_width
        self.display_height = display_height
        self.backing_scale_factor = backing_scale_factor
        self.capture_rect = capture_rect
        self.camera_width = camera_width
        self.camera_height = camera_height
        self.camera_aspect_ratio = camera_aspect_ratio
        self.camera_bubble_shape = camera_bubble_shape
        self.camera_bubble_normalized_rect = camera_bubble_normalized_rect
        self.camera_mirrored_in_preview = camera_mirrored_in_preview
    }
}

public struct TakeCaptionsSidecarMetadata: Codable, Equatable, Sendable {
    public var catch_captions_json: String?
    public var srt: String?
    public var word_transcript_json: String?
    public var cue_count: Int?

    public init(
        catch_captions_json: String? = nil,
        srt: String? = nil,
        word_transcript_json: String? = nil,
        cue_count: Int? = nil
    ) {
        self.catch_captions_json = catch_captions_json
        self.srt = srt
        self.word_transcript_json = word_transcript_json
        self.cue_count = cue_count
    }
}

public struct TakeEditedVersionRecord: Codable, Equatable, Sendable {
    public let version: String
    public let mp4: String
    public let qa_verdict: String?
    public let qa_report: String?
    public let review_url: String?
    public let notes: String?
    public let imported_at: Date

    public init(
        version: String,
        mp4: String,
        qa_verdict: String? = nil,
        qa_report: String? = nil,
        review_url: String? = nil,
        notes: String? = nil,
        imported_at: Date = Date()
    ) {
        self.version = version
        self.mp4 = mp4
        self.qa_verdict = qa_verdict
        self.qa_report = qa_report
        self.review_url = review_url
        self.notes = notes
        self.imported_at = imported_at
    }
}

public struct TakeEditProjectLink: Codable, Equatable, Sendable {
    public var project_dir: String
    public var current_version: String?
    public var versions: [TakeEditedVersionRecord]

    public init(
        project_dir: String,
        current_version: String? = nil,
        versions: [TakeEditedVersionRecord] = []
    ) {
        self.project_dir = project_dir
        self.current_version = current_version
        self.versions = versions
    }
}

/// Capture-time context collected by `ScreenRecordingStudio` and persisted into `.handoff.json` v2.
public struct TakeCaptureMetadata: Codable, Equatable, Sendable {
    public let takeID: String
    public let recordedAt: Date
    public let captureMode: String
    public let cameraMode: String
    public let timing: TakeTimingMetadata
    public let geometry: TakeGeometryMetadata

    public init(
        takeID: String = UUID().uuidString,
        recordedAt: Date = Date(),
        captureMode: String,
        cameraMode: String,
        timing: TakeTimingMetadata = TakeTimingMetadata(),
        geometry: TakeGeometryMetadata = TakeGeometryMetadata()
    ) {
        self.takeID = takeID
        self.recordedAt = recordedAt
        self.captureMode = captureMode
        self.cameraMode = cameraMode
        self.timing = timing
        self.geometry = geometry
    }
}

// MARK: - TakeHandoff v2 (Backwards-Compatible with Early v2 Single-File Takes)

public struct TakeHandoff: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    public static let schemaIdentifier = "catch.take.handoff.v2"

    // Required core fields (early v2 compatible)
    public let version: Int
    public let mp4: String
    public let script: String
    public let edit_notes: String
    public let media: TakeMediaStamp

    // Legacy flat stream filenames (preserved for backwards compatibility)
    public let screen_mp4: String?
    public let camera_mp4: String?
    public let camera_resolution: String?
    public let mic_wav: String?
    public let system_audio_wav: String?

    // Rich v2 metadata (all optional so older v2 files decode seamlessly)
    public let schema: String?
    public let take_id: String?
    public let recorded_at: Date?
    public let composite_mp4: String?
    public let capture_mode: String?
    public let camera_mode: String?
    public let streams: TakeStreamsMetadata?
    public let timing: TakeTimingMetadata?
    public let geometry: TakeGeometryMetadata?
    public var captions: TakeCaptionsSidecarMetadata?
    public var edit_project: TakeEditProjectLink?

    public init(
        version: Int = TakeHandoff.currentVersion,
        schema: String? = TakeHandoff.schemaIdentifier,
        take_id: String? = UUID().uuidString,
        recorded_at: Date? = Date(),
        mp4: String,
        script: String,
        edit_notes: String,
        media: TakeMediaStamp,
        composite_mp4: String? = nil,
        screen_mp4: String? = nil,
        camera_mp4: String? = nil,
        camera_resolution: String? = nil,
        mic_wav: String? = nil,
        system_audio_wav: String? = nil,
        capture_mode: String? = nil,
        camera_mode: String? = nil,
        streams: TakeStreamsMetadata? = nil,
        timing: TakeTimingMetadata? = nil,
        geometry: TakeGeometryMetadata? = nil,
        captions: TakeCaptionsSidecarMetadata? = nil,
        edit_project: TakeEditProjectLink? = nil
    ) {
        self.version = version
        self.schema = schema
        self.take_id = take_id
        self.recorded_at = recorded_at
        self.mp4 = mp4
        self.script = script
        self.edit_notes = edit_notes
        self.media = media
        self.composite_mp4 = composite_mp4
        self.screen_mp4 = screen_mp4
        self.camera_mp4 = camera_mp4
        self.camera_resolution = camera_resolution
        self.mic_wav = mic_wav
        self.system_audio_wav = system_audio_wav
        self.capture_mode = capture_mode
        self.camera_mode = camera_mode
        self.streams = streams
        self.timing = timing
        self.geometry = geometry
        self.captions = captions
        self.edit_project = edit_project
    }

    public func jsonDictionary() -> [String: Any] {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(self),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }
}

// MARK: - Handoff Persistence & Media Probing Store

public enum TakeHandoffError: LocalizedError, Equatable {
    case invalidMediaFile(String)
    case invalidHandoff(String)

    public var errorDescription: String? {
        switch self {
        case .invalidMediaFile(let name):
            return "Select a finished Catch MP4 (\(name))."
        case .invalidHandoff(let reason):
            return reason
        }
    }
}

public enum TakeHandoffStore {
    public static let maxHandoffBytes = 524_288

    public static func handoffURL(for primaryURL: URL) -> URL {
        primaryURL.deletingPathExtension().appendingPathExtension("handoff.json")
    }

    public static func buildHandoff(
        for primaryURL: URL,
        bundle: RecordedTakeBundle? = nil,
        script: String,
        editNotes: String,
        captureMetadata: TakeCaptureMetadata? = nil,
        requireMP4: Bool = true
    ) throws -> TakeHandoff {
        let primaryStamp = try TakeMediaStamp.from(url: primaryURL, requireMP4: requireMP4)
        let effectiveMetadata = captureMetadata ?? bundle?.captureMetadata
        let offsets = effectiveMetadata?.timing.stream_offsets_seconds ?? [:]

        let screenURL = bundle?.screenVideoURL ?? (bundle?.cameraVideoURL == nil ? primaryURL : nil)
        let cameraURL = bundle?.cameraVideoURL
        let compositeURL = bundle?.compositePreviewURL
        let micURL = bundle?.microphoneStemURL
        let systemURL = bundle?.systemAudioStemURL

        let screenDesc = screenURL.flatMap { probeStream(at: $0, role: "screen", mediaType: "video", offset: offsets["screen"] ?? 0.0) }
        let cameraDesc = cameraURL.flatMap { probeStream(at: $0, role: "camera", mediaType: "video", offset: offsets["camera"] ?? 0.0) }
        let compositeDesc = compositeURL.flatMap { probeStream(at: $0, role: "composite", mediaType: "video", offset: offsets["composite"] ?? 0.0) }
        let micDesc = micURL.flatMap { probeStream(at: $0, role: "mic", mediaType: "audio", offset: offsets["mic"] ?? 0.0) }
        let systemDesc = systemURL.flatMap { probeStream(at: $0, role: "system_audio", mediaType: "audio", offset: offsets["system_audio"] ?? 0.0) }

        let primaryDuration = screenDesc?.duration_seconds
            ?? cameraDesc?.duration_seconds
            ?? compositeDesc?.duration_seconds
            ?? effectiveMetadata?.timing.duration_seconds

        var streamOffsets = offsets
        if screenDesc != nil && streamOffsets["screen"] == nil { streamOffsets["screen"] = 0.0 }
        if cameraDesc != nil && streamOffsets["camera"] == nil { streamOffsets["camera"] = 0.0 }
        if micDesc != nil && streamOffsets["mic"] == nil { streamOffsets["mic"] = 0.0 }
        if systemDesc != nil && streamOffsets["system_audio"] == nil { streamOffsets["system_audio"] = 0.0 }
        if compositeDesc != nil && streamOffsets["composite"] == nil { streamOffsets["composite"] = 0.0 }

        let timing = TakeTimingMetadata(
            clock_domain: effectiveMetadata?.timing.clock_domain ?? "CMClockGetHostTimeClock",
            shared_start_pts_seconds: effectiveMetadata?.timing.shared_start_pts_seconds,
            duration_seconds: primaryDuration,
            removed_pause_seconds: effectiveMetadata?.timing.removed_pause_seconds ?? 0.0,
            stream_offsets_seconds: streamOffsets
        )

        let geometry = effectiveMetadata?.geometry ?? TakeGeometryMetadata(
            display_width: screenDesc?.width,
            display_height: screenDesc?.height,
            camera_width: cameraDesc?.width,
            camera_height: cameraDesc?.height
        )

        let captions = discoverCaptionsSidecar(for: primaryURL)
        let streams = TakeStreamsMetadata(
            composite: compositeDesc,
            screen: screenDesc,
            camera: cameraDesc,
            mic: micDesc,
            system_audio: systemDesc
        )

        // Preserve any previously linked edit project metadata if re-writing handoff
        let existingProject = (try? read(for: primaryURL, verifyMediaStamp: false))?.edit_project

        return TakeHandoff(
            version: TakeHandoff.currentVersion,
            schema: TakeHandoff.schemaIdentifier,
            take_id: effectiveMetadata?.takeID ?? UUID().uuidString,
            recorded_at: effectiveMetadata?.recordedAt ?? primaryStamp.modified,
            mp4: primaryURL.lastPathComponent,
            script: script,
            edit_notes: editNotes,
            media: primaryStamp,
            composite_mp4: compositeURL?.lastPathComponent,
            screen_mp4: bundle?.screenVideoURL?.lastPathComponent,
            camera_mp4: cameraURL?.lastPathComponent,
            camera_resolution: bundle?.cameraResolution ?? cameraDesc.flatMap { d in
                if let w = d.width, let h = d.height { return "\(w)×\(h)" }
                return nil
            },
            mic_wav: micURL?.lastPathComponent,
            system_audio_wav: systemURL?.lastPathComponent,
            capture_mode: effectiveMetadata?.captureMode,
            camera_mode: effectiveMetadata?.cameraMode,
            streams: streams,
            timing: timing,
            geometry: geometry,
            captions: captions,
            edit_project: existingProject
        )
    }

    public static func write(_ handoff: TakeHandoff, for primaryURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let destination = handoffURL(for: primaryURL)
        try encoder.encode(handoff).write(to: destination, options: .atomic)
    }

    public static func read(for primaryURL: URL, verifyMediaStamp: Bool = true) throws -> TakeHandoff {
        let path = handoffURL(for: primaryURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? Int, size <= maxHandoffBytes,
              let handoff = try? JSONDecoder().decode(TakeHandoff.self, from: Data(contentsOf: path)),
              handoff.version == TakeHandoff.currentVersion,
              handoff.mp4 == primaryURL.lastPathComponent else {
            throw TakeHandoffError.invalidHandoff("Select the original finished Catch take with its matching handoff.")
        }
        if verifyMediaStamp {
            let requireMP4 = handoff.capture_mode != "external_import"
            let currentStamp = try TakeMediaStamp.from(url: primaryURL, requireMP4: requireMP4)
            guard handoff.media == currentStamp else {
                throw TakeHandoffError.invalidHandoff("Select the original finished Catch take with its matching handoff.")
            }
        }
        return handoff
    }

    public static func discoverCaptionsSidecar(for primaryURL: URL) -> TakeCaptionsSidecarMetadata? {
        let fm = FileManager.default
        let captionsJSON = TakeCaptions.sidecar(for: primaryURL)
        let srtURL = primaryURL.deletingPathExtension().appendingPathExtension("srt")
        let hasJSON = fm.fileExists(atPath: captionsJSON.path)
        let hasSRT = fm.fileExists(atPath: srtURL.path)
        guard hasJSON || hasSRT else { return nil }
        let cues = hasJSON ? TakeCaptions.load(for: primaryURL) : nil
        return TakeCaptionsSidecarMetadata(
            catch_captions_json: hasJSON ? captionsJSON.lastPathComponent : nil,
            srt: hasSRT ? srtURL.lastPathComponent : nil,
            word_transcript_json: nil,
            cue_count: cues?.count
        )
    }

    public static func updateCaptionsSidecarIfPresent(for primaryURL: URL, cueCount: Int? = nil) {
        guard var handoff = try? read(for: primaryURL, verifyMediaStamp: false) else { return }
        let discovered = discoverCaptionsSidecar(for: primaryURL)
        var next = handoff.captions ?? discovered ?? TakeCaptionsSidecarMetadata()
        if let json = discovered?.catch_captions_json { next.catch_captions_json = json }
        if let srt = discovered?.srt { next.srt = srt }
        if let cueCount { next.cue_count = cueCount }
        else if let count = discovered?.cue_count { next.cue_count = count }
        handoff.captions = next
        try? write(handoff, for: primaryURL)
    }

    public static func linkEditProject(
        for primaryURL: URL,
        projectDirName: String,
        versionRecord: TakeEditedVersionRecord? = nil
    ) throws {
        var handoff: TakeHandoff
        if let existing = try? read(for: primaryURL, verifyMediaStamp: false) {
            handoff = existing
        } else {
            let bundle = TakeReviewWindowController.discoverBundle(for: primaryURL)
            let isMP4 = primaryURL.pathExtension.lowercased() == "mp4"
            handoff = try buildHandoff(for: primaryURL, bundle: bundle, script: "", editNotes: "", requireMP4: isMP4)
        }
        var link = handoff.edit_project ?? TakeEditProjectLink(project_dir: projectDirName, current_version: nil, versions: [])
        link.project_dir = projectDirName
        if let versionRecord {
            link.versions.removeAll { $0.version == versionRecord.version }
            link.versions.append(versionRecord)
            link.current_version = versionRecord.version
        }
        handoff.edit_project = link
        try write(handoff, for: primaryURL)
    }

    private static func probeStream(
        at url: URL,
        role: String,
        mediaType: String,
        offset: Double
    ) -> TakeStreamDescriptor? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let stamp = try? TakeMediaStamp.from(url: url, requireMP4: false)
        let asset = AVURLAsset(url: url)
        let rawDuration = CMTimeGetSeconds(asset.duration)
        let duration: Double? = (rawDuration.isFinite && rawDuration > 0) ? rawDuration : nil

        if mediaType == "video" {
            let videoTrack = asset.tracks(withMediaType: .video).first
            var width: Int?
            var height: Int?
            var fps: Double?
            var codec: String?
            if let videoTrack {
                let natural = videoTrack.naturalSize.applying(videoTrack.preferredTransform)
                let w = Int(abs(natural.width).rounded())
                let h = Int(abs(natural.height).rounded())
                if w > 0 && h > 0 { width = w; height = h }
                let rate = Double(videoTrack.nominalFrameRate)
                if rate.isFinite && rate > 0 { fps = (rate * 100).rounded() / 100 }
                if let desc = videoTrack.formatDescriptions.first {
                    let subType = CMFormatDescriptionGetMediaSubType(desc as! CMFormatDescription)
                    codec = fourCharCodecName(subType)
                }
            }
            return TakeStreamDescriptor(
                file: url.lastPathComponent,
                role: role,
                media_type: mediaType,
                codec: codec,
                width: width,
                height: height,
                fps: fps,
                duration_seconds: duration,
                start_offset_seconds: offset,
                media: stamp
            )
        } else {
            let audioTrack = asset.tracks(withMediaType: .audio).first
            var sampleRate: Int?
            var channels: Int?
            var codec: String?
            if let audioTrack, let desc = audioTrack.formatDescriptions.first {
                let cfDesc = desc as! CMAudioFormatDescription
                let subType = CMFormatDescriptionGetMediaSubType(cfDesc)
                codec = fourCharCodecName(subType)
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(cfDesc)?.pointee {
                    if asbd.mSampleRate > 0 { sampleRate = Int(asbd.mSampleRate.rounded()) }
                    if asbd.mChannelsPerFrame > 0 { channels = Int(asbd.mChannelsPerFrame) }
                }
            }
            return TakeStreamDescriptor(
                file: url.lastPathComponent,
                role: role,
                media_type: mediaType,
                codec: codec,
                sample_rate: sampleRate,
                channels: channels,
                duration_seconds: duration,
                start_offset_seconds: offset,
                media: stamp
            )
        }
    }

    private static func fourCharCodecName(_ code: FourCharCode) -> String {
        switch code {
        case kCMVideoCodecType_H264: return "h264"
        case kCMVideoCodecType_HEVC: return "hevc"
        case kAudioFormatLinearPCM: return "lpcm"
        case kAudioFormatMPEG4AAC: return "aac"
        default:
            let chars: [UInt8] = [
                UInt8((code >> 24) & 0xFF),
                UInt8((code >> 16) & 0xFF),
                UInt8((code >> 8) & 0xFF),
                UInt8(code & 0xFF)
            ]
            return String(bytes: chars, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
        }
    }
}
