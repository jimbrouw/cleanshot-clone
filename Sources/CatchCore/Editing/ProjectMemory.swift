import Foundation

// MARK: - Project Memory Models (`<Episode>.catch-edit/project-memory.json`)

public enum ProjectMemoryError: LocalizedError, Equatable {
    case briefTooLong(Int)
    case noteEmpty
    case noteTooLong(Int)
    case tooManyNotes(Int)
    case invalidReferenceURL(String)

    public var errorDescription: String? {
        switch self {
        case .briefTooLong(let maxLen):
            return "Project brief exceeds the maximum length of \(maxLen) characters."
        case .noteEmpty:
            return "Project note text must not be empty."
        case .noteTooLong(let maxLen):
            return "Project note exceeds the maximum length of \(maxLen) characters."
        case .tooManyNotes(let maxCount):
            return "Project memory cannot store more than \(maxCount) notes."
        case .invalidReferenceURL(let raw):
            return "Reference link must be a valid http:// or https:// URL: \(raw)"
        }
    }
}

public enum ProjectNoteSource: String, Codable, Equatable, CaseIterable, Sendable {
    case user
    case agent
    case `import`
}

public struct ProjectNote: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let date: String
    public let text: String
    public let source: ProjectNoteSource

    public init(
        id: String = "pnote-\(UUID().uuidString.prefix(8).lowercased())",
        date: String = ProjectMemoryStore.isoNow(),
        text: String,
        source: ProjectNoteSource = .user
    ) {
        self.id = id
        self.date = date
        self.text = text
        self.source = source
    }
}

public struct ReferenceLink: Codable, Identifiable, Equatable, Sendable {
    public var id: String { url }
    public let url: String
    public let title: String?
    public let note: String?

    public init(url: String, title: String? = nil, note: String? = nil) {
        self.url = url
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.note = note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }
}

public enum ProjectDecisionKind: String, Codable, Equatable, CaseIterable, Sendable {
    case approved
    case rejected
    case bounds
    case reorder
    case rescored
}

public struct ProjectDecision: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let date: String
    public let clipID: String?
    public let kind: ProjectDecisionKind
    public let summary: String
    public let source: ProjectNoteSource

    public init(
        id: String = "dec-\(UUID().uuidString.prefix(8).lowercased())",
        date: String = ProjectMemoryStore.isoNow(),
        clipID: String? = nil,
        kind: ProjectDecisionKind,
        summary: String,
        source: ProjectNoteSource = .user
    ) {
        self.id = id
        self.date = date
        self.clipID = clipID
        self.kind = kind
        self.summary = summary
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, clipID, kind, summary, source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? "dec-\(UUID().uuidString.prefix(8).lowercased())"
        self.date = try c.decode(String.self, forKey: .date)
        self.clipID = try c.decodeIfPresent(String.self, forKey: .clipID)
        self.kind = try c.decode(ProjectDecisionKind.self, forKey: .kind)
        self.summary = try c.decode(String.self, forKey: .summary)
        self.source = (try? c.decodeIfPresent(ProjectNoteSource.self, forKey: .source)) ?? .user
    }
}

public struct ProjectMemory: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let maxBriefCharacters = 20_000
    public static let maxNoteCharacters = 4_000
    public static let maxNotesCount = 200

    public var schemaVersion: Int
    public var updatedAt: String
    public var brief: String?
    public var notes: [ProjectNote]
    public var referenceLinks: [ReferenceLink]
    public var cutBrief: CutBrief?
    public var cutBriefSkipped: Bool?
    public var decisions: [ProjectDecision]

    public init(
        schemaVersion: Int = ProjectMemory.currentSchemaVersion,
        updatedAt: String = ProjectMemoryStore.isoNow(),
        brief: String? = nil,
        notes: [ProjectNote] = [],
        referenceLinks: [ReferenceLink] = [],
        cutBrief: CutBrief? = nil,
        cutBriefSkipped: Bool? = nil,
        decisions: [ProjectDecision] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.brief = brief
        self.notes = notes
        self.referenceLinks = referenceLinks
        self.cutBrief = cutBrief
        self.cutBriefSkipped = cutBriefSkipped
        self.decisions = decisions
    }

    public var hasCutBriefOrSkipped: Bool {
        cutBrief != nil || cutBriefSkipped == true
    }

    public func validate() throws {
        if let brief, brief.count > Self.maxBriefCharacters {
            throw ProjectMemoryError.briefTooLong(Self.maxBriefCharacters)
        }
        if notes.count > Self.maxNotesCount {
            throw ProjectMemoryError.tooManyNotes(Self.maxNotesCount)
        }
        for note in notes {
            let trimmed = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                throw ProjectMemoryError.noteEmpty
            }
            if note.text.count > Self.maxNoteCharacters {
                throw ProjectMemoryError.noteTooLong(Self.maxNoteCharacters)
            }
        }
        for link in referenceLinks {
            _ = try ProjectMemoryStore.validateReferenceURL(link.url)
        }
        if let cutBrief {
            try cutBrief.validate()
        }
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

// MARK: - Project Memory Store

public enum ProjectMemoryStore {
    public static func memoryFileURL(in projectDir: URL) -> URL {
        projectDir.appendingPathComponent("project-memory.json")
    }

    public static func isoNow() -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: Date())
    }

    /// Validates that a reference link is strictly an `http://` or `https://` URL with a host.
    /// Reference links are stored only and never fetched.
    public static func validateReferenceURL(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host, !host.isEmpty else {
            throw ProjectMemoryError.invalidReferenceURL(raw)
        }
        return trimmed
    }

    public static func load(in projectDir: URL) -> ProjectMemory {
        let url = memoryFileURL(in: projectDir)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ProjectMemory.self, from: data) else {
            return ProjectMemory()
        }
        return decoded
    }

    @discardableResult
    public static func save(_ memory: ProjectMemory, in projectDir: URL) throws -> ProjectMemory {
        var normalized = memory
        normalized.schemaVersion = ProjectMemory.currentSchemaVersion
        normalized.updatedAt = isoNow()
        try normalized.validate()

        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try data.write(to: memoryFileURL(in: projectDir), options: .atomic)
        return normalized
    }

    @discardableResult
    public static func setBrief(
        _ brief: String?,
        in projectDir: URL,
        appendImportNote: Bool = false,
        importNoteText: String? = nil,
        source: ProjectNoteSource = .user
    ) throws -> ProjectMemory {
        var memory = load(in: projectDir)
        let cleaned = brief?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleaned, !cleaned.isEmpty {
            guard cleaned.count <= ProjectMemory.maxBriefCharacters else {
                throw ProjectMemoryError.briefTooLong(ProjectMemory.maxBriefCharacters)
            }
            memory.brief = cleaned
        } else {
            memory.brief = nil
        }
        if appendImportNote {
            let text = (importNoteText ?? "Imported project brief.").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                guard memory.notes.count < ProjectMemory.maxNotesCount else {
                    throw ProjectMemoryError.tooManyNotes(ProjectMemory.maxNotesCount)
                }
                guard text.count <= ProjectMemory.maxNoteCharacters else {
                    throw ProjectMemoryError.noteTooLong(ProjectMemory.maxNoteCharacters)
                }
                memory.notes.append(ProjectNote(text: text, source: source))
            }
        }
        return try save(memory, in: projectDir)
    }

    @discardableResult
    public static func appendNote(
        text: String,
        source: ProjectNoteSource = .user,
        in projectDir: URL
    ) throws -> ProjectMemory {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectMemoryError.noteEmpty }
        guard trimmed.count <= ProjectMemory.maxNoteCharacters else {
            throw ProjectMemoryError.noteTooLong(ProjectMemory.maxNoteCharacters)
        }
        var memory = load(in: projectDir)
        guard memory.notes.count < ProjectMemory.maxNotesCount else {
            throw ProjectMemoryError.tooManyNotes(ProjectMemory.maxNotesCount)
        }
        memory.notes.append(ProjectNote(text: trimmed, source: source))
        return try save(memory, in: projectDir)
    }

    @discardableResult
    public static func addReferenceLink(
        url rawURL: String,
        title: String? = nil,
        note: String? = nil,
        in projectDir: URL
    ) throws -> ProjectMemory {
        let validated = try validateReferenceURL(rawURL)
        var memory = load(in: projectDir)
        let newLink = ReferenceLink(url: validated, title: title, note: note)
        if let idx = memory.referenceLinks.firstIndex(where: { $0.url == validated }) {
            memory.referenceLinks[idx] = newLink
        } else {
            memory.referenceLinks.append(newLink)
        }
        return try save(memory, in: projectDir)
    }

    @discardableResult
    public static func removeReferenceLink(url: String, in projectDir: URL) throws -> ProjectMemory {
        var memory = load(in: projectDir)
        memory.referenceLinks.removeAll { $0.url == url }
        return try save(memory, in: projectDir)
    }

    @discardableResult
    public static func setCutBrief(_ cutBrief: CutBrief, in projectDir: URL) throws -> ProjectMemory {
        try cutBrief.validate()
        var memory = load(in: projectDir)
        memory.cutBrief = cutBrief
        memory.cutBriefSkipped = false
        return try save(memory, in: projectDir)
    }

    @discardableResult
    public static func markCutBriefSkipped(in projectDir: URL) throws -> ProjectMemory {
        var memory = load(in: projectDir)
        memory.cutBriefSkipped = true
        return try save(memory, in: projectDir)
    }

    @discardableResult
    public static func appendDecision(
        clipID: String? = nil,
        kind: ProjectDecisionKind,
        summary: String,
        source: ProjectNoteSource = .user,
        in projectDir: URL
    ) throws -> ProjectMemory {
        var memory = load(in: projectDir)
        memory.decisions.append(ProjectDecision(
            clipID: clipID,
            kind: kind,
            summary: summary,
            source: source
        ))
        return try save(memory, in: projectDir)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
