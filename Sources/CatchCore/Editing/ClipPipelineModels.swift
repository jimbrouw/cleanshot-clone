import Foundation

// MARK: - Podcast-to-Clips Pipeline Models

public struct ClipCandidate: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var hookText: String
    public var rawStart: Double
    public var rawEnd: Double
    public var snappedStart: Double
    public var snappedEnd: Double
    public var tightBoundaryWarning: Bool
    public var tightBoundaryNote: String?
    public var score: Double
    public var reasons: [String]
    public var approved: Bool
    public var cropMode: String? // "zoom_to_speaker" | "blur_pad" | "center_fill"
    public var aspectRatios: [String] // e.g. ["9:16"] or ["9:16", "16:9"]

    public init(
        id: String,
        title: String,
        hookText: String,
        rawStart: Double,
        rawEnd: Double,
        snappedStart: Double,
        snappedEnd: Double,
        tightBoundaryWarning: Bool = false,
        tightBoundaryNote: String? = nil,
        score: Double,
        reasons: [String] = [],
        approved: Bool = true,
        cropMode: String? = nil,
        aspectRatios: [String] = ["9:16"]
    ) {
        self.id = id
        self.title = title
        self.hookText = hookText
        self.rawStart = rawStart
        self.rawEnd = rawEnd
        self.snappedStart = snappedStart
        self.snappedEnd = snappedEnd
        self.tightBoundaryWarning = tightBoundaryWarning
        self.tightBoundaryNote = tightBoundaryNote ?? (tightBoundaryWarning ? "tight — check audio" : nil)
        self.score = score
        self.reasons = reasons
        self.approved = approved
        self.cropMode = cropMode
        self.aspectRatios = aspectRatios.isEmpty ? ["9:16"] : aspectRatios
    }

    public var durationSeconds: Double {
        max(0, snappedEnd - snappedStart)
    }
}

public struct EpisodeClipPlan: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var episodePath: String
    public var brandKitID: String?
    public var sourceFPS: Double
    public var defaultPaddingMs: Double
    public var silenceSnapWindowMs: Double
    public var clips: [ClipCandidate]
    public var cutBriefHash: String?
    public var excludedByBriefCount: Int?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        schemaVersion: Int = EpisodeClipPlan.currentSchemaVersion,
        episodePath: String,
        brandKitID: String? = nil,
        sourceFPS: Double = 30.0,
        defaultPaddingMs: Double = 120.0,
        silenceSnapWindowMs: Double = 200.0,
        clips: [ClipCandidate] = [],
        cutBriefHash: String? = nil,
        excludedByBriefCount: Int? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.episodePath = episodePath
        self.brandKitID = brandKitID
        self.sourceFPS = max(1.0, sourceFPS)
        self.defaultPaddingMs = defaultPaddingMs
        self.silenceSnapWindowMs = silenceSnapWindowMs
        self.clips = clips
        self.cutBriefHash = cutBriefHash
        self.excludedByBriefCount = excludedByBriefCount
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

public struct SnappedBoundaryResult: Codable, Equatable, Sendable {
    public let rawStart: Double
    public let rawEnd: Double
    public let snappedStart: Double
    public let snappedEnd: Double
    public let tightBoundaryWarning: Bool
    public let tightStart: Bool
    public let tightEnd: Bool
    public let note: String?

    public init(
        rawStart: Double,
        rawEnd: Double,
        snappedStart: Double,
        snappedEnd: Double,
        tightStart: Bool,
        tightEnd: Bool
    ) {
        self.rawStart = rawStart
        self.rawEnd = rawEnd
        self.snappedStart = snappedStart
        self.snappedEnd = snappedEnd
        self.tightStart = tightStart
        self.tightEnd = tightEnd
        self.tightBoundaryWarning = tightStart || tightEnd
        self.note = self.tightBoundaryWarning ? "tight — check audio" : nil
    }
}

public struct ClipRenderOutcome: Codable, Equatable, Sendable {
    public let clipID: String
    public let title: String
    public let hookText: String
    public let aspectRatio: String
    public let cropMode: String
    public let mp4Path: String
    public let srtPath: String
    public let vttPath: String
    public let qaVerdict: String
    public let qaReportPath: String?
    public let cardStillPaths: [String]
    public let blockedByQA: Bool
    public let sourceStart: Double
    public let sourceEnd: Double
    public let durationSeconds: Double?
    public let tightBoundaryWarning: Bool
    public let errorMessage: String?

    public init(
        clipID: String,
        title: String,
        hookText: String,
        aspectRatio: String,
        cropMode: String,
        mp4Path: String,
        srtPath: String,
        vttPath: String,
        qaVerdict: String,
        qaReportPath: String? = nil,
        cardStillPaths: [String] = [],
        blockedByQA: Bool,
        sourceStart: Double,
        sourceEnd: Double,
        durationSeconds: Double? = nil,
        tightBoundaryWarning: Bool = false,
        errorMessage: String? = nil
    ) {
        self.clipID = clipID
        self.title = title
        self.hookText = hookText
        self.aspectRatio = aspectRatio
        self.cropMode = cropMode
        self.mp4Path = mp4Path
        self.srtPath = srtPath
        self.vttPath = vttPath
        self.qaVerdict = qaVerdict
        self.qaReportPath = qaReportPath
        self.cardStillPaths = cardStillPaths
        self.blockedByQA = blockedByQA
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.durationSeconds = durationSeconds
        self.tightBoundaryWarning = tightBoundaryWarning
        self.errorMessage = errorMessage
    }
}

public struct ClipBatchRenderSummary: Codable, Equatable, Sendable {
    public let brandKitID: String
    public let brandKitSlug: String
    public let brandKitName: String
    public let renderedCount: Int
    public let passedCount: Int
    public let blockedByQACount: Int
    public let outcomes: [ClipRenderOutcome]
    public let renderedAt: Date

    public init(
        brandKitID: String,
        brandKitSlug: String,
        brandKitName: String,
        outcomes: [ClipRenderOutcome],
        renderedAt: Date = Date()
    ) {
        self.brandKitID = brandKitID
        self.brandKitSlug = brandKitSlug
        self.brandKitName = brandKitName
        self.outcomes = outcomes
        self.renderedCount = outcomes.count
        self.blockedByQACount = outcomes.filter(\.blockedByQA).count
        self.passedCount = outcomes.count - self.blockedByQACount
        self.renderedAt = renderedAt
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

public struct ClipRevisionLedgerEntry: Codable, Equatable, Sendable {
    public let date: String
    public let clipID: String
    public let aspectRatio: String
    public let version: String
    public let qaVerdict: String
    public let sourceInTimecode: String
    public let sourceOutTimecode: String
    public let note: String
    public let evidenceStills: [String]

    public init(
        date: String = BrandKitRule.todayISOString(),
        clipID: String,
        aspectRatio: String,
        version: String = "v1",
        qaVerdict: String,
        sourceInTimecode: String,
        sourceOutTimecode: String,
        note: String,
        evidenceStills: [String]
    ) {
        self.date = date
        self.clipID = clipID
        self.aspectRatio = aspectRatio
        self.version = version
        self.qaVerdict = qaVerdict
        self.sourceInTimecode = sourceInTimecode
        self.sourceOutTimecode = sourceOutTimecode
        self.note = note
        self.evidenceStills = evidenceStills
    }
}

public struct ClipDeliverablesBundle: Codable, Equatable, Sendable {
    public let destinationDir: String
    public let exportedClipCount: Int
    public let skippedBlockedCount: Int
    public let exportedMP4Paths: [String]
    public let exportedSRTPaths: [String]
    public let exportedVTTPaths: [String]
    public let premiereMarkdownPath: String
    public let premiereCSVPath: String
    public let revisionLedgerPath: String
    public let evidenceStillsDir: String
    public let xmlPath: String?

    public init(
        destinationDir: String,
        exportedClipCount: Int,
        skippedBlockedCount: Int,
        exportedMP4Paths: [String],
        exportedSRTPaths: [String],
        exportedVTTPaths: [String],
        premiereMarkdownPath: String,
        premiereCSVPath: String,
        revisionLedgerPath: String,
        evidenceStillsDir: String,
        xmlPath: String? = nil
    ) {
        self.destinationDir = destinationDir
        self.exportedClipCount = exportedClipCount
        self.skippedBlockedCount = skippedBlockedCount
        self.exportedMP4Paths = exportedMP4Paths
        self.exportedSRTPaths = exportedSRTPaths
        self.exportedVTTPaths = exportedVTTPaths
        self.premiereMarkdownPath = premiereMarkdownPath
        self.premiereCSVPath = premiereCSVPath
        self.revisionLedgerPath = revisionLedgerPath
        self.evidenceStillsDir = evidenceStillsDir
        self.xmlPath = xmlPath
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
