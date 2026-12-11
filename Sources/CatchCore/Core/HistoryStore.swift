import Foundation
import SQLite3
import CoreGraphics

public enum CaptureMediaType: String, Codable, CaseIterable, Sendable {
    case screenshot
    case video
    case gif
}

public enum HistoryFilterTab: String, CaseIterable, Sendable {
    case all = "All"
    case screenshots = "Screenshots"
    case videos = "Videos"
    case gifs = "GIFs"
}

public struct EditedTakeVersion: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let sourceTakePath: String
    public let version: String
    public let renderedMP4Path: String
    public let projectDirPath: String
    public let qaVerdict: String?
    public let qaReportPath: String?
    public let reviewURL: String?
    public let notes: String?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        sourceTakePath: String,
        version: String,
        renderedMP4Path: String,
        projectDirPath: String,
        qaVerdict: String? = nil,
        qaReportPath: String? = nil,
        reviewURL: String? = nil,
        notes: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sourceTakePath = sourceTakePath
        self.version = version
        self.renderedMP4Path = renderedMP4Path
        self.projectDirPath = projectDirPath
        self.qaVerdict = qaVerdict
        self.qaReportPath = qaReportPath
        self.reviewURL = reviewURL
        self.notes = notes
        self.createdAt = createdAt
    }
}

public struct CaptureHistoryItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public var title: String
    public var mediaType: CaptureMediaType
    public var filePath: String
    public var projectPath: String?
    public var width: Int
    public var height: Int
    public var byteSize: Int
    public var isClosed: Bool
    public var closedAt: Date?
    public var isPinned: Bool
    public var ocrText: String?
    public var tags: [String]
    public var sourceAppName: String?
    public var sourceWindowTitle: String?
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        title: String,
        mediaType: CaptureMediaType,
        filePath: String,
        projectPath: String? = nil,
        width: Int,
        height: Int,
        byteSize: Int,
        isClosed: Bool = false,
        closedAt: Date? = nil,
        isPinned: Bool = false,
        ocrText: String? = nil,
        tags: [String] = [],
        sourceAppName: String? = nil,
        sourceWindowTitle: String? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.mediaType = mediaType
        self.filePath = filePath
        self.projectPath = projectPath
        self.width = width
        self.height = height
        self.byteSize = byteSize
        self.isClosed = isClosed
        self.closedAt = closedAt
        self.isPinned = isPinned
        self.ocrText = ocrText
        self.tags = tags
        self.sourceAppName = sourceAppName
        self.sourceWindowTitle = sourceWindowTitle
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        title = try c.decode(String.self, forKey: .title)
        mediaType = try c.decode(CaptureMediaType.self, forKey: .mediaType)
        filePath = try c.decode(String.self, forKey: .filePath)
        projectPath = try c.decodeIfPresent(String.self, forKey: .projectPath)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        byteSize = try c.decode(Int.self, forKey: .byteSize)
        isClosed = try c.decodeIfPresent(Bool.self, forKey: .isClosed) ?? false
        closedAt = try c.decodeIfPresent(Date.self, forKey: .closedAt)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        ocrText = try c.decodeIfPresent(String.self, forKey: .ocrText)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        sourceAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
        sourceWindowTitle = try c.decodeIfPresent(String.self, forKey: .sourceWindowTitle)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
    }
}

public final class HistoryStore: ObservableObject {
    public static let shared = HistoryStore()

    /// Active (non-deleted) capture history items, newest first.
    @Published public private(set) var items: [CaptureHistoryItem] = []
    /// Soft-deleted items residing in Recently Deleted, most recently deleted first.
    @Published public private(set) var deletedItems: [CaptureHistoryItem] = []

    public let rootDirectory: URL
    private let dbURL: URL
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.catchapp.historystore")
    /// Snapshot generation, incremented on `queue` each time the database is read for a reload.
    private var snapshotGeneration: UInt64 = 0
    /// Newest generation published to `items` / `deletedItems` (main thread only).
    private var publishedGeneration: UInt64 = 0
    /// Test hook: lets a test hold a background reload's main-queue publication.
    var backgroundPublishInterceptor: ((@escaping () -> Void) -> Void)?

    public init(rootDirectory: URL? = nil) {
        let defaultRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Catch", isDirectory: true)
            .appendingPathComponent("History", isDirectory: true)
        self.rootDirectory = rootDirectory ?? defaultRoot
        try? FileManager.default.createDirectory(at: self.rootDirectory, withIntermediateDirectories: true)
        self.dbURL = self.rootDirectory.appendingPathComponent("history.sqlite")
        openDatabase()
        createTableIfNeeded()
        reload()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func openDatabase() {
        sqlite3_open(dbURL.path, &db)
    }

    private func createTableIfNeeded() {
        let sql = """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;

        CREATE TABLE IF NOT EXISTS history_items (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            title TEXT NOT NULL,
            media_type TEXT NOT NULL,
            file_path TEXT NOT NULL,
            project_path TEXT,
            width INTEGER NOT NULL,
            height INTEGER NOT NULL,
            byte_size INTEGER NOT NULL,
            is_closed INTEGER NOT NULL DEFAULT 0,
            closed_at REAL,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            pin_order INTEGER,
            ocr_text TEXT,
            text_extracted_at REAL
        );

        -- Separated folded search table & pending folding queue recovered from
        -- `RaycastDesktopApp` (`screenshots.db`, data.darwin-arm64.node @ 0x1a724f5..0x1a72efe).
        CREATE TABLE IF NOT EXISTS entries_search (
            id TEXT PRIMARY KEY,
            name_search TEXT NOT NULL,
            text_search TEXT
        );

        CREATE TABLE IF NOT EXISTS entries_search_pending (
            id TEXT PRIMARY KEY
        );

        CREATE INDEX IF NOT EXISTS idx_history_search_keys
            ON history_items(is_pinned, pin_order, id, created_at, media_type);

        CREATE TRIGGER IF NOT EXISTS entries_search_after_delete
            AFTER DELETE ON history_items
        BEGIN
            DELETE FROM entries_search WHERE id = OLD.id;
            DELETE FROM entries_search_pending WHERE id = OLD.id;
        END;

        CREATE TABLE IF NOT EXISTS edited_versions (
            id TEXT PRIMARY KEY,
            source_take_path TEXT NOT NULL,
            version TEXT NOT NULL,
            rendered_mp4_path TEXT NOT NULL,
            project_dir_path TEXT NOT NULL,
            qa_verdict TEXT,
            qa_report_path TEXT,
            review_url TEXT,
            notes TEXT,
            created_at REAL NOT NULL,
            UNIQUE(source_take_path, version)
        );

        CREATE INDEX IF NOT EXISTS idx_edited_versions_source
            ON edited_versions(source_take_path, created_at DESC);
        """
        queue.sync {
            var errMsg: UnsafeMutablePointer<CChar>?
            sqlite3_exec(db, sql, nil, nil, &errMsg)
            if let errMsg { sqlite3_free(errMsg) }

            // Idempotent column migration for existing databases
            var existingCols = Set<String>()
            var infoStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA table_info(history_items);", -1, &infoStmt, nil) == SQLITE_OK {
                while sqlite3_step(infoStmt) == SQLITE_ROW {
                    if let nameCStr = sqlite3_column_text(infoStmt, 1) {
                        existingCols.insert(String(cString: nameCStr))
                    }
                }
            }
            sqlite3_finalize(infoStmt)

            let migrations: [(String, String)] = [
                ("is_pinned", "ALTER TABLE history_items ADD COLUMN is_pinned INTEGER NOT NULL DEFAULT 0;"),
                ("pin_order", "ALTER TABLE history_items ADD COLUMN pin_order INTEGER;"),
                ("ocr_text", "ALTER TABLE history_items ADD COLUMN ocr_text TEXT;"),
                ("text_extracted_at", "ALTER TABLE history_items ADD COLUMN text_extracted_at REAL;"),
                ("tags_json", "ALTER TABLE history_items ADD COLUMN tags_json TEXT;"),
                ("source_app", "ALTER TABLE history_items ADD COLUMN source_app TEXT;"),
                ("source_window", "ALTER TABLE history_items ADD COLUMN source_window TEXT;"),
                ("deleted_at", "ALTER TABLE history_items ADD COLUMN deleted_at REAL;")
            ]
            for (col, ddl) in migrations where !existingCols.contains(col) {
                var err: UnsafeMutablePointer<CChar>?
                sqlite3_exec(db, ddl, nil, nil, &err)
                if let err { sqlite3_free(err) }
            }
        }
    }

    @discardableResult
    public func recordCapture(
        image: CGImage,
        imageData: Data,
        title: String,
        mediaType: CaptureMediaType = .screenshot,
        fileExtension: String = "png",
        documentState: AnnotationDocumentState? = nil,
        createdAt: Date = Date(),
        sourceAppName: String? = nil,
        sourceWindowTitle: String? = nil
    ) -> CaptureHistoryItem {
        let id = UUID()
        let itemDir = rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true)

        let fileURL = itemDir.appendingPathComponent("capture.\(fileExtension)")
        try? imageData.write(to: fileURL)

        var projectPath: String? = nil
        if let documentState {
            let projURL = itemDir.appendingPathComponent("Project.catch")
            let doc = CatchDocument(baseImage: image, state: documentState)
            try? doc.save(to: projURL)
            projectPath = projURL.path
        }

        let item = CaptureHistoryItem(
            id: id,
            createdAt: createdAt,
            title: title,
            mediaType: mediaType,
            filePath: fileURL.path,
            projectPath: projectPath,
            width: image.width,
            height: image.height,
            byteSize: imageData.count,
            isClosed: false,
            closedAt: nil,
            sourceAppName: sourceAppName,
            sourceWindowTitle: sourceWindowTitle
        )
        insertOrUpdate(item)
        reload()
        return item
    }

    /// Records an already-finalized media file on disk without copying its bytes into memory.
    @discardableResult
    public func recordExistingMedia(
        poster: CGImage,
        fileURL: URL,
        title: String,
        mediaType: CaptureMediaType = .video,
        projectPath: String? = nil,
        createdAt: Date = Date()
    ) -> CaptureHistoryItem {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size64 = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let byteSize = Int(min(Int64(Int32.max), max(0, size64)))
        let item = CaptureHistoryItem(
            id: UUID(),
            createdAt: createdAt,
            title: title,
            mediaType: mediaType,
            filePath: fileURL.path,
            projectPath: projectPath,
            width: poster.width,
            height: poster.height,
            byteSize: byteSize,
            isClosed: false,
            closedAt: nil
        )
        insertOrUpdate(item)
        reload()
        return item
    }

    @discardableResult
    public func recordEditedVersion(
        _ version: EditedTakeVersion,
        registerInHistory: Bool = true
    ) -> (EditedTakeVersion, CaptureHistoryItem?) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let stdSource = URL(fileURLWithPath: version.sourceTakePath).standardizedFileURL.path
        let stdRendered = URL(fileURLWithPath: version.renderedMP4Path).standardizedFileURL.path
        let stdProject = URL(fileURLWithPath: version.projectDirPath).standardizedFileURL.path

        let normalized = EditedTakeVersion(
            id: version.id,
            sourceTakePath: stdSource,
            version: version.version,
            renderedMP4Path: stdRendered,
            projectDirPath: stdProject,
            qaVerdict: version.qaVerdict,
            qaReportPath: version.qaReportPath,
            reviewURL: version.reviewURL,
            notes: version.notes,
            createdAt: version.createdAt
        )

        queue.sync {
            let sql = """
            INSERT OR REPLACE INTO edited_versions
            (id, source_take_path, version, rendered_mp4_path, project_dir_path, qa_verdict, qa_report_path, review_url, notes, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, normalized.id.uuidString, -1, transient)
            sqlite3_bind_text(stmt, 2, normalized.sourceTakePath, -1, transient)
            sqlite3_bind_text(stmt, 3, normalized.version, -1, transient)
            sqlite3_bind_text(stmt, 4, normalized.renderedMP4Path, -1, transient)
            sqlite3_bind_text(stmt, 5, normalized.projectDirPath, -1, transient)
            if let v = normalized.qaVerdict { sqlite3_bind_text(stmt, 6, v, -1, transient) } else { sqlite3_bind_null(stmt, 6) }
            if let v = normalized.qaReportPath { sqlite3_bind_text(stmt, 7, v, -1, transient) } else { sqlite3_bind_null(stmt, 7) }
            if let v = normalized.reviewURL { sqlite3_bind_text(stmt, 8, v, -1, transient) } else { sqlite3_bind_null(stmt, 8) }
            if let v = normalized.notes { sqlite3_bind_text(stmt, 9, v, -1, transient) } else { sqlite3_bind_null(stmt, 9) }
            sqlite3_bind_double(stmt, 10, normalized.createdAt.timeIntervalSince1970)
            sqlite3_step(stmt)
        }

        var historyItem: CaptureHistoryItem? = nil
        if registerInHistory {
            let renderedURL = URL(fileURLWithPath: stdRendered)
            let sourceName = URL(fileURLWithPath: stdSource).deletingPathExtension().lastPathComponent
            let poster = ScreenRecordingStudio.generatePosterImage(from: renderedURL, fallbackSize: CGSize(width: 640, height: 360))
            historyItem = recordExistingMedia(
                poster: poster,
                fileURL: renderedURL,
                title: "\(sourceName) [\(normalized.version)]",
                mediaType: .video,
                projectPath: stdProject,
                createdAt: normalized.createdAt
            )
        }
        return (normalized, historyItem)
    }

    public func editedVersions(forSourceTakePath sourcePath: String) -> [EditedTakeVersion] {
        let stdSource = URL(fileURLWithPath: sourcePath).standardizedFileURL.path
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var results: [EditedTakeVersion] = []
        queue.sync {
            let sql = """
            SELECT id, source_take_path, version, rendered_mp4_path, project_dir_path, qa_verdict, qa_report_path, review_url, notes, created_at
            FROM edited_versions
            WHERE source_take_path = ?
            ORDER BY created_at ASC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, stdSource, -1, transient)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idStr = sqlite3_column_text(stmt, 0),
                      let id = UUID(uuidString: String(cString: idStr)),
                      let srcStr = sqlite3_column_text(stmt, 1),
                      let verStr = sqlite3_column_text(stmt, 2),
                      let mp4Str = sqlite3_column_text(stmt, 3),
                      let projStr = sqlite3_column_text(stmt, 4) else { continue }
                let qaVerdict = sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(stmt, 5))
                let qaReport = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(stmt, 6))
                let reviewURL = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(stmt, 7))
                let notes = sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(stmt, 8))
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
                results.append(EditedTakeVersion(
                    id: id,
                    sourceTakePath: String(cString: srcStr),
                    version: String(cString: verStr),
                    renderedMP4Path: String(cString: mp4Str),
                    projectDirPath: String(cString: projStr),
                    qaVerdict: qaVerdict,
                    qaReportPath: qaReport,
                    reviewURL: reviewURL,
                    notes: notes,
                    createdAt: createdAt
                ))
            }
        }
        return results
    }

    private static let selectHistoryColumns = """
        id, created_at, title, media_type, file_path, project_path, width, height, byte_size,
        is_closed, closed_at, is_pinned, ocr_text, tags_json, source_app, source_window, deleted_at
        """

    public func videoTakes(limit: Int = 50) -> [CaptureHistoryItem] {
        var loaded: [CaptureHistoryItem] = []
        queue.sync {
            let sql = """
            SELECT \(Self.selectHistoryColumns)
            FROM history_items
            WHERE media_type = 'video' AND deleted_at IS NULL
            ORDER BY created_at DESC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(max(1, min(500, limit))))
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let item = readRow(stmt) {
                    loaded.append(item)
                }
            }
        }
        return loaded
    }

    public func insertOrUpdate(_ item: CaptureHistoryItem) {
        let sql = """
        INSERT OR REPLACE INTO history_items
        (id, created_at, title, media_type, file_path, project_path, width, height, byte_size, is_closed, closed_at, is_pinned, ocr_text, tags_json, source_app, source_window, deleted_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }

            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, transient)
            sqlite3_bind_double(stmt, 2, item.createdAt.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 3, item.title, -1, transient)
            sqlite3_bind_text(stmt, 4, item.mediaType.rawValue, -1, transient)
            sqlite3_bind_text(stmt, 5, item.filePath, -1, transient)
            if let projectPath = item.projectPath {
                sqlite3_bind_text(stmt, 6, projectPath, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 6)
            }
            sqlite3_bind_int(stmt, 7, Int32(item.width))
            sqlite3_bind_int(stmt, 8, Int32(item.height))
            sqlite3_bind_int(stmt, 9, Int32(item.byteSize))
            sqlite3_bind_int(stmt, 10, item.isClosed ? 1 : 0)
            if let closedAt = item.closedAt {
                sqlite3_bind_double(stmt, 11, closedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 11)
            }
            sqlite3_bind_int(stmt, 12, item.isPinned ? 1 : 0)
            if let ocrText = item.ocrText {
                sqlite3_bind_text(stmt, 13, ocrText, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 13)
            }
            if !item.tags.isEmpty,
               let data = try? JSONEncoder().encode(item.tags),
               let json = String(data: data, encoding: .utf8) {
                sqlite3_bind_text(stmt, 14, json, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 14)
            }
            if let sourceApp = item.sourceAppName {
                sqlite3_bind_text(stmt, 15, sourceApp, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 15)
            }
            if let sourceWindow = item.sourceWindowTitle {
                sqlite3_bind_text(stmt, 16, sourceWindow, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 16)
            }
            if let deletedAt = item.deletedAt {
                sqlite3_bind_double(stmt, 17, deletedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 17)
            }
            sqlite3_step(stmt)
        }
    }

    public func markClosed(id: UUID, at date: Date = Date()) {
        queue.sync {
            let sql = "UPDATE history_items SET is_closed = 1, closed_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, id.uuidString, -1, transient)
            sqlite3_step(stmt)
        }
        reload()
    }

    @discardableResult
    public func restoreMostRecentlyClosed() -> CaptureHistoryItem? {
        var found: CaptureHistoryItem?
        queue.sync {
            let sql = """
            SELECT \(Self.selectHistoryColumns)
            FROM history_items
            WHERE is_closed = 1 AND deleted_at IS NULL
            ORDER BY closed_at DESC, created_at DESC
            LIMIT 1;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                found = readRow(stmt)
            }
        }
        if var item = found {
            item.isClosed = false
            item.closedAt = nil
            insertOrUpdate(item)
            reload()
            return item
        }
        return nil
    }

    public func updateOCRText(for id: UUID, text: String) {
        let now = Date().timeIntervalSince1970
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        queue.sync {
            let updateSQL = "UPDATE history_items SET ocr_text = ?, text_extracted_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, updateSQL, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, text, -1, transient)
                sqlite3_bind_double(stmt, 2, now)
                sqlite3_bind_text(stmt, 3, id.uuidString, -1, transient)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)

            let enqueueSQL = "INSERT OR IGNORE INTO entries_search_pending (id) VALUES (?);"
            var qStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, enqueueSQL, -1, &qStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(qStmt, 1, id.uuidString, -1, transient)
                sqlite3_step(qStmt)
            }
            sqlite3_finalize(qStmt)
        }
        reload()
    }

    public func setPinned(_ pinned: Bool, ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        queue.sync {
            let sql = "UPDATE history_items SET is_pinned = ? WHERE id = ?;"
            for id in ids {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_int(stmt, 1, pinned ? 1 : 0)
                    sqlite3_bind_text(stmt, 2, id.uuidString, -1, transient)
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            }
        }
        reload()
    }

    public func togglePin(id: UUID) {
        let currentlyPinned = items.first(where: { $0.id == id })?.isPinned ?? false
        setPinned(!currentlyPinned, ids: [id])
    }

    public func renameItem(id: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        queue.sync {
            let sql = "UPDATE history_items SET title = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, trimmed, -1, transient)
                sqlite3_bind_text(stmt, 2, id.uuidString, -1, transient)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)

            let enqueueSQL = "INSERT OR IGNORE INTO entries_search_pending (id) VALUES (?);"
            var qStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, enqueueSQL, -1, &qStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(qStmt, 1, id.uuidString, -1, transient)
                sqlite3_step(qStmt)
            }
            sqlite3_finalize(qStmt)
        }
        reload()
    }

    public func addTag(_ tag: String, to id: UUID) {
        let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        guard var item = (items + deletedItems).first(where: { $0.id == id }) else { return }
        if !item.tags.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
            item.tags.append(normalized)
            insertOrUpdate(item)
            reload()
        }
    }

    public func removeTag(_ tag: String, from id: UUID) {
        guard var item = (items + deletedItems).first(where: { $0.id == id }) else { return }
        item.tags.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
        insertOrUpdate(item)
        reload()
    }

    public func moveToRecentlyDeleted(ids: [UUID], at date: Date = Date()) {
        guard !ids.isEmpty else { return }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let ts = date.timeIntervalSince1970
        queue.sync {
            let sql = "UPDATE history_items SET deleted_at = ? WHERE id = ?;"
            for id in ids {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_double(stmt, 1, ts)
                    sqlite3_bind_text(stmt, 2, id.uuidString, -1, transient)
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            }
        }
        reload()
    }

    /// Restores soft-deleted rows and returns the IDs that were actually restored
    /// (rows that were purged or pruned in the meantime are skipped).
    @discardableResult
    public func restoreFromRecentlyDeleted(ids: [UUID]) -> [UUID] {
        guard !ids.isEmpty else { return [] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var restored: [UUID] = []
        queue.sync {
            let sql = "UPDATE history_items SET deleted_at = NULL WHERE id = ? AND deleted_at IS NOT NULL;"
            for id in ids {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(stmt, 1, id.uuidString, -1, transient)
                    if sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) > 0 {
                        restored.append(id)
                    }
                }
                sqlite3_finalize(stmt)
            }
        }
        reload()
        return restored
    }

    /// A cheap fingerprint of every file `transcriptText(for:)` may read, so caches can tell when a
    /// transcript was attached, replaced or removed even though the raw media never changes.
    public static func transcriptSourceSignature(for item: CaptureHistoryItem) -> String {
        let fileURL = URL(fileURLWithPath: item.filePath)
        let projectDir: URL = {
            if let projectPath = item.projectPath, !projectPath.isEmpty {
                return URL(fileURLWithPath: projectPath, isDirectory: true)
            }
            return CatchEditEngine.defaultProjectDirectory(for: fileURL)
        }()
        let candidates = [
            CatchEditEngine.outputTranscriptURL(in: projectDir),
            CatchEditEngine.sourceTranscriptURL(in: projectDir),
            TakeCaptions.sidecar(for: fileURL)
        ]
        let parts = candidates.map { url -> String in
            var st = stat()
            guard stat(url.path, &st) == 0 else { return "-" }
            return "\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec):\(st.st_ino)"
        }
        return projectDir.path + "|" + parts.joined(separator: "|")
    }

    public func emptyRecentlyDeleted() {
        let ids = deletedItems.map(\.id)
        for id in ids {
            deleteItem(id: id)
        }
    }

    /// Reads the transcript text for a video history item from its `.catch-edit/transcript.*.json`
    /// or sibling `.catch-captions.json` sidecar without mutating any files.
    public static func transcriptText(for item: CaptureHistoryItem) -> String? {
        guard item.mediaType == .video else { return nil }
        let fileURL = URL(fileURLWithPath: item.filePath)
        let projectDir: URL = {
            if let projectPath = item.projectPath, !projectPath.isEmpty {
                return URL(fileURLWithPath: projectPath, isDirectory: true)
            }
            return CatchEditEngine.defaultProjectDirectory(for: fileURL)
        }()

        let transcriptCandidates = [
            CatchEditEngine.outputTranscriptURL(in: projectDir),
            CatchEditEngine.sourceTranscriptURL(in: projectDir)
        ]
        for candidate in transcriptCandidates {
            if let data = try? Data(contentsOf: candidate),
               let doc = try? JSONDecoder().decode(CatchTranscriptDocument.self, from: data) {
                let words = doc.words.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { return words }
            }
        }

        if let cues = TakeCaptions.load(for: fileURL), !cues.isEmpty {
            let joined = cues.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { return joined }
        }

        return nil
    }

    public func pendingFoldCount() -> Int {
        var count = 0
        queue.sync {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM entries_search_pending;", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW {
                    count = Int(sqlite3_column_int(stmt, 0))
                }
            }
            sqlite3_finalize(stmt)
        }
        return count
    }

    public func flushPendingSearchFolding() {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        queue.sync {
            var pending: [(id: String, title: String, ocr: String?)] = []
            let fetchSQL = """
            SELECT h.id, h.title, h.ocr_text
            FROM entries_search_pending p
            JOIN history_items h ON h.id = p.id;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, fetchSQL, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let idCStr = sqlite3_column_text(stmt, 0),
                          let titleCStr = sqlite3_column_text(stmt, 1) else { continue }
                    let ocr = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
                    pending.append((String(cString: idCStr), String(cString: titleCStr), ocr))
                }
            }
            sqlite3_finalize(stmt)

            for row in pending {
                let nameFold = row.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                let textFold = row.ocr?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)

                var upsertStmt: OpaquePointer?
                let upsertSQL = "INSERT OR REPLACE INTO entries_search (id, name_search, text_search) VALUES (?, ?, ?);"
                if sqlite3_prepare_v2(db, upsertSQL, -1, &upsertStmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(upsertStmt, 1, row.id, -1, transient)
                    sqlite3_bind_text(upsertStmt, 2, nameFold, -1, transient)
                    if let textFold {
                        sqlite3_bind_text(upsertStmt, 3, textFold, -1, transient)
                    } else {
                        sqlite3_bind_null(upsertStmt, 3)
                    }
                    sqlite3_step(upsertStmt)
                }
                sqlite3_finalize(upsertStmt)

                var delStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "DELETE FROM entries_search_pending WHERE id = ?;", -1, &delStmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(delStmt, 1, row.id, -1, transient)
                    sqlite3_step(delStmt)
                }
                sqlite3_finalize(delStmt)
            }
        }
    }

    public func filteredItems(tab: HistoryFilterTab, query: String = "") -> [CaptureHistoryItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var matchingIDs: Set<UUID>?

        if !trimmed.isEmpty {
            let folded = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let likePattern = "%\(folded)%"
            let rawPattern = "%\(trimmed)%"
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            var found = Set<UUID>()
            queue.sync {
                // Query folded `entries_search` + pending raw `history_items` fallback (`0x1a724f5`)
                let sql = """
                SELECT id FROM entries_search
                WHERE name_search LIKE ? OR (text_search IS NOT NULL AND text_search LIKE ?)
                UNION
                SELECT h.id FROM entries_search_pending p
                JOIN history_items h ON h.id = p.id
                WHERE h.title LIKE ? OR (h.ocr_text IS NOT NULL AND h.ocr_text LIKE ?);
                """
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(stmt, 1, likePattern, -1, transient)
                    sqlite3_bind_text(stmt, 2, likePattern, -1, transient)
                    sqlite3_bind_text(stmt, 3, rawPattern, -1, transient)
                    sqlite3_bind_text(stmt, 4, rawPattern, -1, transient)
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        if let cStr = sqlite3_column_text(stmt, 0),
                           let uuid = UUID(uuidString: String(cString: cStr)) {
                            found.insert(uuid)
                        }
                    }
                }
                sqlite3_finalize(stmt)
            }
            matchingIDs = found
        }

        return items.filter { item in
            let tabMatches: Bool = {
                switch tab {
                case .all: return true
                case .screenshots: return item.mediaType == .screenshot
                case .videos: return item.mediaType == .video
                case .gifs: return item.mediaType == .gif
                }
            }()
            if !tabMatches { return false }
            guard !trimmed.isEmpty else { return true }
            if let matchingIDs, matchingIDs.contains(item.id) {
                return true
            }
            return item.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .contains(trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))
        }
    }

    public func deleteItem(id: UUID) {
        queue.sync {
            let sql = "DELETE FROM history_items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, transient)
            sqlite3_step(stmt)
        }
        let itemDir = rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: itemDir)
        reload()
    }

    @discardableResult
    public func pruneExpiredItems(retention: HistoryRetentionDuration, now: Date = Date()) -> Int {
        let cutoff = now.addingTimeInterval(-retention.timeInterval).timeIntervalSince1970
        var expiredIds: [UUID] = []
        queue.sync {
            let selectSQL = "SELECT id FROM history_items WHERE created_at < ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, cutoff)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let cStr = sqlite3_column_text(stmt, 0),
                       let uuid = UUID(uuidString: String(cString: cStr)) {
                        expiredIds.append(uuid)
                    }
                }
            }
            sqlite3_finalize(stmt)

            let deleteSQL = "DELETE FROM history_items WHERE created_at < ?;"
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, deleteSQL, -1, &delStmt, nil) == SQLITE_OK {
                sqlite3_bind_double(delStmt, 1, cutoff)
                sqlite3_step(delStmt)
            }
            sqlite3_finalize(delStmt)
        }
        for id in expiredIds {
            let itemDir = rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
            try? FileManager.default.removeItem(at: itemDir)
        }
        reload()
        return expiredIds.count
    }

    public func reload() {
        var loadedActive: [CaptureHistoryItem] = []
        var loadedDeleted: [CaptureHistoryItem] = []
        var generation: UInt64 = 0
        queue.sync {
            snapshotGeneration &+= 1
            generation = snapshotGeneration
            let sql = """
            SELECT \(Self.selectHistoryColumns)
            FROM history_items
            ORDER BY created_at DESC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let item = readRow(stmt) {
                    if item.deletedAt != nil {
                        loadedDeleted.append(item)
                    } else {
                        loadedActive.append(item)
                    }
                }
            }
        }
        loadedDeleted.sort { ($0.deletedAt ?? $0.createdAt) > ($1.deletedAt ?? $1.createdAt) }
        let active = loadedActive
        let deleted = loadedDeleted
        if Thread.isMainThread {
            publishSnapshot(generation: generation, active: active, deleted: deleted)
        } else {
            let publish: () -> Void = { [weak self] in
                _ = self?.publishSnapshot(generation: generation, active: active, deleted: deleted)
            }
            if let interceptor = backgroundPublishInterceptor {
                interceptor { DispatchQueue.main.async(execute: publish) }
            } else {
                DispatchQueue.main.async(execute: publish)
            }
        }
    }

    /// Publishes a snapshot only if it is newer than the last one published, so a background
    /// reload that reaches the main queue late can never overwrite a newer committed state.
    @discardableResult
    func publishSnapshot(generation: UInt64, active: [CaptureHistoryItem], deleted: [CaptureHistoryItem]) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard generation > publishedGeneration else { return false }
        publishedGeneration = generation
        items = active
        deletedItems = deleted
        return true
    }

    private func readRow(_ stmt: OpaquePointer?) -> CaptureHistoryItem? {
        guard let stmt,
              let idCStr = sqlite3_column_text(stmt, 0),
              let id = UUID(uuidString: String(cString: idCStr)),
              let titleCStr = sqlite3_column_text(stmt, 2),
              let typeCStr = sqlite3_column_text(stmt, 3),
              let pathCStr = sqlite3_column_text(stmt, 4) else {
            return nil
        }

        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
        let title = String(cString: titleCStr)
        let mediaType = CaptureMediaType(rawValue: String(cString: typeCStr)) ?? .screenshot
        let filePath = String(cString: pathCStr)
        let projectPath: String? = sqlite3_column_type(stmt, 5) == SQLITE_NULL
            ? nil
            : String(cString: sqlite3_column_text(stmt, 5))
        let width = Int(sqlite3_column_int(stmt, 6))
        let height = Int(sqlite3_column_int(stmt, 7))
        let byteSize = Int(sqlite3_column_int(stmt, 8))
        let isClosed = sqlite3_column_int(stmt, 9) != 0
        let closedAt: Date? = sqlite3_column_type(stmt, 10) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))
        let isPinned = sqlite3_column_int(stmt, 11) != 0
        let ocrText: String? = sqlite3_column_type(stmt, 12) == SQLITE_NULL
            ? nil
            : String(cString: sqlite3_column_text(stmt, 12))
        let tags: [String] = {
            guard sqlite3_column_type(stmt, 13) != SQLITE_NULL,
                  let cStr = sqlite3_column_text(stmt, 13),
                  let data = String(cString: cStr).data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String].self, from: data) else {
                return []
            }
            return decoded
        }()
        let sourceAppName: String? = sqlite3_column_type(stmt, 14) == SQLITE_NULL
            ? nil
            : String(cString: sqlite3_column_text(stmt, 14))
        let sourceWindowTitle: String? = sqlite3_column_type(stmt, 15) == SQLITE_NULL
            ? nil
            : String(cString: sqlite3_column_text(stmt, 15))
        let deletedAt: Date? = sqlite3_column_type(stmt, 16) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16))

        return CaptureHistoryItem(
            id: id,
            createdAt: createdAt,
            title: title,
            mediaType: mediaType,
            filePath: filePath,
            projectPath: projectPath,
            width: width,
            height: height,
            byteSize: byteSize,
            isClosed: isClosed,
            closedAt: closedAt,
            isPinned: isPinned,
            ocrText: ocrText,
            tags: tags,
            sourceAppName: sourceAppName,
            sourceWindowTitle: sourceWindowTitle,
            deletedAt: deletedAt
        )
    }
}
