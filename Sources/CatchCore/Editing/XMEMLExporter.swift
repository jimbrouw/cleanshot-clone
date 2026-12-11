import Foundation

// MARK: - FCP7 XMEML v4 Timeline Exporter (Premiere Pro & DaVinci Resolve)

public enum XMEMLLayout: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case both
    case stringOut
    case perClip

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .both: return "Selects + Per-Clip Bin"
        case .stringOut: return "Selects String-Out"
        case .perClip: return "Per-Clip Sequences"
        }
    }

    public init?(flexibleRawValue raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "both": self = .both
        case "stringout", "string_out", "string-out": self = .stringOut
        case "perclip", "per_clip", "per-clip": self = .perClip
        default: return nil
        }
    }
}

public struct XMEMLTimebase: Equatable, Sendable {
    public let timebase: Int
    public let ntsc: Bool

    public init(fps: Double) {
        let safe = (fps.isFinite && fps > 0) ? fps : 30.0
        if abs(safe - 23.976) < 0.005 || abs(safe - (24_000.0 / 1001.0)) < 0.005 {
            self.timebase = 24
            self.ntsc = true
        } else if abs(safe - 29.97) < 0.005 || abs(safe - (30_000.0 / 1001.0)) < 0.005 {
            self.timebase = 30
            self.ntsc = true
        } else if abs(safe - 59.94) < 0.005 || abs(safe - (60_000.0 / 1001.0)) < 0.005 {
            self.timebase = 60
            self.ntsc = true
        } else {
            self.timebase = max(1, Int(safe.rounded()))
            self.ntsc = false
        }
    }

    /// True frame rate in frames per second (`timebase * 1000 / 1001` when NTSC).
    public var effectiveFPS: Double {
        ntsc ? (Double(timebase) * 1000.0 / 1001.0) : Double(timebase)
    }

    public var ntscString: String {
        ntsc ? "TRUE" : "FALSE"
    }

    /// Shared half-up frame rounding helper used identically by XMEML, Premiere CSV, and Premiere MD timecodes.
    public func frames(for seconds: Double) -> Int {
        let clamped = max(0.0, seconds.isFinite ? seconds : 0.0)
        return Int(floor(clamped * effectiveFPS + 0.5))
    }

    public static func frames(_ seconds: Double, fps: Double) -> Int {
        XMEMLTimebase(fps: fps).frames(for: seconds)
    }
}

public struct XMEMLMediaSource: Equatable, Sendable {
    public let url: URL
    public let durationSeconds: Double
    public let width: Int
    public let height: Int
    public let fps: Double
    public let hasVideo: Bool
    public let hasAudio: Bool
    public let sampleRate: Int
    public let channels: Int

    public init(
        url: URL,
        durationSeconds: Double,
        width: Int = 1920,
        height: Int = 1080,
        fps: Double = 30.0,
        hasVideo: Bool = true,
        hasAudio: Bool = true,
        sampleRate: Int = 48_000,
        channels: Int = 2
    ) {
        self.url = url.standardizedFileURL
        self.durationSeconds = max(0.0, durationSeconds.isFinite ? durationSeconds : 0.0)
        self.width = max(16, width)
        self.height = max(16, height)
        self.fps = (fps.isFinite && fps > 0) ? fps : 30.0
        self.hasVideo = hasVideo
        self.hasAudio = hasAudio
        self.sampleRate = max(8_000, sampleRate)
        self.channels = max(1, min(8, channels))
    }
}

public enum XMEMLExporter {
    /// Generates a well-formed FCP7 XML (`xmeml version="4"`) document compatible with
    /// Adobe Premiere Pro (`File -> Import`) and DaVinci Resolve (`File -> Import -> Timeline`).
    /// References source files in place without copying or mutating media.
    public static func export(
        plan: EpisodeClipPlan,
        videoSource: XMEMLMediaSource,
        audioSource: XMEMLMediaSource? = nil,
        layout: XMEMLLayout = .both,
        sequenceName: String? = nil
    ) throws -> String {
        let approvedClips = plan.clips.filter(\.approved)
        guard !approvedClips.isEmpty else {
            throw ClipPipelineError.noApprovedClips("No approved clips in clips-plan.json. Approve at least one clip before exporting XML.")
        }

        let seqBaseName: String = {
            if let provided = sequenceName?.trimmingCharacters(in: .whitespacesAndNewlines), !provided.isEmpty {
                return provided
            }
            return videoSource.url.deletingPathExtension().lastPathComponent
        }()

        let seqTimebase = XMEMLTimebase(fps: plan.sourceFPS)
        let resolvedAudioSource = audioSource ?? videoSource
        let separateAudio = resolvedAudioSource.url.standardizedFileURL != videoSource.url.standardizedFileURL

        let videoFileID = "file-1"
        let audioFileID = separateAudio ? "file-2" : "file-1"

        var declaredFiles = Set<String>()
        var clipItemCounter = 0

        func nextClipItemID(prefix: String) -> String {
            clipItemCounter += 1
            return "\(prefix)-\(clipItemCounter)"
        }

        func renderFileElement(id: String, source: XMEMLMediaSource, includeVideo: Bool, includeAudio: Bool) -> String {
            if !declaredFiles.insert(id).inserted {
                return "<file id=\"\(xmlEscape(id))\"/>"
            }
            let fileTB = XMEMLTimebase(fps: source.fps)
            let fileDurationFrames = max(1, fileTB.frames(for: source.durationSeconds))
            let pathURL = formatPathURL(for: source.url)
            let fileName = source.url.lastPathComponent

            var mediaParts: [String] = []
            if includeVideo && source.hasVideo {
                mediaParts.append("""
                    <video>
                      <samplecharacteristics>
                        <rate>
                          <timebase>\(fileTB.timebase)</timebase>
                          <ntsc>\(fileTB.ntscString)</ntsc>
                        </rate>
                        <width>\(source.width)</width>
                        <height>\(source.height)</height>
                        <anamorphic>FALSE</anamorphic>
                        <pixelaspectratio>square</pixelaspectratio>
                        <fielddominance>none</fielddominance>
                      </samplecharacteristics>
                    </video>
                """)
            }
            if includeAudio && source.hasAudio {
                mediaParts.append("""
                    <audio>
                      <samplecharacteristics>
                        <depth>16</depth>
                        <samplerate>\(source.sampleRate)</samplerate>
                      </samplecharacteristics>
                      <channelcount>\(source.channels)</channelcount>
                    </audio>
                """)
            }

            return """
                  <file id="\(xmlEscape(id))">
                    <name>\(xmlEscape(fileName))</name>
                    <pathurl>\(xmlEscape(pathURL))</pathurl>
                    <rate>
                      <timebase>\(fileTB.timebase)</timebase>
                      <ntsc>\(fileTB.ntscString)</ntsc>
                    </rate>
                    <duration>\(fileDurationFrames)</duration>
                    <timecode>
                      <rate>
                        <timebase>\(fileTB.timebase)</timebase>
                        <ntsc>\(fileTB.ntscString)</ntsc>
                      </rate>
                      <string>00:00:00:00</string>
                      <frame>0</frame>
                      <displayformat>NDF</displayformat>
                    </timecode>
                    <media>
            \(mediaParts.joined(separator: "\n"))
                    </media>
                  </file>
            """
        }

        func renderSequence(
            id seqID: String,
            name: String,
            clips: [ClipCandidate],
            gapFrames: Int
        ) -> String {
            let audioChannelCount = resolvedAudioSource.hasAudio ? min(2, max(1, resolvedAudioSource.channels)) : 0
            var videoItemsXML: [String] = []
            var audioTrackItemsXML: [[String]] = Array(repeating: [], count: audioChannelCount)
            var markersXML: [String] = []

            var timelineCursor = 0
            for (index, clip) in clips.enumerated() {
                let inFrame = seqTimebase.frames(for: clip.snappedStart)
                let rawOutFrame = seqTimebase.frames(for: clip.snappedEnd)
                let outFrame = max(inFrame + 1, rawOutFrame)
                let clipFrames = outFrame - inFrame

                let startFrame = timelineCursor
                let endFrame = startFrame + clipFrames
                let clipIndex = index + 1

                let vItemID = nextClipItemID(prefix: "clipitem-v")
                let aItemIDs = (0..<audioChannelCount).map { ch in nextClipItemID(prefix: "clipitem-a\(ch + 1)") }

                // Link entries tying V1 <-> A1 (and A2) together
                var linkEntries: [(id: String, mediaType: String, trackIndex: Int, clipIndex: Int)] = []
                if videoSource.hasVideo {
                    linkEntries.append((vItemID, "video", 1, clipIndex))
                }
                for (chIdx, aID) in aItemIDs.enumerated() {
                    linkEntries.append((aID, "audio", chIdx + 1, clipIndex))
                }

                let linksXML = linkEntries.map { link in
                    """
                          <link>
                            <linkclipref>\(xmlEscape(link.id))</linkclipref>
                            <mediatype>\(link.mediaType)</mediatype>
                            <trackindex>\(link.trackIndex)</trackindex>
                            <clipindex>\(link.clipIndex)</clipindex>
                          </link>
                    """
                }.joined(separator: "\n")

                if videoSource.hasVideo {
                    let vFileXML = renderFileElement(
                        id: videoFileID,
                        source: videoSource,
                        includeVideo: true,
                        includeAudio: !separateAudio && resolvedAudioSource.hasAudio
                    )
                    let vItem = """
                        <clipitem id="\(xmlEscape(vItemID))">
                          <name>\(xmlEscape(clip.title))</name>
                          <duration>\(clipFrames)</duration>
                          <rate>
                            <timebase>\(seqTimebase.timebase)</timebase>
                            <ntsc>\(seqTimebase.ntscString)</ntsc>
                          </rate>
                          <start>\(startFrame)</start>
                          <end>\(endFrame)</end>
                          <in>\(inFrame)</in>
                          <out>\(outFrame)</out>
                          <enabled>TRUE</enabled>
                    \(vFileXML)
                    \(linksXML)
                        </clipitem>
                    """
                    videoItemsXML.append(vItem)
                }

                for (chIdx, aID) in aItemIDs.enumerated() {
                    let aFileXML = renderFileElement(
                        id: audioFileID,
                        source: resolvedAudioSource,
                        includeVideo: !separateAudio && videoSource.hasVideo,
                        includeAudio: true
                    )
                    let aItem = """
                        <clipitem id="\(xmlEscape(aID))">
                          <name>\(xmlEscape(clip.title))</name>
                          <duration>\(clipFrames)</duration>
                          <rate>
                            <timebase>\(seqTimebase.timebase)</timebase>
                            <ntsc>\(seqTimebase.ntscString)</ntsc>
                          </rate>
                          <start>\(startFrame)</start>
                          <end>\(endFrame)</end>
                          <in>\(inFrame)</in>
                          <out>\(outFrame)</out>
                          <enabled>TRUE</enabled>
                    \(aFileXML)
                          <sourcetrack>
                            <mediatype>audio</mediatype>
                            <trackindex>\(chIdx + 1)</trackindex>
                          </sourcetrack>
                    \(linksXML)
                        </clipitem>
                    """
                    audioTrackItemsXML[chIdx].append(aItem)
                }

                // One marker per clip with title + hook/score/reasons/tight flag in comment
                let markerComment = buildMarkerComment(for: clip)
                markersXML.append("""
                      <marker>
                        <comment>\(xmlEscape(markerComment))</comment>
                        <name>\(xmlEscape(clip.title))</name>
                        <in>\(startFrame)</in>
                        <out>-1</out>
                      </marker>
                """)

                timelineCursor = endFrame
                if index < clips.count - 1 {
                    timelineCursor += gapFrames
                }
            }

            let totalDurationFrames = max(1, timelineCursor)
            // Only declare a picture track when the referenced source actually has one.
            let videoTrackXML: String = videoSource.hasVideo ? """
                    <track>
            \(videoItemsXML.joined(separator: "\n"))
                      <enabled>TRUE</enabled>
                      <locked>FALSE</locked>
                    </track>
            """ : ""
            let audioTracksBlock: String
            if audioChannelCount > 0 {
                let tracksXML = audioTrackItemsXML.enumerated().map { idx, items in
                    """
                          <track>
                    \(items.joined(separator: "\n"))
                            <enabled>TRUE</enabled>
                            <locked>FALSE</locked>
                            <outputchannelindex>\(idx + 1)</outputchannelindex>
                          </track>
                    """
                }.joined(separator: "\n")
                audioTracksBlock = """
                    <audio>
                      <numOutputChannels>\(audioChannelCount)</numOutputChannels>
                      <format>
                        <samplecharacteristics>
                          <depth>16</depth>
                          <samplerate>\(resolvedAudioSource.sampleRate)</samplerate>
                        </samplecharacteristics>
                      </format>
                \(tracksXML)
                    </audio>
                """
            } else {
                audioTracksBlock = ""
            }

            return """
              <sequence id="\(xmlEscape(seqID))">
                <name>\(xmlEscape(name))</name>
                <duration>\(totalDurationFrames)</duration>
                <rate>
                  <timebase>\(seqTimebase.timebase)</timebase>
                  <ntsc>\(seqTimebase.ntscString)</ntsc>
                </rate>
                <timecode>
                  <rate>
                    <timebase>\(seqTimebase.timebase)</timebase>
                    <ntsc>\(seqTimebase.ntscString)</ntsc>
                  </rate>
                  <string>00:00:00:00</string>
                  <frame>0</frame>
                  <displayformat>NDF</displayformat>
                </timecode>
                <media>
                  <video>
                    <format>
                      <samplecharacteristics>
                        <rate>
                          <timebase>\(seqTimebase.timebase)</timebase>
                          <ntsc>\(seqTimebase.ntscString)</ntsc>
                        </rate>
                        <width>\(videoSource.width)</width>
                        <height>\(videoSource.height)</height>
                        <anamorphic>FALSE</anamorphic>
                        <pixelaspectratio>square</pixelaspectratio>
                        <fielddominance>none</fielddominance>
                      </samplecharacteristics>
                    </format>
            \(videoTrackXML)
                  </video>
            \(audioTracksBlock)
                </media>
            \(markersXML.joined(separator: "\n"))
              </sequence>
            """
        }

        // 1-second gap between clips in string-out sequence
        let oneSecondGapFrames = seqTimebase.timebase
        var bodyChildren: [String] = []

        switch layout {
        case .stringOut:
            let seq = renderSequence(
                id: "sequence-selects",
                name: "\(seqBaseName) — Selects",
                clips: approvedClips,
                gapFrames: oneSecondGapFrames
            )
            bodyChildren.append(seq)

        case .perClip:
            var binSequences: [String] = []
            for (idx, clip) in approvedClips.enumerated() {
                binSequences.append(renderSequence(
                    id: "sequence-clip-\(idx + 1)",
                    name: "\(clip.id.uppercased()) — \(clip.title)",
                    clips: [clip],
                    gapFrames: 0
                ))
            }
            bodyChildren.append("""
              <bin>
                <name>\(xmlEscape(seqBaseName)) — Clips</name>
                <children>
            \(binSequences.joined(separator: "\n"))
                </children>
              </bin>
            """)

        case .both:
            var binSequences: [String] = []
            binSequences.append(renderSequence(
                id: "sequence-selects",
                name: "\(seqBaseName) — Selects",
                clips: approvedClips,
                gapFrames: oneSecondGapFrames
            ))
            for (idx, clip) in approvedClips.enumerated() {
                binSequences.append(renderSequence(
                    id: "sequence-clip-\(idx + 1)",
                    name: "\(clip.id.uppercased()) — \(clip.title)",
                    clips: [clip],
                    gapFrames: 0
                ))
            }
            bodyChildren.append("""
              <bin>
                <name>\(xmlEscape(seqBaseName))</name>
                <children>
            \(binSequences.joined(separator: "\n"))
                </children>
              </bin>
            """)
        }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE xmeml>
        <xmeml version="4">
          <project>
            <name>\(xmlEscape(seqBaseName))</name>
            <children>
        \(bodyChildren.joined(separator: "\n"))
            </children>
          </project>
        </xmeml>
        """
    }

    /// Formats a local POSIX file URL as Premiere/Resolve-compatible `file://localhost/...` with strict
    /// RFC 3986 ASCII percent-encoding (spaces -> `%20`, UTF-8 bytes for non-ASCII e.g. `é` -> `%C3%A9`).
    public static func formatPathURL(for url: URL) -> String {
        let rawPath = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
        let encoded = percentEncodePOSIXPath(rawPath)
        let leadingSlash = encoded.hasPrefix("/") ? encoded : "/" + encoded
        return "file://localhost" + leadingSlash
    }

    private static func percentEncodePOSIXPath(_ path: String) -> String {
        var out = String()
        out.reserveCapacity(path.utf8.count + 16)
        for byte in path.utf8 {
            let isUnreserved =
                (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x2D // -
                || byte == 0x2E // .
                || byte == 0x5F // _
                || byte == 0x7E // ~
                || byte == 0x2F // /
            if isUnreserved {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    public static func buildMarkerComment(for clip: ClipCandidate) -> String {
        var parts: [String] = []
        if !clip.hookText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Hook: \(clip.hookText)")
        }
        parts.append(String(format: "Score: %.1f", clip.score))
        if !clip.reasons.isEmpty {
            parts.append("Reasons: \(clip.reasons.joined(separator: "; "))")
        }
        if clip.tightBoundaryWarning {
            parts.append("tight — check audio")
        }
        return parts.joined(separator: " | ")
    }

    public static func xmlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
