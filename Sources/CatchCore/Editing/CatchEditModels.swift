import Foundation

// MARK: - Declarative Tella-Style Edit Graph Models

public struct CatchBackgroundStyle: Codable, Equatable, Sendable {
    public var type: String // "solid" | "gradient" | "image"
    public var value: String
    public var gradient: [String]?

    public init(type: String = "gradient", value: String = "#0F172A", gradient: [String]? = ["#0F172A", "#1E293B"]) {
        self.type = type
        self.value = value
        self.gradient = gradient
    }
}

public struct CatchFramingConfig: Codable, Equatable, Sendable {
    public var background: CatchBackgroundStyle
    public var padding: Double
    public var cornerRadius: Double
    public var shadow: Bool
    public var aspectRatio: String // "16:9" | "9:16" | "1:1" | "4:5"
    public var defaultLayout: String // "screen_with_pip" | "screen_only" | "camera_only" | "split_horizontal" | "split_vertical"
    public var cropMode: String? // "zoom_to_speaker" | "blur_pad" | "center_fill"

    public init(
        background: CatchBackgroundStyle = CatchBackgroundStyle(),
        padding: Double = 40,
        cornerRadius: Double = 20,
        shadow: Bool = true,
        aspectRatio: String = "16:9",
        defaultLayout: String = "screen_with_pip",
        cropMode: String? = nil
    ) {
        self.background = background
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.aspectRatio = aspectRatio
        self.defaultLayout = defaultLayout
        self.cropMode = cropMode
    }

    public static let validAspectRatios: Set<String> = ["16:9", "9:16", "1:1", "4:5"]
    public static let validLayouts: Set<String> = [
        "screen_with_pip", "screen_only", "camera_only", "split_horizontal", "split_vertical"
    ]
    public static let validCropModes: Set<String> = [
        "zoom_to_speaker", "blur_pad", "center_fill"
    ]
}

public struct CatchLayoutSegment: Codable, Equatable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var layout: String
    public var cameraPosition: String? // "bottom_left" | "bottom_right" | "top_left" | "top_right" | "center"
    public var cameraScale: Double?
    public var screenScale: Double?
    public var transition: String? // "cut" | "spring" | "fade"

    public init(
        id: String = "layout-\(UUID().uuidString.prefix(8))",
        start: Double,
        end: Double,
        layout: String,
        cameraPosition: String? = nil,
        cameraScale: Double? = nil,
        screenScale: Double? = nil,
        transition: String? = "spring"
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.layout = layout
        self.cameraPosition = cameraPosition
        self.cameraScale = cameraScale
        self.screenScale = screenScale
        self.transition = transition
    }
}

public struct CatchZoomEvent: Codable, Equatable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var targetX: Double // normalized 0...1
    public var targetY: Double // normalized 0...1
    public var scale: Double   // 1.05...4.0
    public var easing: String

    public init(
        id: String = "zoom-\(UUID().uuidString.prefix(8))",
        start: Double,
        end: Double,
        targetX: Double,
        targetY: Double,
        scale: Double,
        easing: String = "power2.inOut"
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.targetX = targetX
        self.targetY = targetY
        self.scale = scale
        self.easing = easing
    }
}

public struct CatchCalloutOverlay: Codable, Equatable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var text: String
    public var style: String // "pill" | "card" | "arrow" | "highlight" | "lower_third"
    public var x: Double     // normalized 0...1
    public var y: Double     // normalized 0...1
    public var accentColor: String

    public init(
        id: String = "callout-\(UUID().uuidString.prefix(8))",
        start: Double,
        end: Double,
        text: String,
        style: String = "pill",
        x: Double = 0.5,
        y: Double = 0.14,
        accentColor: String = "#0D44E8"
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.style = style
        self.x = x
        self.y = y
        self.accentColor = accentColor
    }

    public static let validStyles: Set<String> = ["pill", "card", "arrow", "highlight", "lower_third"]
}

public struct CatchCaptionConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var style: String // "karaoke" | "clean_bottom" | "bold_pop" | "minimal"
    public var position: String // "bottom" | "center" | "top"
    public var fontFamily: String
    public var fontSize: Double
    public var highlightColor: String
    public var maxWordsPerLine: Int

    public init(
        enabled: Bool = true,
        style: String = "karaoke",
        position: String = "bottom",
        fontFamily: String = "Inter, -apple-system, sans-serif",
        fontSize: Double = 46,
        highlightColor: String = "#FACC15",
        maxWordsPerLine: Int = 5
    ) {
        self.enabled = enabled
        self.style = style
        self.position = position
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.highlightColor = highlightColor
        self.maxWordsPerLine = maxWordsPerLine
    }

    public static let validStyles: Set<String> = ["karaoke", "clean_bottom", "bold_pop", "minimal"]
    public static let validPositions: Set<String> = ["bottom", "center", "top"]
}

public struct CatchMotionGraphicScene: Codable, Equatable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var template: String // "title_card" | "chapter_card" | "stat_card" | "cta_endcard" | "custom_html"
    public var title: String?
    public var subtitle: String?
    public var html: String?
    public var takeover: Bool

    public init(
        id: String = "mg-\(UUID().uuidString.prefix(8))",
        start: Double,
        end: Double,
        template: String,
        title: String? = nil,
        subtitle: String? = nil,
        html: String? = nil,
        takeover: Bool = false
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.template = template
        self.title = title
        self.subtitle = subtitle
        self.html = html
        self.takeover = takeover
    }

    public static let validTemplates: Set<String> = [
        "title_card", "chapter_card", "stat_card", "cta_endcard", "custom_html"
    ]
}

// MARK: - Word-Level Transcript & Cumulative EDL (edl-tighten + video-qa Compatible)

public struct TranscriptWord: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Double?

    public init(text: String, start: Double, end: Double, confidence: Double? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

public struct CatchTranscriptDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var engine: String
    public var language: String
    public var sourceAudioPath: String
    public var words: [TranscriptWord]

    public init(
        schemaVersion: Int = 1,
        engine: String,
        language: String = "en",
        sourceAudioPath: String,
        words: [TranscriptWord]
    ) {
        self.schemaVersion = schemaVersion
        self.engine = engine
        self.language = language
        self.sourceAudioPath = sourceAudioPath
        self.words = words
    }
}

public struct CatchEDLCut: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var origin: String // "manual" | "silence" | "filler" | "retake"
    public var reason: String?

    public init(start: Double, end: Double, origin: String = "manual", reason: String? = nil) {
        self.start = start
        self.end = end
        self.origin = origin
        self.reason = reason
    }
}

/// Compatible with `tools/video-qa/src/manifest/adapter-hyperframes.ts` (`EdlWindow`).
public struct CatchEDLWindow: Codable, Equatable, Sendable {
    public var id: String
    public var raw_start: Double
    public var raw_end: Double
    public var master_start: Double
    public var master_end: Double
    public var origin: String? // "silence" | "manual"

    public init(
        id: String,
        raw_start: Double,
        raw_end: Double,
        master_start: Double,
        master_end: Double,
        origin: String? = nil
    ) {
        self.id = id
        self.raw_start = raw_start
        self.raw_end = raw_end
        self.master_start = master_start
        self.master_end = master_end
        self.origin = origin
    }
}

/// Dual-compatible EDL JSON:
/// - `cuts` array is consumed directly by `edl-tighten/scripts/remap-transcript.py --cuts edl.json`
/// - `fps` + `windows` array is consumed directly by `tools/video-qa` `--lane hyperframes --edl edl.json`
public struct CatchEDLFile: Codable, Equatable, Sendable {
    public var fps: Double
    public var source_duration: Double
    public var output_duration: Double
    public var cuts: [CatchEDLCut]
    public var windows: [CatchEDLWindow]

    public init(
        fps: Double = 30.0,
        sourceDuration: Double,
        cuts: [CatchEDLCut] = []
    ) {
        self.fps = max(1.0, fps)
        self.source_duration = max(0.0, sourceDuration)
        let merged = Self.mergeCuts(cuts, sourceDuration: self.source_duration, fps: self.fps)
        self.cuts = merged
        let built = Self.buildWindows(from: merged, sourceDuration: self.source_duration, fps: self.fps)
        self.windows = built.windows
        self.output_duration = built.outputDuration
    }

    /// Frame-quantize cuts (shrink cut inward: round start UP, round end DOWN to protect speech onsets)
    /// and merge overlapping or adjacent cuts.
    public static func mergeCuts(_ cuts: [CatchEDLCut], sourceDuration: Double, fps: Double) -> [CatchEDLCut] {
        let clampedFps = max(1.0, fps)
        var cleaned: [CatchEDLCut] = []
        for cut in cuts {
            let rawS = max(0.0, min(cut.start, cut.end))
            let rawE = min(sourceDuration > 0 ? sourceDuration : max(cut.start, cut.end), max(cut.start, cut.end))
            let qS = ceil(rawS * clampedFps - 1e-9) / clampedFps
            let qE = floor(rawE * clampedFps + 1e-9) / clampedFps
            guard qE - qS > 1e-4 else { continue }
            cleaned.append(CatchEDLCut(
                start: (qS * 10_000).rounded() / 10_000,
                end: (qE * 10_000).rounded() / 10_000,
                origin: cut.origin,
                reason: cut.reason
            ))
        }
        cleaned.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        var merged: [CatchEDLCut] = []
        for cut in cleaned {
            if var last = merged.last, cut.start <= last.end + 0.002 {
                last.end = max(last.end, cut.end)
                if last.origin != cut.origin { last.origin = "manual" }
                if let r = cut.reason, last.reason != r {
                    last.reason = [last.reason, r].compactMap { $0 }.joined(separator: "; ")
                }
                merged[merged.count - 1] = last
            } else {
                merged.append(cut)
            }
        }
        return merged
    }

    public static func buildWindows(
        from mergedCuts: [CatchEDLCut],
        sourceDuration: Double,
        fps: Double
    ) -> (windows: [CatchEDLWindow], outputDuration: Double) {
        guard sourceDuration > 0 else { return ([], 0) }
        var windows: [CatchEDLWindow] = []
        var cursor = 0.0
        var masterCursor = 0.0
        var index = 0
        var incomingOrigin: String? = nil

        for cut in mergedCuts {
            let rawStart = max(cursor, 0.0)
            let rawEnd = min(cut.start, sourceDuration)
            if rawEnd - rawStart > 1e-4 {
                let dur = rawEnd - rawStart
                let mStart = round4(masterCursor)
                let mEnd = round4(masterCursor + dur)
                let qaOrigin: String? = incomingOrigin == "silence" ? "silence" : (incomingOrigin != nil ? "manual" : nil)
                windows.append(CatchEDLWindow(
                    id: "win-\(index)",
                    raw_start: round4(rawStart),
                    raw_end: round4(rawEnd),
                    master_start: mStart,
                    master_end: mEnd,
                    origin: qaOrigin
                ))
                masterCursor += dur
                index += 1
            }
            cursor = max(cursor, cut.end)
            incomingOrigin = cut.origin
        }

        if sourceDuration - cursor > 1e-4 {
            let dur = sourceDuration - cursor
            let qaOrigin: String? = incomingOrigin == "silence" ? "silence" : (incomingOrigin != nil ? "manual" : nil)
            windows.append(CatchEDLWindow(
                id: "win-\(index)",
                raw_start: round4(cursor),
                raw_end: round4(sourceDuration),
                master_start: round4(masterCursor),
                master_end: round4(masterCursor + dur),
                origin: qaOrigin
            ))
            masterCursor += dur
        }
        return (windows, round4(masterCursor))
    }

    /// Maps a source-time timestamp through the cumulative cut list to output time.
    public func mapSourceTimeToOutput(_ t: Double) -> Double {
        var removed = 0.0
        for cut in cuts {
            if t < cut.start - 1e-6 { break }
            if t <= cut.end + 1e-6 {
                return Self.round4(max(0.0, cut.start - removed))
            }
            removed += (cut.end - cut.start)
        }
        return Self.round4(max(0.0, t - removed))
    }

    private static func round4(_ v: Double) -> Double {
        (v * 10_000).rounded() / 10_000
    }
}

// MARK: - Project Sidecar State

public struct CatchEditStreamPaths: Codable, Equatable, Sendable {
    public var primary: String
    public var composite: String?
    public var screen: String?
    public var camera: String?
    public var mic: String?
    public var systemAudio: String?

    public init(
        primary: String,
        composite: String? = nil,
        screen: String? = nil,
        camera: String? = nil,
        mic: String? = nil,
        systemAudio: String? = nil
    ) {
        self.primary = primary
        self.composite = composite
        self.screen = screen
        self.camera = camera
        self.mic = mic
        self.systemAudio = systemAudio
    }
}

public struct CatchBrandOverlayConfig: Codable, Equatable, Sendable {
    public var primaryColor: String
    public var accentColor: String
    public var textColor: String
    public var hookHeadlineFontSize: Double
    public var logoPath: String?
    public var logoPosition: String
    public var fontFilePaths: [String]?
    public var safeZoneTop: Double
    public var safeZoneBottom: Double
    public var safeZoneLeft: Double
    public var safeZoneRight: Double

    public init(
        primaryColor: String = "#0D44E8",
        accentColor: String = "#FACC15",
        textColor: String = "#F8FAFC",
        hookHeadlineFontSize: Double = 60,
        logoPath: String? = nil,
        logoPosition: String = "top_right",
        fontFilePaths: [String]? = nil,
        safeZoneTop: Double = 0.14,
        safeZoneBottom: Double = 0.26,
        safeZoneLeft: Double = 0.06,
        safeZoneRight: Double = 0.06
    ) {
        self.primaryColor = primaryColor
        self.accentColor = accentColor
        self.textColor = textColor
        self.hookHeadlineFontSize = hookHeadlineFontSize
        self.logoPath = logoPath
        self.logoPosition = logoPosition
        self.fontFilePaths = fontFilePaths
        self.safeZoneTop = safeZoneTop
        self.safeZoneBottom = safeZoneBottom
        self.safeZoneLeft = safeZoneLeft
        self.safeZoneRight = safeZoneRight
    }
}

public struct CatchEditProjectState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var takeID: String
    public var name: String
    public var lane: String
    public var sourceTakePath: String
    public var projectDir: String
    public var fps: Double
    public var width: Int
    public var height: Int
    public var sourceDuration: Double
    public var streams: CatchEditStreamPaths
    public var framing: CatchFramingConfig
    public var layoutSegments: [CatchLayoutSegment]
    public var zooms: [CatchZoomEvent]
    public var callouts: [CatchCalloutOverlay]
    public var captions: CatchCaptionConfig
    public var motionGraphics: [CatchMotionGraphicScene]
    public var versions: [TakeEditedVersionRecord]
    public var brandKitID: String?
    public var brandOverlay: CatchBrandOverlayConfig?
    /// Where `fps` came from: `"override"` (explicitly requested), `"source"` (handoff or stream probe)
    /// or `"default"` / `nil` (legacy 30 fps fallback). Only non-override rates are repaired from source metadata.
    public var fpsSource: String? = nil
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        schemaVersion: Int = CatchEditProjectState.currentSchemaVersion,
        takeID: String,
        name: String,
        lane: String = "hyperframes",
        sourceTakePath: String,
        projectDir: String,
        fps: Double = 30.0,
        width: Int = 1920,
        height: Int = 1080,
        sourceDuration: Double,
        streams: CatchEditStreamPaths,
        framing: CatchFramingConfig = CatchFramingConfig(),
        layoutSegments: [CatchLayoutSegment] = [],
        zooms: [CatchZoomEvent] = [],
        callouts: [CatchCalloutOverlay] = [],
        captions: CatchCaptionConfig = CatchCaptionConfig(),
        motionGraphics: [CatchMotionGraphicScene] = [],
        versions: [TakeEditedVersionRecord] = [],
        brandKitID: String? = nil,
        brandOverlay: CatchBrandOverlayConfig? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.takeID = takeID
        self.name = name
        self.lane = lane
        self.sourceTakePath = sourceTakePath
        self.projectDir = projectDir
        self.fps = fps
        self.width = width
        self.height = height
        self.sourceDuration = sourceDuration
        self.streams = streams
        self.framing = framing
        self.layoutSegments = layoutSegments
        self.zooms = zooms
        self.callouts = callouts
        self.captions = captions
        self.motionGraphics = motionGraphics
        self.versions = versions
        self.brandKitID = brandKitID
        self.brandOverlay = brandOverlay
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public func jsonDictionary() -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }
}
