import AppKit
import AVFoundation
import Foundation

// MARK: - Bidirectional video-review-canvas v2 Revision Ledger Models

public enum RevisionNoteStatus: String, Codable, Equatable, CaseIterable, Sendable {
    case open
    case resolved
}

public struct RevisionNoteReply: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let author: String
    public let text: String
    public let createdAt: String

    public init(
        id: String = UUID().uuidString,
        author: String = "Reviewer",
        text: String,
        createdAt: String = RevisionLedgerStore.isoNow()
    ) {
        self.id = id
        self.author = author
        self.text = text
        self.createdAt = createdAt
    }
}

public struct RevisionNoteEvidence: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let summary: String
    public let beforeVersion: String?
    public let beforeFrame: Int?
    public let beforeTime: Double?
    public let beforeImagePath: String?
    public let afterVersion: String?
    public let afterFrame: Int?
    public let afterTime: Double?
    public let afterImagePath: String?
    public let author: String
    public let createdAt: String

    public init(
        id: String = UUID().uuidString,
        summary: String,
        beforeVersion: String? = nil,
        beforeFrame: Int? = nil,
        beforeTime: Double? = nil,
        beforeImagePath: String? = nil,
        afterVersion: String? = nil,
        afterFrame: Int? = nil,
        afterTime: Double? = nil,
        afterImagePath: String? = nil,
        author: String = "Editor",
        createdAt: String = RevisionLedgerStore.isoNow()
    ) {
        self.id = id
        self.summary = summary
        self.beforeVersion = beforeVersion
        self.beforeFrame = beforeFrame
        self.beforeTime = beforeTime
        self.beforeImagePath = beforeImagePath
        self.afterVersion = afterVersion
        self.afterFrame = afterFrame
        self.afterTime = afterTime
        self.afterImagePath = afterImagePath
        self.author = author
        self.createdAt = createdAt
    }
}

public struct CanvasCommentPayload: Codable, Equatable, Sendable {
    public let version: String
    public let t: Double
    public let frame: Int
    public let fps: Double
    public let text: String
    public let author: String
    public let frameGrabPath: String?

    public init(
        version: String,
        t: Double,
        frame: Int,
        fps: Double,
        text: String,
        author: String = "Reviewer",
        frameGrabPath: String? = nil
    ) {
        self.version = version
        self.t = t
        self.frame = frame
        self.fps = fps
        self.text = text
        self.author = author
        self.frameGrabPath = frameGrabPath
    }
}

public struct CanvasCommentRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let createdAt: String
    public let data: CanvasCommentPayload

    public init(id: String = UUID().uuidString, createdAt: String = RevisionLedgerStore.isoNow(), data: CanvasCommentPayload) {
        self.id = id
        self.createdAt = createdAt
        self.data = data
    }
}

public struct CanvasEventPayload: Codable, Equatable, Sendable {
    public let commentId: String
    public let kind: String // "status" | "reply" | "evidence"
    public let status: String?
    public let text: String?
    public let author: String?
    public let summary: String?
    public let beforeVersion: String?
    public let beforeFrame: Int?
    public let beforeTime: Double?
    public let beforeImagePath: String?
    public let afterVersion: String?
    public let afterFrame: Int?
    public let afterTime: Double?
    public let afterImagePath: String?

    public init(
        commentId: String,
        kind: String,
        status: String? = nil,
        text: String? = nil,
        author: String? = nil,
        summary: String? = nil,
        beforeVersion: String? = nil,
        beforeFrame: Int? = nil,
        beforeTime: Double? = nil,
        beforeImagePath: String? = nil,
        afterVersion: String? = nil,
        afterFrame: Int? = nil,
        afterTime: Double? = nil,
        afterImagePath: String? = nil
    ) {
        self.commentId = commentId
        self.kind = kind
        self.status = status
        self.text = text
        self.author = author
        self.summary = summary
        self.beforeVersion = beforeVersion
        self.beforeFrame = beforeFrame
        self.beforeTime = beforeTime
        self.beforeImagePath = beforeImagePath
        self.afterVersion = afterVersion
        self.afterFrame = afterFrame
        self.afterTime = afterTime
        self.afterImagePath = afterImagePath
    }
}

public struct CanvasReviewEventRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let createdAt: String
    public let data: CanvasEventPayload

    public init(id: String = UUID().uuidString, createdAt: String = RevisionLedgerStore.isoNow(), data: CanvasEventPayload) {
        self.id = id
        self.createdAt = createdAt
        self.data = data
    }
}

public struct RevisionLedgerNote: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var version: String
    public var t: Double
    public var frame: Int
    public var fps: Double
    public var text: String
    public var author: String
    public var status: RevisionNoteStatus
    public var createdAt: String
    public var frameGrabPath: String?
    public var replies: [RevisionNoteReply]
    public var evidence: [RevisionNoteEvidence]

    public init(
        id: String,
        version: String,
        t: Double,
        frame: Int,
        fps: Double,
        text: String,
        author: String,
        status: RevisionNoteStatus = .open,
        createdAt: String,
        frameGrabPath: String? = nil,
        replies: [RevisionNoteReply] = [],
        evidence: [RevisionNoteEvidence] = []
    ) {
        self.id = id
        self.version = version
        self.t = t
        self.frame = frame
        self.fps = fps
        self.text = text
        self.author = author
        self.status = status
        self.createdAt = createdAt
        self.frameGrabPath = frameGrabPath
        self.replies = replies
        self.evidence = evidence
    }
}

public struct RevisionLedgerDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var exportedAt: String
    public var comments: [CanvasCommentRecord]
    public var events: [CanvasReviewEventRecord]
    public var notes: [RevisionLedgerNote]

    public init(
        schemaVersion: Int = 2,
        exportedAt: String = RevisionLedgerStore.isoNow(),
        comments: [CanvasCommentRecord] = [],
        events: [CanvasReviewEventRecord] = [],
        notes: [RevisionLedgerNote]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.comments = comments
        self.events = events
        self.notes = notes ?? RevisionLedgerStore.replay(comments: comments, events: events)
    }
}

// MARK: - Revision Ledger Store

public enum RevisionLedgerStore {
    public static func ledgerFileURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("revision-ledger.json")
    }

    public static func frameGrabsDirURL(in projectDir: URL) -> URL {
        projectDir
            .appendingPathComponent("review", isDirectory: true)
            .appendingPathComponent("frame-grabs", isDirectory: true)
    }

    public static func isoNow() -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: Date())
    }

    /// Computes exact integer frame pin matching `video-review-canvas/assets/review-model.mjs` (`framePin`).
    public static func framePin(time: Double, fps: Double, duration: Double = .infinity) -> (frame: Int, t: Double, fps: Double) {
        let safeFPS = max(1.0, fps.isFinite ? fps : 30.0)
        let safeTime = max(0.0, time.isFinite ? time : 0.0)
        let rawFrame = Int(floor(safeTime * safeFPS + 1e-6))
        let lastFrame: Int
        if duration.isFinite && duration > 0 {
            lastFrame = max(0, Int(ceil(duration * safeFPS - 1e-7)) - 1)
        } else {
            lastFrame = Int.max
        }
        let clampedFrame = min(lastFrame, max(0, rawFrame))
        return (clampedFrame, Double(clampedFrame) / safeFPS, safeFPS)
    }

    /// Replays append-only comments and reviewEvents into deterministic `RevisionLedgerNote` objects,
    /// matching `video-review-canvas/assets/review-model.mjs` (`replayReviews`).
    public static func replay(
        comments: [CanvasCommentRecord],
        events: [CanvasReviewEventRecord]
    ) -> [RevisionLedgerNote] {
        var byID: [String: RevisionLedgerNote] = [:]
        for record in comments {
            let d = record.data
            byID[record.id] = RevisionLedgerNote(
                id: record.id,
                version: d.version,
                t: d.t,
                frame: d.frame,
                fps: d.fps,
                text: d.text,
                author: d.author,
                status: .open,
                createdAt: record.createdAt,
                frameGrabPath: d.frameGrabPath,
                replies: [],
                evidence: []
            )
        }

        let sortedEvents = events.enumerated().sorted { lhs, rhs in
            if lhs.element.createdAt != rhs.element.createdAt {
                return lhs.element.createdAt < rhs.element.createdAt
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        var seenEventIDs = Set<String>()
        for event in sortedEvents {
            guard seenEventIDs.insert(event.id).inserted else { continue }
            let data = event.data
            guard var note = byID[data.commentId] else { continue }
            switch data.kind {
            case "status":
                if let rawStatus = data.status, let status = RevisionNoteStatus(rawValue: rawStatus) {
                    note.status = status
                }
            case "reply":
                if let text = data.text, !text.isEmpty {
                    note.replies.append(RevisionNoteReply(
                        id: event.id,
                        author: data.author ?? "Reviewer",
                        text: text,
                        createdAt: event.createdAt
                    ))
                }
            case "evidence":
                let summary = data.summary ?? data.text ?? "Updated render evidence"
                note.evidence.append(RevisionNoteEvidence(
                    id: event.id,
                    summary: summary,
                    beforeVersion: data.beforeVersion,
                    beforeFrame: data.beforeFrame,
                    beforeTime: data.beforeTime,
                    beforeImagePath: data.beforeImagePath,
                    afterVersion: data.afterVersion,
                    afterFrame: data.afterFrame,
                    afterTime: data.afterTime,
                    afterImagePath: data.afterImagePath,
                    author: data.author ?? "Editor",
                    createdAt: event.createdAt
                ))
            default:
                continue
            }
            byID[data.commentId] = note
        }

        return byID.values.sorted { lhs, rhs in
            if lhs.version != rhs.version { return lhs.version < rhs.version }
            if lhs.t != rhs.t { return lhs.t < rhs.t }
            return lhs.createdAt < rhs.createdAt
        }
    }

    public static func load(in projectDir: URL) -> RevisionLedgerDocument {
        let url = ledgerFileURL(in: projectDir)
        if FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url),
           let parsed = decodeFlexible(from: data) {
            return parsed
        }
        // Fallback: also check review/revision-ledger.json if present
        let reviewLedger = CatchEditEngine.reviewDirURL(in: projectDir).appendingPathComponent("revision-ledger.json")
        if FileManager.default.fileExists(atPath: reviewLedger.path),
           let data = try? Data(contentsOf: reviewLedger),
           let parsed = decodeFlexible(from: data) {
            return parsed
        }
        return RevisionLedgerDocument()
    }

    public static func save(_ document: RevisionLedgerDocument, in projectDir: URL) throws {
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        var normalized = document
        normalized.schemaVersion = 2
        normalized.exportedAt = isoNow()
        normalized.notes = replay(comments: normalized.comments, events: normalized.events)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try data.write(to: ledgerFileURL(in: projectDir), options: .atomic)

        // Mirror to review/revision-ledger.json when review directory exists so browser canvas stays in sync
        let reviewDir = CatchEditEngine.reviewDirURL(in: projectDir)
        if FileManager.default.fileExists(atPath: reviewDir.path) {
            try? data.write(to: reviewDir.appendingPathComponent("revision-ledger.json"), options: .atomic)
        }
    }

    /// Appends a new note pinned to an exact frame and persists to `revision-ledger.json`.
    @discardableResult
    public static func addNote(
        in projectDir: URL,
        version: String,
        time: Double,
        fps: Double,
        duration: Double = .infinity,
        text: String,
        author: String = "Reviewer",
        frameGrabPath: String? = nil
    ) throws -> (document: RevisionLedgerDocument, note: RevisionLedgerNote) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CatchEditError.invalidArguments("Revision note text must not be empty.")
        }
        let pin = framePin(time: time, fps: fps, duration: duration)
        var doc = load(in: projectDir)
        let record = CanvasCommentRecord(
            id: "note-\(UUID().uuidString.prefix(8).lowercased())",
            createdAt: isoNow(),
            data: CanvasCommentPayload(
                version: version,
                t: pin.t,
                frame: pin.frame,
                fps: pin.fps,
                text: trimmed,
                author: author,
                frameGrabPath: frameGrabPath
            )
        )
        doc.comments.append(record)
        doc.notes = replay(comments: doc.comments, events: doc.events)
        try save(doc, in: projectDir)
        let note = doc.notes.first(where: { $0.id == record.id }) ?? RevisionLedgerNote(
            id: record.id,
            version: version,
            t: pin.t,
            frame: pin.frame,
            fps: pin.fps,
            text: trimmed,
            author: author,
            status: .open,
            createdAt: record.createdAt,
            frameGrabPath: frameGrabPath
        )
        return (doc, note)
    }

    @discardableResult
    public static func addReply(
        in projectDir: URL,
        commentId: String,
        text: String,
        author: String = "Reviewer"
    ) throws -> RevisionLedgerDocument {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return load(in: projectDir) }
        var doc = load(in: projectDir)
        doc.events.append(CanvasReviewEventRecord(
            data: CanvasEventPayload(
                commentId: commentId,
                kind: "reply",
                text: trimmed,
                author: author
            )
        ))
        try save(doc, in: projectDir)
        return load(in: projectDir)
    }

    @discardableResult
    public static func setStatus(
        in projectDir: URL,
        commentId: String,
        status: RevisionNoteStatus,
        author: String = "Reviewer"
    ) throws -> RevisionLedgerDocument {
        var doc = load(in: projectDir)
        doc.events.append(CanvasReviewEventRecord(
            data: CanvasEventPayload(
                commentId: commentId,
                kind: "status",
                status: status.rawValue,
                author: author
            )
        ))
        try save(doc, in: projectDir)
        return load(in: projectDir)
    }

    @discardableResult
    public static func addEvidence(
        in projectDir: URL,
        commentId: String,
        summary: String,
        beforeVersion: String?,
        beforeFrame: Int?,
        beforeTime: Double?,
        beforeImagePath: String?,
        afterVersion: String?,
        afterFrame: Int?,
        afterTime: Double?,
        afterImagePath: String?,
        author: String = "Editor"
    ) throws -> RevisionLedgerDocument {
        var doc = load(in: projectDir)
        doc.events.append(CanvasReviewEventRecord(
            data: CanvasEventPayload(
                commentId: commentId,
                kind: "evidence",
                author: author,
                summary: summary,
                beforeVersion: beforeVersion,
                beforeFrame: beforeFrame,
                beforeTime: beforeTime,
                beforeImagePath: beforeImagePath,
                afterVersion: afterVersion,
                afterFrame: afterFrame,
                afterTime: afterTime,
                afterImagePath: afterImagePath
            )
        ))
        try save(doc, in: projectDir)
        return load(in: projectDir)
    }

    /// Merges an exported browser `video-review-canvas` JSON file into the project's `revision-ledger.json`
    /// without dropping any existing comments, events, or unresolved notes.
    @discardableResult
    public static func mergeExternalReviewJSON(from fileURL: URL, into projectDir: URL) throws -> RevisionLedgerDocument {
        let data = try Data(contentsOf: fileURL)
        guard let imported = decodeFlexible(from: data) else {
            throw CatchEditError.invalidArguments("Could not parse video-review-canvas JSON at \(fileURL.lastPathComponent).")
        }
        var current = load(in: projectDir)
        var existingCommentIDs = Set(current.comments.map(\.id))
        for comment in imported.comments where existingCommentIDs.insert(comment.id).inserted {
            current.comments.append(comment)
        }
        var existingEventIDs = Set(current.events.map(\.id))
        for event in imported.events where existingEventIDs.insert(event.id).inserted {
            current.events.append(event)
        }
        try save(current, in: projectDir)
        return load(in: projectDir)
    }

    /// Decodes both full `schemaVersion: 2` revision ledgers (`comments` + `events` + `notes`)
    /// and simpler `notes`-only or `comments`-only exports from `video-review-canvas`.
    public static func decodeFlexible(from data: Data) -> RevisionLedgerDocument? {
        if let strict = try? JSONDecoder().decode(RevisionLedgerDocument.self, from: data) {
            return RevisionLedgerDocument(
                schemaVersion: max(2, strict.schemaVersion),
                exportedAt: strict.exportedAt,
                comments: strict.comments,
                events: strict.events
            )
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var comments: [CanvasCommentRecord] = []
        var events: [CanvasReviewEventRecord] = []

        if let rawComments = obj["comments"] as? [[String: Any]] {
            for item in rawComments {
                let id = (item["id"] as? String) ?? UUID().uuidString
                let createdAt = (item["createdAt"] as? String) ?? isoNow()
                let payload = (item["data"] as? [String: Any]) ?? item
                guard let text = payload["text"] as? String, !text.isEmpty else { continue }
                let version = (payload["version"] as? String) ?? "v1"
                let t = (payload["t"] as? Double) ?? Double(payload["t"] as? Int ?? 0)
                let fps = (payload["fps"] as? Double) ?? Double(payload["fps"] as? Int ?? 30)
                let frame = (payload["frame"] as? Int) ?? Int((t * max(1, fps)).rounded())
                let author = (payload["author"] as? String) ?? "Reviewer"
                let grab = payload["frameGrabPath"] as? String
                comments.append(CanvasCommentRecord(
                    id: id,
                    createdAt: createdAt,
                    data: CanvasCommentPayload(version: version, t: t, frame: frame, fps: fps, text: text, author: author, frameGrabPath: grab)
                ))
            }
        }

        if let rawEvents = obj["events"] as? [[String: Any]] {
            for item in rawEvents {
                let id = (item["id"] as? String) ?? UUID().uuidString
                let createdAt = (item["createdAt"] as? String) ?? isoNow()
                let payload = (item["data"] as? [String: Any]) ?? item
                guard let commentId = payload["commentId"] as? String,
                      let kind = payload["kind"] as? String else { continue }
                events.append(CanvasReviewEventRecord(
                    id: id,
                    createdAt: createdAt,
                    data: CanvasEventPayload(
                        commentId: commentId,
                        kind: kind,
                        status: payload["status"] as? String,
                        text: payload["text"] as? String,
                        author: payload["author"] as? String,
                        summary: payload["summary"] as? String,
                        beforeVersion: payload["beforeVersion"] as? String,
                        beforeFrame: payload["beforeFrame"] as? Int,
                        beforeTime: payload["beforeTime"] as? Double,
                        beforeImagePath: payload["beforeImagePath"] as? String,
                        afterVersion: payload["afterVersion"] as? String,
                        afterFrame: payload["afterFrame"] as? Int,
                        afterTime: payload["afterTime"] as? Double,
                        afterImagePath: payload["afterImagePath"] as? String
                    )
                ))
            }
        }

        // Support notes-only exports
        if comments.isEmpty, let rawNotes = obj["notes"] as? [[String: Any]] {
            for item in rawNotes {
                let id = (item["id"] as? String) ?? UUID().uuidString
                guard let text = item["text"] as? String, !text.isEmpty else { continue }
                let version = (item["version"] as? String) ?? "v1"
                let t = (item["t"] as? Double) ?? (item["time"] as? Double) ?? 0
                let fps = (item["fps"] as? Double) ?? 30
                let frame = (item["frame"] as? Int) ?? Int((t * max(1, fps)).rounded())
                let author = (item["author"] as? String) ?? "Reviewer"
                let createdAt = (item["createdAt"] as? String) ?? isoNow()
                let grab = item["frameGrabPath"] as? String
                comments.append(CanvasCommentRecord(
                    id: id,
                    createdAt: createdAt,
                    data: CanvasCommentPayload(version: version, t: t, frame: frame, fps: fps, text: text, author: author, frameGrabPath: grab)
                ))
                if let status = item["status"] as? String, status == "resolved" {
                    events.append(CanvasReviewEventRecord(
                        id: "status-\(id)",
                        createdAt: createdAt,
                        data: CanvasEventPayload(commentId: id, kind: "status", status: "resolved", author: author)
                    ))
                }
            }
        }

        guard !comments.isEmpty || obj["comments"] != nil || obj["notes"] != nil else { return nil }
        return RevisionLedgerDocument(schemaVersion: 2, exportedAt: isoNow(), comments: comments, events: events)
    }

    /// Captures a frame-accurate PNG grab from a local video file at `seconds` into `destinationURL`.
    @discardableResult
    public static func captureFrameGrabPNG(
        from videoURL: URL,
        at seconds: Double,
        destinationURL: URL,
        maxDimension: CGFloat = 960
    ) -> Bool {
        guard FileManager.default.fileExists(atPath: videoURL.path) else { return false }
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let target = CMTime(seconds: max(0, seconds.isFinite ? seconds : 0), preferredTimescale: 600)
        var cgImage = try? generator.copyCGImage(at: target, actualTime: nil)
        if cgImage == nil {
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
            cgImage = try? generator.copyCGImage(at: target, actualTime: nil)
        }
        guard let cgImage else { return false }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try pngData.write(to: destinationURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
