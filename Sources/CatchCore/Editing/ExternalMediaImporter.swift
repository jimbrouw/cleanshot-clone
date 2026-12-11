import AVFoundation
import CoreGraphics
import Foundation

public enum ExternalMediaImportError: LocalizedError, Equatable {
    case invalidPath(String)
    case unsupportedFormat(String)
    case fileNotFound(String)
    case unreadableMedia(String)
    case invalidTranscript(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let msg): return msg
        case .unsupportedFormat(let msg): return msg
        case .fileNotFound(let msg): return msg
        case .unreadableMedia(let msg): return msg
        case .invalidTranscript(let msg): return msg
        }
    }
}

public struct ProbedMediaInfo: Codable, Equatable, Sendable {
    public let durationSeconds: Double
    public let width: Int?
    public let height: Int?
    public let fps: Double?
    public let videoCodec: String?
    public let audioCodec: String?
    public let sampleRate: Int?
    public let channels: Int?
    public let hasVideo: Bool
    public let hasAudio: Bool

    public init(
        durationSeconds: Double,
        width: Int? = nil,
        height: Int? = nil,
        fps: Double? = nil,
        videoCodec: String? = nil,
        audioCodec: String? = nil,
        sampleRate: Int? = nil,
        channels: Int? = nil,
        hasVideo: Bool,
        hasAudio: Bool
    ) {
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
        self.fps = fps
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.sampleRate = sampleRate
        self.channels = channels
        self.hasVideo = hasVideo
        self.hasAudio = hasAudio
    }
}

public struct ExternalMediaImportResult: Sendable {
    public let sourceURL: URL
    public let title: String
    public let handoffURL: URL
    public let handoff: TakeHandoff
    public let historyItem: CaptureHistoryItem
    public let probe: ProbedMediaInfo
    public let projectDir: URL?
    public let attachedTranscriptWordCount: Int?
    public let attachedTranscriptSourcePath: String?
    public let attachedBriefSourcePath: String?
}

public enum ExternalMediaImporter {
    public static let supportedVideoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv"]
    public static let supportedAudioExtensions: Set<String> = ["wav", "m4a"]
    public static let supportedExtensions: Set<String> = supportedVideoExtensions.union(supportedAudioExtensions)
    public static let supportedTranscriptExtensions: Set<String> = ["srt", "vtt", "txt", "json"]
    public static let supportedBriefExtensions: Set<String> = ["txt", "md"]

    /// Registers an external video or audio file in place (never copying or mutating source media),
    /// writes a `<Name>.handoff.json` v2 sidecar, registers it in `HistoryStore`, and optionally
    /// attaches an existing transcript (`.srt`, `.vtt`, `.txt`, or Whisper `.json`) and/or project
    /// brief (`.txt`, `.md`) into `<Name>.catch-edit/`.
    @discardableResult
    public static func importFile(
        at url: URL,
        title: String? = nil,
        transcriptPath: String? = nil,
        briefPath: String? = nil,
        historyStore: HistoryStore = .shared,
        runtime: VideoEditingRuntime = LocalMacVideoEditingRuntime.shared,
        executor: EditCommandExecutor = ProcessEditCommandExecutor()
    ) throws -> ExternalMediaImportResult {
        let validatedURL = try validateSafeFileURL(url.path)
        let ext = validatedURL.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw ExternalMediaImportError.unsupportedFormat(
                "Unsupported media format '.\(ext)'. Supported formats: mp4, mov, m4v, mkv, wav, m4a."
            )
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: validatedURL.path) else {
            throw ExternalMediaImportError.fileNotFound("Media file not found: \(validatedURL.lastPathComponent)")
        }
        let attrs = try fm.attributesOfItem(atPath: validatedURL.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else {
            throw ExternalMediaImportError.invalidPath("Media path must be a regular file, not a directory.")
        }
        let byteSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard byteSize > 0 else {
            throw ExternalMediaImportError.unreadableMedia("Media file is empty: \(validatedURL.lastPathComponent)")
        }

        let probe = probeMedia(at: validatedURL, runtime: runtime, executor: executor)
        let isAudioOnly = supportedAudioExtensions.contains(ext) && !probe.hasVideo
        let primaryStamp = try TakeMediaStamp.from(url: validatedURL, requireMP4: false)

        let existingHandoff = try? TakeHandoffStore.read(for: validatedURL, verifyMediaStamp: false)
        let takeID = existingHandoff?.take_id ?? UUID().uuidString
        let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? validatedURL.deletingPathExtension().lastPathComponent

        let videoDesc: TakeStreamDescriptor? = isAudioOnly ? nil : TakeStreamDescriptor(
            file: validatedURL.lastPathComponent,
            role: "camera",
            media_type: "video",
            codec: probe.videoCodec,
            width: probe.width,
            height: probe.height,
            fps: probe.fps,
            duration_seconds: probe.durationSeconds > 0 ? probe.durationSeconds : nil,
            start_offset_seconds: 0.0,
            media: primaryStamp
        )

        let audioDesc: TakeStreamDescriptor? = probe.hasAudio || isAudioOnly ? TakeStreamDescriptor(
            file: validatedURL.lastPathComponent,
            role: "mic",
            media_type: "audio",
            codec: probe.audioCodec,
            sample_rate: probe.sampleRate,
            channels: probe.channels,
            duration_seconds: probe.durationSeconds > 0 ? probe.durationSeconds : nil,
            start_offset_seconds: 0.0,
            media: primaryStamp
        ) : nil

        let streams = TakeStreamsMetadata(
            composite: nil,
            screen: isAudioOnly ? nil : videoDesc,
            camera: nil,
            mic: audioDesc,
            system_audio: nil
        )
        let timing = TakeTimingMetadata(
            clock_domain: "external_import",
            shared_start_pts_seconds: nil,
            duration_seconds: probe.durationSeconds > 0 ? probe.durationSeconds : nil,
            removed_pause_seconds: 0.0,
            stream_offsets_seconds: isAudioOnly ? ["mic": 0.0] : ["screen": 0.0]
        )
        let geometry = TakeGeometryMetadata(
            display_width: probe.width,
            display_height: probe.height,
            camera_width: probe.width,
            camera_height: probe.height
        )

        var captionsMeta = existingHandoff?.captions ?? TakeHandoffStore.discoverCaptionsSidecar(for: validatedURL)
        var projectDir: URL? = nil
        var attachedWordCount: Int? = nil
        var attachedTranscriptSource: String? = nil
        var attachedBriefSource: String? = nil

        // Write initial handoff referencing the source file in place before optional project/transcript init
        var handoff = TakeHandoff(
            version: TakeHandoff.currentVersion,
            schema: TakeHandoff.schemaIdentifier,
            take_id: takeID,
            recorded_at: existingHandoff?.recorded_at ?? primaryStamp.modified,
            mp4: validatedURL.lastPathComponent,
            script: existingHandoff?.script ?? "",
            edit_notes: existingHandoff?.edit_notes ?? "",
            media: primaryStamp,
            composite_mp4: nil,
            screen_mp4: isAudioOnly ? nil : validatedURL.lastPathComponent,
            camera_mp4: nil,
            camera_resolution: (probe.width != nil && probe.height != nil) ? "\(probe.width!)×\(probe.height!)" : nil,
            mic_wav: isAudioOnly ? validatedURL.lastPathComponent : nil,
            system_audio_wav: nil,
            capture_mode: "external_import",
            camera_mode: isAudioOnly ? "audioOnly" : "externalMedia",
            streams: streams,
            timing: timing,
            geometry: geometry,
            captions: captionsMeta,
            edit_project: existingHandoff?.edit_project
        )
        try TakeHandoffStore.write(handoff, for: validatedURL)

        // Optionally attach an external transcript into <Name>.catch-edit/
        if let rawTranscriptPath = transcriptPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTranscriptPath.isEmpty {
            let txURL = try validateSafeFileURL(rawTranscriptPath)
            let txExt = txURL.pathExtension.lowercased()
            guard supportedTranscriptExtensions.contains(txExt) else {
                throw ExternalMediaImportError.invalidTranscript(
                    "Unsupported transcript format '.\(txExt)'. Supported: .srt, .vtt, .txt, .json."
                )
            }
            guard fm.fileExists(atPath: txURL.path) else {
                throw ExternalMediaImportError.invalidTranscript("Transcript file not found: \(txURL.lastPathComponent)")
            }

            let doc = try parseTranscriptFile(
                at: txURL,
                durationSeconds: max(1.0, probe.durationSeconds),
                sourceAudioPath: validatedURL.path
            )
            let engine = CatchEditEngine(runtime: runtime, executor: executor)
            let (state, _) = try engine.initEditProject(
                takeURL: validatedURL,
                fps: nil, // resolved from the source stream (exact NTSC rationals preserved)
                width: probe.width,
                height: probe.height,
                name: resolvedTitle
            )
            let dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(doc).write(to: CatchEditEngine.sourceTranscriptURL(in: dir), options: .atomic)
            try encoder.encode(doc.words).write(to: CatchEditEngine.outputTranscriptURL(in: dir), options: .atomic)

            let edl = try engine.loadOrCreateEDL(state: state, in: dir)
            try engine.regenerateComposition(state: state, edl: edl, in: dir)

            var updatedCaptions = captionsMeta ?? TakeCaptionsSidecarMetadata()
            if txExt == "srt" {
                updatedCaptions.srt = txURL.path
            }
            updatedCaptions.word_transcript_json = CatchEditEngine.sourceTranscriptURL(in: dir).path
            updatedCaptions.cue_count = doc.words.count
            captionsMeta = updatedCaptions
            handoff.captions = updatedCaptions
            handoff.edit_project = TakeEditProjectLink(
                project_dir: dir.lastPathComponent,
                current_version: existingHandoff?.edit_project?.current_version,
                versions: existingHandoff?.edit_project?.versions ?? []
            )
            try TakeHandoffStore.write(handoff, for: validatedURL)

            projectDir = dir
            attachedWordCount = doc.words.count
            attachedTranscriptSource = txURL.path
        }

        // Optionally attach a project brief (.txt / .md) into <Name>.catch-edit/project-memory.json
        if let rawBriefPath = briefPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawBriefPath.isEmpty {
            let briefURL = try validateSafeFileURL(rawBriefPath)
            let briefExt = briefURL.pathExtension.lowercased()
            guard supportedBriefExtensions.contains(briefExt) else {
                throw ExternalMediaImportError.invalidPath(
                    "Unsupported brief format '.\(briefExt)'. Supported: .txt, .md."
                )
            }
            guard fm.fileExists(atPath: briefURL.path) else {
                throw ExternalMediaImportError.fileNotFound("Brief file not found: \(briefURL.lastPathComponent)")
            }
            let briefText = try String(contentsOf: briefURL, encoding: .utf8)
            let dir: URL
            if let existingDir = projectDir {
                dir = existingDir
            } else {
                let engine = CatchEditEngine(runtime: runtime, executor: executor)
                let (state, _) = try engine.initEditProject(
                    takeURL: validatedURL,
                    fps: nil, // resolved from the source stream (exact NTSC rationals preserved)
                    width: probe.width,
                    height: probe.height,
                    name: resolvedTitle
                )
                dir = URL(fileURLWithPath: state.projectDir, isDirectory: true)
                handoff.edit_project = TakeEditProjectLink(
                    project_dir: dir.lastPathComponent,
                    current_version: existingHandoff?.edit_project?.current_version,
                    versions: existingHandoff?.edit_project?.versions ?? []
                )
                try TakeHandoffStore.write(handoff, for: validatedURL)
            }
            _ = try ProjectMemoryStore.setBrief(
                briefText,
                in: dir,
                appendImportNote: true,
                importNoteText: "Imported brief from \(briefURL.lastPathComponent).",
                source: .import
            )
            projectDir = dir
            attachedBriefSource = briefURL.path
        }

        // Register in HistoryStore without copying bytes
        let historyItem = registerInHistory(
            url: validatedURL,
            title: resolvedTitle,
            probe: probe,
            projectDir: projectDir ?? {
                let candidate = CatchEditEngine.defaultProjectDirectory(for: validatedURL)
                return fm.fileExists(atPath: candidate.path) ? candidate : nil
            }(),
            historyStore: historyStore
        )

        return ExternalMediaImportResult(
            sourceURL: validatedURL,
            title: resolvedTitle,
            handoffURL: TakeHandoffStore.handoffURL(for: validatedURL),
            handoff: handoff,
            historyItem: historyItem,
            probe: probe,
            projectDir: projectDir,
            attachedTranscriptWordCount: attachedWordCount,
            attachedTranscriptSourcePath: attachedTranscriptSource,
            attachedBriefSourcePath: attachedBriefSource
        )
    }

    // MARK: - Media Probing (AVFoundation + ffprobe fallback)

    public static func probeMedia(
        at url: URL,
        runtime: VideoEditingRuntime = LocalMacVideoEditingRuntime.shared,
        executor: EditCommandExecutor = ProcessEditCommandExecutor()
    ) -> ProbedMediaInfo {
        let asset = AVURLAsset(url: url)
        let rawDuration = CMTimeGetSeconds(asset.duration)
        var duration = (rawDuration.isFinite && rawDuration > 0) ? rawDuration : 0.0
        var width: Int?
        var height: Int?
        var fps: Double?
        var videoCodec: String?
        var audioCodec: String?
        var sampleRate: Int?
        var channels: Int?

        let videoTracks = asset.tracks(withMediaType: .video)
        let audioTracks = asset.tracks(withMediaType: .audio)
        var hasVideo = !videoTracks.isEmpty
        var hasAudio = !audioTracks.isEmpty

        if let vTrack = videoTracks.first {
            let transformed = vTrack.naturalSize.applying(vTrack.preferredTransform)
            let w = Int(abs(transformed.width).rounded())
            let h = Int(abs(transformed.height).rounded())
            if w > 0 && h > 0 { width = w; height = h }
            let rate = Double(vTrack.nominalFrameRate)
            if rate.isFinite && rate > 0 { fps = (rate * 100).rounded() / 100 }
            if let desc = vTrack.formatDescriptions.first {
                let sub = CMFormatDescriptionGetMediaSubType(desc as! CMFormatDescription)
                videoCodec = fourCCName(sub)
            }
        }
        if let aTrack = audioTracks.first, let desc = aTrack.formatDescriptions.first {
            let cfDesc = desc as! CMAudioFormatDescription
            audioCodec = fourCCName(CMFormatDescriptionGetMediaSubType(cfDesc))
            if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(cfDesc)?.pointee {
                if asbd.mSampleRate > 0 { sampleRate = Int(asbd.mSampleRate.rounded()) }
                if asbd.mChannelsPerFrame > 0 { channels = Int(asbd.mChannelsPerFrame) }
            }
        }

        // Supplement or fallback via ffprobe (essential for .mkv or unusual containers)
        let needsFFProbe = duration <= 0 || (!hasVideo && !hasAudio) || (hasVideo && (width == nil || fps == nil))
        if needsFFProbe {
            let ffprobe = runtime.resolve(.ffprobe)
            if ffprobe.isAvailable, let ffprobePath = ffprobe.path,
               let out = executor.execute(
                executable: ffprobePath,
                arguments: [
                    "-v", "error",
                    "-show_entries", "format=duration:stream=codec_type,codec_name,width,height,r_frame_rate,avg_frame_rate,sample_rate,channels",
                    "-of", "json",
                    url.path
                ],
                workingDirectory: nil,
                environment: runtime.subprocessEnvironment(),
                timeoutSeconds: 15
               ),
               out.exitCode == 0,
               let data = out.stdout.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if duration <= 0,
                   let fmt = json["format"] as? [String: Any],
                   let durStr = fmt["duration"] as? String,
                   let parsedDur = Double(durStr), parsedDur.isFinite, parsedDur > 0 {
                    duration = parsedDur
                }
                if let streams = json["streams"] as? [[String: Any]] {
                    for s in streams {
                        let cType = s["codec_type"] as? String
                        if cType == "video" {
                            hasVideo = true
                            if width == nil, let w = s["width"] as? Int, w > 0 { width = w }
                            if height == nil, let h = s["height"] as? Int, h > 0 { height = h }
                            if videoCodec == nil, let name = s["codec_name"] as? String { videoCodec = name }
                            if fps == nil, let rateStr = (s["avg_frame_rate"] as? String) ?? (s["r_frame_rate"] as? String) {
                                fps = parseFractionFPS(rateStr)
                            }
                        } else if cType == "audio" {
                            hasAudio = true
                            if audioCodec == nil, let name = s["codec_name"] as? String { audioCodec = name }
                            if sampleRate == nil, let srStr = s["sample_rate"] as? String, let sr = Int(srStr) { sampleRate = sr }
                            if channels == nil, let ch = s["channels"] as? Int { channels = ch }
                        }
                    }
                }
            }
        }

        return ProbedMediaInfo(
            durationSeconds: duration,
            width: width,
            height: height,
            fps: fps,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            sampleRate: sampleRate,
            channels: channels,
            hasVideo: hasVideo,
            hasAudio: hasAudio
        )
    }

    // MARK: - External Transcript Parsers (.srt, .vtt, .txt, Whisper .json)

    public static func parseTranscriptFile(
        at url: URL,
        durationSeconds: Double = 60.0,
        sourceAudioPath: String,
        language: String = "en"
    ) throws -> CatchTranscriptDocument {
        let data = try Data(contentsOf: url)
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "json":
            if let existing = try? JSONDecoder().decode(CatchTranscriptDocument.self, from: data), !existing.words.isEmpty {
                return existing
            }
            if let words = CatchEditEngine.parseWhisperWords(from: data), !words.isEmpty {
                return CatchTranscriptDocument(
                    engine: "imported_json",
                    language: language,
                    sourceAudioPath: sourceAudioPath,
                    words: words
                )
            }
            // Detect Catch's own `.handoff.json` metadata sidecar and either follow any linked transcript or explain clearly
            if url.lastPathComponent.lowercased().hasSuffix(".handoff.json") ||
                ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["schema"] as? String)?.hasPrefix("catch.take.handoff") == true {
                if let handoff = try? JSONDecoder().decode(TakeHandoff.self, from: data) {
                    let folder = url.deletingLastPathComponent()
                    let linkedCandidates = [
                        handoff.captions?.word_transcript_json,
                        handoff.captions?.srt,
                        handoff.captions?.catch_captions_json
                    ].compactMap { $0 }
                    for rel in linkedCandidates {
                        let linkedURL = folder.appendingPathComponent(rel)
                        if FileManager.default.fileExists(atPath: linkedURL.path),
                           let parsed = try? parseTranscriptFile(
                            at: linkedURL,
                            durationSeconds: durationSeconds,
                            sourceAudioPath: sourceAudioPath,
                            language: language
                           ) {
                            return parsed
                        }
                    }
                }
                throw ExternalMediaImportError.invalidTranscript(
                    "\(url.lastPathComponent) is Catch's take metadata file, not a transcript. Pick an .srt, .vtt, .txt, or Whisper .json transcript — or click Save & Score to auto-transcribe directly from the video's audio."
                )
            }
            throw ExternalMediaImportError.invalidTranscript("Could not parse word timestamps from JSON transcript: \(url.lastPathComponent)")

        case "srt":
            let text = String(decoding: data, as: UTF8.self)
            let words = parseSRT(text)
            guard !words.isEmpty else {
                throw ExternalMediaImportError.invalidTranscript("No subtitle cues found in SRT file: \(url.lastPathComponent)")
            }
            return CatchTranscriptDocument(
                engine: "imported_srt",
                language: language,
                sourceAudioPath: sourceAudioPath,
                words: words
            )

        case "vtt":
            let text = String(decoding: data, as: UTF8.self)
            let words = parseVTT(text)
            guard !words.isEmpty else {
                throw ExternalMediaImportError.invalidTranscript("No subtitle cues found in VTT file: \(url.lastPathComponent)")
            }
            return CatchTranscriptDocument(
                engine: "imported_vtt",
                language: language,
                sourceAudioPath: sourceAudioPath,
                words: words
            )

        case "txt":
            let text = String(decoding: data, as: UTF8.self)
            let words = parsePlainText(text, totalDuration: max(1.0, durationSeconds))
            guard !words.isEmpty else {
                throw ExternalMediaImportError.invalidTranscript("Transcript text file is empty: \(url.lastPathComponent)")
            }
            return CatchTranscriptDocument(
                engine: "imported_txt",
                language: language,
                sourceAudioPath: sourceAudioPath,
                words: words
            )

        default:
            throw ExternalMediaImportError.invalidTranscript("Unsupported transcript extension '.\(ext)'.")
        }
    }

    public static func parseSRT(_ content: String) -> [TranscriptWord] {
        parseTimedSubtitleBlocks(content)
    }

    public static func parseVTT(_ content: String) -> [TranscriptWord] {
        let stripped = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return parseTimedSubtitleBlocks(stripped)
    }

    private static func parseTimedSubtitleBlocks(_ content: String) -> [TranscriptWord] {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var cues: [CaptionCue] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.contains("-->") {
                let parts = line.components(separatedBy: "-->")
                if parts.count >= 2,
                   let start = parseTimestamp(parts[0].trimmingCharacters(in: .whitespaces)),
                   let endToken = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first,
                   let end = parseTimestamp(String(endToken)),
                   end > start {
                    i += 1
                    var textLines: [String] = []
                    while i < lines.count {
                        let t = lines[i].trimmingCharacters(in: .whitespaces)
                        if t.isEmpty { break }
                        textLines.append(stripMarkup(t))
                        i += 1
                    }
                    let combined = textLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !combined.isEmpty {
                        cues.append(CaptionCue(start: start, end: end, text: combined))
                    }
                    continue
                }
            }
            i += 1
        }
        return CatchEditEngine.expandCuesToWords(cues)
    }

    /// Parses either timestamped plain-text lines (e.g. `[00:01:23] Text` or `01:23 Text`)
    /// or plain untimed prose distributed proportionally across `totalDuration`.
    public static func parsePlainText(_ content: String, totalDuration: Double) -> [TranscriptWord] {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let tsRegex = try? NSRegularExpression(pattern: #"^\[?((?:\d{1,2}:)?\d{1,2}:\d{2}(?:[.,]\d{1,3})?)\]?\s+(.+)$"#)
        var stamped: [(time: Double, text: String)] = []
        for line in lines {
            let ns = NSRange(line.startIndex..., in: line)
            if let match = tsRegex?.firstMatch(in: line, range: ns),
               let tsRange = Range(match.range(at: 1), in: line),
               let textRange = Range(match.range(at: 2), in: line),
               let t = parseTimestamp(String(line[tsRange])) {
                let body = String(line[textRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    stamped.append((t, body))
                }
            }
        }

        if stamped.count >= 2 {
            var cues: [CaptionCue] = []
            for idx in 0..<stamped.count {
                let s = stamped[idx].time
                let nextT = idx + 1 < stamped.count ? stamped[idx + 1].time : max(s + 2.0, totalDuration)
                let e = max(s + 0.3, min(nextT, max(totalDuration, s + 0.3)))
                cues.append(CaptionCue(start: s, end: e, text: stamped[idx].text))
            }
            return CatchEditEngine.expandCuesToWords(cues)
        }

        let rawWords = normalized.split { $0.isWhitespace || $0.isNewline }.map(String.init)
        guard !rawWords.isEmpty else { return [] }
        let dur = max(Double(rawWords.count) * 0.25, totalDuration)
        let step = dur / Double(rawWords.count)
        return rawWords.enumerated().map { idx, word in
            let s = ((Double(idx) * step) * 1000).rounded() / 1000
            let e = ((Double(idx + 1) * step) * 1000).rounded() / 1000
            return TranscriptWord(text: word, start: s, end: max(s + 0.05, e))
        }
    }

    public static func parseTimestamp(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":").map(String.init)
        if parts.count == 3,
           let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) {
            return h * 3600.0 + m * 60.0 + s
        }
        if parts.count == 2,
           let m = Double(parts[0]), let s = Double(parts[1]) {
            return m * 60.0 + s
        }
        return nil
    }

    // MARK: - Helpers

    public static func validateSafeFileURL(_ rawPath: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw ExternalMediaImportError.invalidPath("File path must be a non-empty path.")
        }
        let components = (trimmed as NSString).pathComponents
        guard !components.contains("..") else {
            throw ExternalMediaImportError.invalidPath("Path traversal ('..') is not permitted.")
        }
        return URL(fileURLWithPath: trimmed).standardizedFileURL
    }

    private static func registerInHistory(
        url: URL,
        title: String,
        probe: ProbedMediaInfo,
        projectDir: URL?,
        historyStore: HistoryStore
    ) -> CaptureHistoryItem {
        let stdPath = url.standardizedFileURL.path
        let existing = historyStore.videoTakes(limit: 500)
            .first(where: { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path == stdPath })
        if var match = existing {
            match.title = title
            if let projectDir { match.projectPath = projectDir.path }
            if let w = probe.width, w > 0 { match.width = w }
            if let h = probe.height, h > 0 { match.height = h }
            historyStore.insertOrUpdate(match)
            historyStore.reload()
            return match
        }
        let fallbackSize = CGSize(width: CGFloat(probe.width ?? 640), height: CGFloat(probe.height ?? 360))
        let poster = ScreenRecordingStudio.generatePosterImage(from: url, fallbackSize: fallbackSize)
        return historyStore.recordExistingMedia(
            poster: poster,
            fileURL: url,
            title: title,
            mediaType: .video,
            projectPath: projectDir?.path
        )
    }

    private static func stripMarkup(_ line: String) -> String {
        line.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }

    private static func parseFractionFPS(_ raw: String) -> Double? {
        let parts = raw.split(separator: "/")
        if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den > 0, num > 0 {
            return ((num / den) * 100).rounded() / 100
        }
        if let val = Double(raw), val > 0 {
            return (val * 100).rounded() / 100
        }
        return nil
    }

    private static func fourCCName(_ code: FourCharCode) -> String {
        switch code {
        case kCMVideoCodecType_H264: return "h264"
        case kCMVideoCodecType_HEVC: return "hevc"
        case kAudioFormatLinearPCM: return "lpcm"
        case kAudioFormatMPEG4AAC: return "aac"
        default:
            let bytes: [UInt8] = [
                UInt8((code >> 24) & 0xFF),
                UInt8((code >> 16) & 0xFF),
                UInt8((code >> 8) & 0xFF),
                UInt8(code & 0xFF)
            ]
            return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
        }
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
