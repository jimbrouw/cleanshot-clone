import Foundation

// MARK: - Brand Kit Models

public struct BrandSafeZone: Codable, Equatable, Sendable {
    public var top: Double
    public var bottom: Double
    public var left: Double
    public var right: Double

    public init(top: Double, bottom: Double, left: Double = 0.06, right: Double = 0.06) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }

    public static let default9x16 = BrandSafeZone(top: 0.14, bottom: 0.26, left: 0.06, right: 0.06)
    public static let default1x1 = BrandSafeZone(top: 0.08, bottom: 0.14, left: 0.06, right: 0.06)
    public static let default16x9 = BrandSafeZone(top: 0.06, bottom: 0.12, left: 0.05, right: 0.05)
    public static let default4x5 = BrandSafeZone(top: 0.10, bottom: 0.18, left: 0.06, right: 0.06)

    public static var defaults: [String: BrandSafeZone] {
        [
            "9:16": .default9x16,
            "1:1": .default1x1,
            "16:9": .default16x9,
            "4:5": .default4x5
        ]
    }
}

public struct BrandKitRule: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var date: String
    public var rule: String
    public var source: String

    public init(
        id: String = "rule-\(UUID().uuidString.prefix(8))",
        date: String = BrandKitRule.todayISOString(),
        rule: String,
        source: String = "revision"
    ) {
        self.id = id
        self.date = date
        self.rule = rule
        self.source = source
    }

    public static func todayISOString(from date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .iso8601)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }
}

public struct BrandKit: Codable, Identifiable, Equatable, Sendable {
    public static let validCropModes: Set<String> = ["zoom_to_speaker", "blur_pad", "center_fill"]
    public static let validLogoPositions: Set<String> = ["top_left", "top_right", "bottom_left", "bottom_right"]

    public var id: String
    public var slug: String
    public var name: String
    public var updatedAt: Date

    // Colors & background
    public var primaryColor: String
    public var secondaryColor: String
    public var accentColor: String
    public var textColor: String
    public var background: CatchBackgroundStyle

    // Typography & captions
    public var fontFamily: String
    public var captionConfig: CatchCaptionConfig
    public var hookHeadlineFontSize: Double

    // Framing & crops
    public var defaultAspectRatio: String
    public var cropMode: String
    public var padding: Double
    public var cornerRadius: Double
    public var shadow: Bool

    // Safe zones per aspect ratio
    public var safeZones: [String: BrandSafeZone]

    // Optional local brand assets
    public var sourceFolderPath: String?
    public var fontFilePaths: [String]
    public var logoPath: String?
    public var logoPosition: String
    public var introPath: String?
    public var outroPath: String?
    public var musicBedPath: String?
    public var musicGainDB: Double
    public var sfxLibraryDir: String?

    // Revision learnings persisted as dated rules
    public var datedRules: [BrandKitRule]

    public init(
        id: String = UUID().uuidString,
        slug: String,
        name: String,
        updatedAt: Date = Date(),
        primaryColor: String = "#0D44E8",
        secondaryColor: String = "#0F172A",
        accentColor: String = "#FACC15",
        textColor: String = "#F8FAFC",
        background: CatchBackgroundStyle = CatchBackgroundStyle(type: "gradient", value: "#0F172A", gradient: ["#0B1020", "#172554"]),
        fontFamily: String = "Inter, -apple-system, BlinkMacSystemFont, sans-serif",
        captionConfig: CatchCaptionConfig = CatchCaptionConfig(
            enabled: true,
            style: "karaoke",
            position: "bottom",
            fontFamily: "Inter, -apple-system, BlinkMacSystemFont, sans-serif",
            fontSize: 54,
            highlightColor: "#FACC15",
            maxWordsPerLine: 4
        ),
        hookHeadlineFontSize: Double = 60,
        defaultAspectRatio: String = "9:16",
        cropMode: String = "zoom_to_speaker",
        padding: Double = 0,
        cornerRadius: Double = 24,
        shadow: Bool = true,
        safeZones: [String: BrandSafeZone] = BrandSafeZone.defaults,
        sourceFolderPath: String? = nil,
        fontFilePaths: [String] = [],
        logoPath: String? = nil,
        logoPosition: String = "top_right",
        introPath: String? = nil,
        outroPath: String? = nil,
        musicBedPath: String? = nil,
        musicGainDB: Double = -18.0,
        sfxLibraryDir: String? = nil,
        datedRules: [BrandKitRule] = []
    ) {
        self.id = id
        self.slug = Self.slugify(slug.isEmpty ? name : slug)
        self.name = name
        self.updatedAt = updatedAt
        self.primaryColor = primaryColor
        self.secondaryColor = secondaryColor
        self.accentColor = accentColor
        self.textColor = textColor
        self.background = background
        self.fontFamily = fontFamily
        self.captionConfig = captionConfig
        self.hookHeadlineFontSize = hookHeadlineFontSize
        self.defaultAspectRatio = defaultAspectRatio
        self.cropMode = Self.validCropModes.contains(cropMode) ? cropMode : "zoom_to_speaker"
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.safeZones = safeZones.isEmpty ? BrandSafeZone.defaults : safeZones
        self.sourceFolderPath = sourceFolderPath
        self.fontFilePaths = fontFilePaths
        self.logoPath = logoPath
        self.logoPosition = Self.validLogoPositions.contains(logoPosition) ? logoPosition : "top_right"
        self.introPath = introPath
        self.outroPath = outroPath
        self.musicBedPath = musicBedPath
        self.musicGainDB = musicGainDB
        self.sfxLibraryDir = sfxLibraryDir
        self.datedRules = datedRules
    }

    private enum CodingKeys: String, CodingKey {
        case id, slug, name, updatedAt
        case primaryColor, secondaryColor, accentColor, textColor, background
        case fontFamily, captionConfig, hookHeadlineFontSize
        case defaultAspectRatio, cropMode, padding, cornerRadius, shadow
        case safeZones, sourceFolderPath, fontFilePaths
        case logoPath, logoPosition, introPath, outroPath, musicBedPath, musicGainDB, sfxLibraryDir
        case datedRules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decode(String.self, forKey: .name)
        slug = Self.slugify((try c.decodeIfPresent(String.self, forKey: .slug)) ?? name)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        primaryColor = try c.decodeIfPresent(String.self, forKey: .primaryColor) ?? "#0D44E8"
        secondaryColor = try c.decodeIfPresent(String.self, forKey: .secondaryColor) ?? "#0F172A"
        accentColor = try c.decodeIfPresent(String.self, forKey: .accentColor) ?? "#FACC15"
        textColor = try c.decodeIfPresent(String.self, forKey: .textColor) ?? "#F8FAFC"
        background = try c.decodeIfPresent(CatchBackgroundStyle.self, forKey: .background)
            ?? CatchBackgroundStyle(type: "gradient", value: secondaryColor, gradient: [secondaryColor, primaryColor])
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? "Inter, -apple-system, BlinkMacSystemFont, sans-serif"
        captionConfig = try c.decodeIfPresent(CatchCaptionConfig.self, forKey: .captionConfig) ?? CatchCaptionConfig()
        hookHeadlineFontSize = try c.decodeIfPresent(Double.self, forKey: .hookHeadlineFontSize) ?? 60
        defaultAspectRatio = try c.decodeIfPresent(String.self, forKey: .defaultAspectRatio) ?? "9:16"
        let rawCrop = try c.decodeIfPresent(String.self, forKey: .cropMode) ?? "zoom_to_speaker"
        cropMode = Self.validCropModes.contains(rawCrop) ? rawCrop : "zoom_to_speaker"
        padding = try c.decodeIfPresent(Double.self, forKey: .padding) ?? 0
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 24
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? true
        safeZones = try c.decodeIfPresent([String: BrandSafeZone].self, forKey: .safeZones) ?? BrandSafeZone.defaults
        sourceFolderPath = try c.decodeIfPresent(String.self, forKey: .sourceFolderPath)
        fontFilePaths = try c.decodeIfPresent([String].self, forKey: .fontFilePaths) ?? []
        logoPath = try c.decodeIfPresent(String.self, forKey: .logoPath)
        let rawLogoPos = try c.decodeIfPresent(String.self, forKey: .logoPosition) ?? "top_right"
        logoPosition = Self.validLogoPositions.contains(rawLogoPos) ? rawLogoPos : "top_right"
        introPath = try c.decodeIfPresent(String.self, forKey: .introPath)
        outroPath = try c.decodeIfPresent(String.self, forKey: .outroPath)
        musicBedPath = try c.decodeIfPresent(String.self, forKey: .musicBedPath)
        musicGainDB = try c.decodeIfPresent(Double.self, forKey: .musicGainDB) ?? -18.0
        sfxLibraryDir = try c.decodeIfPresent(String.self, forKey: .sfxLibraryDir)
        datedRules = try c.decodeIfPresent([BrandKitRule].self, forKey: .datedRules) ?? []
    }

    public static func slugify(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        var lastWasDash = false
        for ch in lower {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
                lastWasDash = false
            } else if !lastWasDash && !out.isEmpty {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "brand-kit" : String(out.prefix(64))
    }

    public static func catchCreatorDefault() -> BrandKit {
        BrandKit(
            id: "catch-creator",
            slug: "catch-creator",
            name: "Catch Creator",
            primaryColor: "#0D44E8",
            secondaryColor: "#0B1020",
            accentColor: "#FACC15",
            textColor: "#F8FAFC",
            background: CatchBackgroundStyle(type: "gradient", value: "#0B1020", gradient: ["#0B1020", "#172554"]),
            fontFamily: "Inter, -apple-system, BlinkMacSystemFont, sans-serif",
            captionConfig: CatchCaptionConfig(
                enabled: true,
                style: "karaoke",
                position: "bottom",
                fontFamily: "Inter, -apple-system, BlinkMacSystemFont, sans-serif",
                fontSize: 54,
                highlightColor: "#FACC15",
                maxWordsPerLine: 4
            ),
            hookHeadlineFontSize: 60,
            defaultAspectRatio: "9:16",
            cropMode: "zoom_to_speaker",
            padding: 0,
            cornerRadius: 24,
            shadow: true,
            safeZones: BrandSafeZone.defaults,
            logoPosition: "top_right",
            musicGainDB: -18.0,
            datedRules: [
                BrandKitRule(
                    id: "rule-default-safe-zone",
                    date: "2026-12-04",
                    rule: "Keep 9:16 karaoke captions above the bottom 26% safe area and hook cards below the top 14% safe area.",
                    source: "default"
                )
            ]
        )
    }

    public func safeZone(for aspectRatio: String) -> BrandSafeZone {
        safeZones[aspectRatio] ?? BrandSafeZone.defaults[aspectRatio] ?? .default9x16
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

// MARK: - "No Brand, No Edit" Safeguard Models

public struct BrandKitSetupQuestion: Codable, Equatable, Sendable {
    public let id: String
    public let question: String
    public let recommended: String
    public let options: [String]

    public init(id: String, question: String, recommended: String, options: [String]) {
        self.id = id
        self.question = question
        self.recommended = recommended
        self.options = options
    }
}

public struct MissingBrandKitPayload: Codable, Equatable, Sendable {
    public let code: String
    public let message: String
    public let availableKitSlugs: [String]
    public let recommendedQuestions: [BrandKitSetupQuestion]

    public init(
        code: String = "missing_brand_kit",
        message: String,
        availableKitSlugs: [String],
        recommendedQuestions: [BrandKitSetupQuestion] = MissingBrandKitPayload.defaultSetupQuestions
    ) {
        self.code = code
        self.message = message
        self.availableKitSlugs = availableKitSlugs
        self.recommendedQuestions = recommendedQuestions
    }

    public static let defaultSetupQuestions: [BrandKitSetupQuestion] = [
        BrandKitSetupQuestion(
            id: "brand_name",
            question: "What is the brand or show name for this kit?",
            recommended: "Catch Creator",
            options: ["Catch Creator", "Podcast Show Brand", "Client Brand"]
        ),
        BrandKitSetupQuestion(
            id: "palette",
            question: "Which palette matches this channel?",
            recommended: "Studio Navy + Electric Blue + Yellow Highlight (#0D44E8 / #FACC15)",
            options: [
                "Studio Navy + Electric Blue + Yellow Highlight (#0D44E8 / #FACC15)",
                "Editorial Charcoal + Warm Amber (#18181B / #F59E0B)",
                "Clean Light + Royal Cobalt (#F8FAFC / #2563EB)"
            ]
        ),
        BrandKitSetupQuestion(
            id: "crop_mode",
            question: "How should 16:9 footage be framed in 9:16 vertical clips?",
            recommended: "zoom_to_speaker (full-bleed speaker punch-in)",
            options: [
                "zoom_to_speaker (full-bleed speaker punch-in)",
                "blur_pad (crisp 16:9 foreground over blurred 9:16 backdrop)",
                "center_fill (centered 9:16 fill)"
            ]
        ),
        BrandKitSetupQuestion(
            id: "caption_style",
            question: "Which caption style should be burned into clips?",
            recommended: "karaoke (word-by-word highlight in accent color)",
            options: [
                "karaoke (word-by-word highlight in accent color)",
                "bold_pop (high-contrast centered pop captions)",
                "clean_bottom (minimal lower-third subtitle pill)"
            ]
        ),
        BrandKitSetupQuestion(
            id: "music_bed",
            question: "Include a local background music bed ducked under voice (-18 dB)?",
            recommended: "Off by default (attach a local WAV/MP3 path when needed)",
            options: [
                "Off by default (attach a local WAV/MP3 path when needed)",
                "On with local music bed ducked to -18 dB"
            ]
        )
    ]

    public func jsonDictionary() -> [String: Any] {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(self),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ["code": code, "message": message]
        }
        return dict
    }
}

public enum BrandKitError: LocalizedError, Equatable {
    case missingBrandKit(MissingBrandKitPayload)
    case invalidBrandKit(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .missingBrandKit(let payload): return payload.message
        case .invalidBrandKit(let msg): return msg
        case .notFound(let msg): return msg
        }
    }
}

// MARK: - Brand Kit Store

public final class BrandKitStore: @unchecked Sendable {
    public static let shared = BrandKitStore()

    public let directory: URL
    private let lock = NSLock()

    public init(directory: URL? = nil) {
        let defaultDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Catch", isDirectory: true)
            .appendingPathComponent("BrandKits", isDirectory: true)
        self.directory = (directory ?? defaultDir).standardizedFileURL
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    public func kitFileURL(forSlug slug: String) -> URL {
        let safe = BrandKit.slugify(slug)
        return directory.appendingPathComponent("\(safe).json")
    }

    public func previewHTMLURL(forSlug slug: String) -> URL {
        let safe = BrandKit.slugify(slug)
        return directory.appendingPathComponent("\(safe)-preview.html")
    }

    public func listKits(seedStarterIfEmpty: Bool = false) -> [BrandKit] {
        lock.lock()
        defer { lock.unlock() }
        var kits = loadAllUnlocked()
        if kits.isEmpty && seedStarterIfEmpty {
            let starter = BrandKit.catchCreatorDefault()
            if (try? writeKitUnlocked(starter)) != nil {
                kits = [starter]
            }
        }
        return kits.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    public func ensureStarterKit() -> BrandKit {
        lock.lock()
        defer { lock.unlock() }
        let existing = loadAllUnlocked()
        if let starter = existing.first(where: { $0.slug == "catch-creator" || $0.id == "catch-creator" }) {
            return starter
        }
        let starter = BrandKit.catchCreatorDefault()
        _ = try? writeKitUnlocked(starter)
        return starter
    }

    public func loadKit(idOrSlug: String) -> BrandKit? {
        let trimmed = idOrSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }

        let directSlug = BrandKit.slugify(trimmed)
        let directURL = kitFileURL(forSlug: directSlug)
        if let kit = decodeKit(at: directURL) {
            return kit
        }
        return loadAllUnlocked().first {
            $0.id.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.slug.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.slug == directSlug
                || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    @discardableResult
    public func saveKit(_ kit: BrandKit) throws -> (kit: BrandKit, fileURL: URL, previewHTMLURL: URL) {
        var normalized = kit
        let trimmedName = normalized.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BrandKitError.invalidBrandKit("Brand Kit name must not be empty.")
        }
        normalized.name = trimmedName
        normalized.slug = BrandKit.slugify(normalized.slug.isEmpty ? trimmedName : normalized.slug)
        guard CatchFramingConfig.validAspectRatios.contains(normalized.defaultAspectRatio) else {
            throw BrandKitError.invalidBrandKit("Unsupported default_aspect_ratio '\(normalized.defaultAspectRatio)'.")
        }
        guard BrandKit.validCropModes.contains(normalized.cropMode) else {
            throw BrandKitError.invalidBrandKit("Unsupported crop_mode '\(normalized.cropMode)'. Use zoom_to_speaker, blur_pad, or center_fill.")
        }
        normalized.updatedAt = Date()

        lock.lock()
        defer { lock.unlock() }
        let fileURL = try writeKitUnlocked(normalized)
        let previewURL = previewHTMLURL(forSlug: normalized.slug)
        let html = Self.generateOnePagePreviewHTML(for: normalized)
        try html.write(to: previewURL, atomically: true, encoding: .utf8)
        return (normalized, fileURL, previewURL)
    }

    public func deleteKit(idOrSlug: String) throws {
        guard let existing = loadKit(idOrSlug: idOrSlug) else {
            throw BrandKitError.notFound("Brand Kit '\(idOrSlug)' not found.")
        }
        lock.lock()
        defer { lock.unlock() }
        let fileURL = kitFileURL(forSlug: existing.slug)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        let previewURL = previewHTMLURL(forSlug: existing.slug)
        if FileManager.default.fileExists(atPath: previewURL.path) {
            try? FileManager.default.removeItem(at: previewURL)
        }
    }

    @discardableResult
    public func addDatedRule(
        rule: String,
        source: String = "revision",
        date: String? = nil,
        to idOrSlug: String
    ) throws -> BrandKit {
        let trimmedRule = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRule.isEmpty else {
            throw BrandKitError.invalidBrandKit("Rule text must not be empty.")
        }
        guard var kit = loadKit(idOrSlug: idOrSlug) else {
            throw BrandKitError.notFound("Brand Kit '\(idOrSlug)' not found.")
        }
        let entry = BrandKitRule(
            date: date ?? BrandKitRule.todayISOString(),
            rule: trimmedRule,
            source: source
        )
        kit.datedRules.append(entry)
        return try saveKit(kit).kit
    }

    @discardableResult
    public func exportKit(_ kit: BrandKit, to destinationURL: URL) throws -> URL {
        try validateSafeFilePath(destinationURL.path)
        let target: URL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: destinationURL.path, isDirectory: &isDir), isDir.boolValue {
            target = destinationURL.appendingPathComponent("\(BrandKit.slugify(kit.slug)).brandkit.json")
        } else {
            try FileManager.default.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            target = destinationURL
        }
        let data = try encodeKit(kit)
        try data.write(to: target, options: .atomic)
        return target
    }

    @discardableResult
    public func importKit(from sourceURL: URL) throws -> BrandKit {
        try validateSafeFilePath(sourceURL.path)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw BrandKitError.notFound("Brand Kit file not found: \(sourceURL.lastPathComponent)")
        }
        guard let decoded = decodeKit(at: sourceURL) else {
            throw BrandKitError.invalidBrandKit("Could not decode Brand Kit JSON at \(sourceURL.lastPathComponent).")
        }
        return try saveKit(decoded).kit
    }

    /// Enforces the "No Brand, No Edit" safeguard.
    /// Refuses to proceed if no Brand Kit is assigned unless `allowDefaultBrand` is explicitly `true`.
    public func requireBrandKit(
        idOrSlug: String?,
        allowDefaultBrand: Bool = false
    ) throws -> BrandKit {
        if let requested = idOrSlug?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            if let found = loadKit(idOrSlug: requested) {
                return found
            }
            let available = listKits().map(\.slug)
            throw BrandKitError.missingBrandKit(MissingBrandKitPayload(
                message: "Brand Kit '\(requested)' was not found. Create or select a saved Brand Kit before rendering clips.",
                availableKitSlugs: available
            ))
        }
        if allowDefaultBrand {
            if let existing = listKits().first {
                return existing
            }
            return ensureStarterKit()
        }
        let available = listKits().map(\.slug)
        throw BrandKitError.missingBrandKit(MissingBrandKitPayload(
            message: "No Brand Kit assigned ('No Brand, No Edit' safeguard). Create or select a Brand Kit first, or pass allow_default_brand: true to use the Catch Creator starter kit.",
            availableKitSlugs: available
        ))
    }

    @discardableResult
    public func writeOnePagePreview(for kit: BrandKit, to url: URL? = nil) throws -> URL {
        let dest = url ?? previewHTMLURL(forSlug: kit.slug)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let html = Self.generateOnePagePreviewHTML(for: kit)
        try html.write(to: dest, atomically: true, encoding: .utf8)
        return dest
    }

    // MARK: - One-Page Brand Preview HTML Generator

    public static func generateOnePagePreviewHTML(for kit: BrandKit) -> String {
        let bgCSS: String
        if kit.background.type == "gradient", let stops = kit.background.gradient, stops.count >= 2 {
            bgCSS = "linear-gradient(135deg, \(stops.joined(separator: ", ")))"
        } else {
            bgCSS = kit.background.value
        }

        let sz916 = kit.safeZone(for: "9:16")
        let topPct = Int((sz916.top * 100).rounded())
        let bottomPct = Int((sz916.bottom * 100).rounded())
        let leftPct = Int((sz916.left * 100).rounded())
        let rightPct = Int((sz916.right * 100).rounded())

        let updatedStr: String = {
            let fmt = ISO8601DateFormatter()
            return fmt.string(from: kit.updatedAt)
        }()

        let rulesRows: String
        if kit.datedRules.isEmpty {
            rulesRows = "<tr><td colspan=\"3\" class=\"muted\">No dated revision rules saved yet.</td></tr>"
        } else {
            rulesRows = kit.datedRules.map { rule in
                "<tr><td><code>\(escapeHTML(rule.date))</code></td><td>\(escapeHTML(rule.rule))</td><td><span class=\"tag\">\(escapeHTML(rule.source))</span></td></tr>"
            }.joined(separator: "\n")
        }

        let musicSummary = kit.musicBedPath.map {
            "\(escapeHTML(URL(fileURLWithPath: $0).lastPathComponent)) (ducked \(String(format: "%.1f", kit.musicGainDB)) dB)"
        } ?? "Off (voice only)"
        let logoSummary = kit.logoPath.map {
            "\(escapeHTML(URL(fileURLWithPath: $0).lastPathComponent)) (\(escapeHTML(kit.logoPosition)))"
        } ?? "None"
        let introSummary = kit.introPath.map { escapeHTML(URL(fileURLWithPath: $0).lastPathComponent) } ?? "None"
        let outroSummary = kit.outroPath.map { escapeHTML(URL(fileURLWithPath: $0).lastPathComponent) } ?? "None"
        let sfxSummary = kit.sfxLibraryDir.map { escapeHTML(URL(fileURLWithPath: $0).lastPathComponent) } ?? "None"
        let fontsSummary = kit.fontFilePaths.isEmpty
            ? "System / installed fonts"
            : "\(kit.fontFilePaths.count) bundled file(s): \(kit.fontFilePaths.prefix(3).map { escapeHTML(URL(fileURLWithPath: $0).lastPathComponent) }.joined(separator: ", "))"

        let fontFaceCSS = generateFontFaceCSS(for: kit)
        let primaryFontName = kit.fontFamily.split(separator: ",").first.map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        } ?? kit.fontFamily

        let headerLogoHTML: String
        let phoneLogoHTML: String
        if let logoPath = kit.logoPath, !logoPath.isEmpty, FileManager.default.fileExists(atPath: logoPath) {
            let logoURLString = URL(fileURLWithPath: logoPath).absoluteString
            headerLogoHTML = "<img class=\"header-logo\" src=\"\(escapeHTML(logoURLString))\" alt=\"\(escapeHTML(kit.name)) logo\" />"
            phoneLogoHTML = "<img class=\"phone-logo pos-\(escapeHTML(kit.logoPosition))\" src=\"\(escapeHTML(logoURLString))\" alt=\"Logo\" />"
        } else {
            headerLogoHTML = ""
            phoneLogoHTML = ""
        }

        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width,initial-scale=1" />
          <title>Brand Preview — \(escapeHTML(kit.name))</title>
          <style>
            \(fontFaceCSS)
            :root {
              --primary: \(escapeHTML(kit.primaryColor));
              --secondary: \(escapeHTML(kit.secondaryColor));
              --accent: \(escapeHTML(kit.accentColor));
              --text: \(escapeHTML(kit.textColor));
              --highlight: \(escapeHTML(kit.captionConfig.highlightColor));
              --brand-font: \(kit.fontFamily);
            }
            * { box-sizing: border-box; }
            body {
              margin: 0;
              padding: 32px;
              background: #070b14;
              color: #e2e8f0;
              font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
            }
            .page { max-width: 1120px; margin: 0 auto; display: grid; gap: 24px; }
            .header {
              display: flex; justify-content: space-between; align-items: center; gap: 18px;
              padding: 24px 28px; border-radius: 18px;
              background: \(bgCSS); border: 1px solid rgba(255,255,255,0.14);
            }
            .header-brand { display: flex; align-items: center; gap: 16px; }
            .header-logo { max-height: 56px; max-width: 160px; object-fit: contain; filter: drop-shadow(0 4px 12px rgba(0,0,0,0.45)); }
            .header h1 { margin: 0 0 6px; font-family: var(--brand-font); color: var(--text); font-size: 32px; }
            .header .meta { font-size: 13px; color: rgba(248,250,252,0.78); }
            .pill {
              display: inline-block; padding: 6px 12px; border-radius: 999px;
              background: var(--primary); color: #fff; font-size: 12px; font-weight: 700; white-space: nowrap;
            }
            .grid-2 { display: grid; grid-template-columns: 1.25fr 0.75fr; gap: 24px; }
            @media (max-width: 860px) { .grid-2 { grid-template-columns: 1fr; } }
            .card {
              background: #111827; border: 1px solid #1f2937; border-radius: 16px; padding: 22px;
            }
            .card h2 { margin: 0 0 14px; font-size: 15px; text-transform: uppercase; letter-spacing: 0.08em; color: #94a3b8; }
            .swatches { display: grid; grid-template-columns: repeat(4, 1fr); gap: 12px; }
            .swatch { border-radius: 12px; overflow: hidden; border: 1px solid rgba(255,255,255,0.12); background: #0b1120; }
            .swatch-color { height: 64px; }
            .swatch-label { padding: 8px 10px; font-size: 12px; }
            .swatch-label strong { display: block; color: #f8fafc; }
            .swatch-label code { color: #94a3b8; font-size: 11px; }
            .type-sample { margin-top: 16px; padding: 18px; border-radius: 12px; background: \(bgCSS); font-family: var(--brand-font); }
            .type-hook { font-size: \(Int(min(44, max(22, kit.hookHeadlineFontSize * 0.6))))px; font-weight: 800; color: var(--text); margin: 0 0 10px; line-height: 1.15; }
            .type-body { font-size: 15px; color: rgba(248,250,252,0.85); margin: 0 0 14px; }
            .caption-sample {
              display: inline-block; padding: 10px 18px; border-radius: 14px;
              background: rgba(6,10,20,0.82); font-size: 24px; font-weight: 800;
              font-family: \(kit.captionConfig.fontFamily);
            }
            .caption-sample .word { margin: 0 4px; color: #ffffff; }
            .caption-sample .word.active { color: var(--highlight); }
            .phone-wrap { display: flex; flex-direction: column; align-items: center; gap: 10px; }
            .phone {
              position: relative; width: 270px; height: 480px; border-radius: 24px; overflow: hidden;
              background: \(bgCSS); border: 2px solid rgba(255,255,255,0.18);
              box-shadow: 0 20px 50px rgba(0,0,0,0.55);
            }
            .phone-media {
              position: absolute; inset: \(kit.cropMode == "blur_pad" ? "26% 0" : "0");
              background: linear-gradient(160deg, rgba(255,255,255,0.12), rgba(15,23,42,0.35));
              display: flex; align-items: center; justify-content: center;
              font-size: 12px; color: rgba(255,255,255,0.75); letter-spacing: 0.04em;
            }
            .phone-logo { position: absolute; max-width: 68px; max-height: 28px; object-fit: contain; z-index: 5; filter: drop-shadow(0 2px 6px rgba(0,0,0,0.6)); }
            .phone-logo.pos-top_right { top: \(topPct + 2)%; right: \(rightPct)%; }
            .phone-logo.pos-top_left { top: \(topPct + 2)%; left: \(leftPct)%; }
            .phone-logo.pos-bottom_right { bottom: \(bottomPct + 2)%; right: \(rightPct)%; }
            .phone-logo.pos-bottom_left { bottom: \(bottomPct + 2)%; left: \(leftPct)%; }
            .safe-top {
              position: absolute; top: 0; left: 0; right: 0; height: \(topPct)%;
              background: rgba(239,68,68,0.22); border-bottom: 1px dashed rgba(248,113,113,0.75);
              display: flex; align-items: center; justify-content: center; font-size: 10px; color: #fecaca;
            }
            .safe-bottom {
              position: absolute; bottom: 0; left: 0; right: 0; height: \(bottomPct)%;
              background: rgba(239,68,68,0.22); border-top: 1px dashed rgba(248,113,113,0.75);
              display: flex; align-items: center; justify-content: center; font-size: 10px; color: #fecaca;
            }
            .phone-hook {
              position: absolute; top: \(topPct + 10)%; left: \(leftPct)%; right: \(rightPct)%;
              background: var(--primary); color: #fff; padding: 8px 12px; border-radius: 10px;
              font-family: var(--brand-font); font-size: 14px; font-weight: 800; text-align: center;
            }
            .phone-caption {
              position: absolute; bottom: \(bottomPct + 3)%; left: \(leftPct)%; right: \(rightPct)%;
              text-align: center;
            }
            .phone-caption span {
              display: inline-block; background: rgba(6,10,20,0.82); padding: 6px 10px; border-radius: 10px;
              font-size: 14px; font-weight: 800; font-family: \(kit.captionConfig.fontFamily);
            }
            .phone-caption .hi { color: var(--highlight); }
            .kv { display: grid; grid-template-columns: 160px 1fr; gap: 8px 14px; font-size: 13px; }
            .kv dt { color: #94a3b8; }
            .kv dd { margin: 0; color: #f8fafc; }
            table { width: 100%; border-collapse: collapse; font-size: 13px; }
            th, td { text-align: left; padding: 8px 10px; border-bottom: 1px solid #1f2937; }
            th { color: #94a3b8; font-weight: 600; }
            .tag { background: #1e293b; color: #cbd5e1; padding: 2px 8px; border-radius: 999px; font-size: 11px; }
            .muted { color: #64748b; }
          </style>
        </head>
        <body>
          <main class="page">
            <header class="header">
              <div class="header-brand">
                \(headerLogoHTML)
                <div>
                  <h1>\(escapeHTML(kit.name))</h1>
                  <div class="meta">Slug: <code>\(escapeHTML(kit.slug))</code> · Default Ratio: <strong>\(escapeHTML(kit.defaultAspectRatio))</strong> · Crop: <strong>\(escapeHTML(kit.cropMode))</strong> · Updated: \(escapeHTML(updatedStr))</div>
                </div>
              </div>
              <span class="pill">Catch Brand Kit Specimen</span>
            </header>

            <div class="grid-2">
              <div style="display:grid;gap:24px;">
                <section class="card">
                  <h2>Color Palette</h2>
                  <div class="swatches">
                    <div class="swatch"><div class="swatch-color" style="background: \(escapeHTML(kit.primaryColor));"></div><div class="swatch-label"><strong>Primary</strong><code>\(escapeHTML(kit.primaryColor))</code></div></div>
                    <div class="swatch"><div class="swatch-color" style="background: \(escapeHTML(kit.secondaryColor));"></div><div class="swatch-label"><strong>Secondary</strong><code>\(escapeHTML(kit.secondaryColor))</code></div></div>
                    <div class="swatch"><div class="swatch-color" style="background: \(escapeHTML(kit.accentColor));"></div><div class="swatch-label"><strong>Accent</strong><code>\(escapeHTML(kit.accentColor))</code></div></div>
                    <div class="swatch"><div class="swatch-color" style="background: \(escapeHTML(kit.textColor));"></div><div class="swatch-label"><strong>Text</strong><code>\(escapeHTML(kit.textColor))</code></div></div>
                  </div>
                </section>

                <section class="card">
                  <h2>Typography, Hook Card &amp; Karaoke Captions</h2>
                  <div class="type-sample">
                    <p class="type-hook">3 Secrets That Cut Podcast Editing Time in Half</p>
                    <p class="type-body">Primary font: <code>\(escapeHTML(primaryFontName))</code> · Hook size: \(Int(kit.hookHeadlineFontSize))px · Caption style: <code>\(escapeHTML(kit.captionConfig.style))</code> (\(Int(kit.captionConfig.fontSize))px, max \(kit.captionConfig.maxWordsPerLine) words/line)</p>
                    <div class="caption-sample">
                      <span class="word">Never</span>
                      <span class="word active">clip</span>
                      <span class="word">a</span>
                      <span class="word">word</span>
                    </div>
                  </div>
                </section>

                <section class="card">
                  <h2>Assets &amp; Audio Defaults</h2>
                  <dl class="kv">
                    <dt>Logo Watermark</dt><dd>\(logoSummary)</dd>
                    <dt>Custom Fonts</dt><dd>\(fontsSummary)</dd>
                    <dt>Intro / Outro Stings</dt><dd>Intro: \(introSummary) · Outro: \(outroSummary)</dd>
                    <dt>Music Bed</dt><dd>\(musicSummary)</dd>
                    <dt>SFX Library</dt><dd>\(sfxSummary)</dd>
                    <dt>Framing</dt><dd>padding \(Int(kit.padding))px · radius \(Int(kit.cornerRadius))px · shadow \(kit.shadow ? "on" : "off")</dd>
                    <dt>9:16 Safe Zones</dt><dd>top \(topPct)% · bottom \(bottomPct)% · sides \(leftPct)% / \(rightPct)%</dd>
                  </dl>
                </section>
              </div>

              <section class="card phone-wrap">
                <h2>9:16 Safe-Zone Guide</h2>
                <div class="phone">
                  <div class="phone-media">\(escapeHTML(kit.cropMode.uppercased()))</div>
                  \(phoneLogoHTML)
                  <div class="safe-top">TOP EXCLUSION (\(topPct)%)</div>
                  <div class="phone-hook">3-Second Hook Headline</div>
                  <div class="phone-caption"><span>Word-synced <span class="hi">karaoke</span></span></div>
                  <div class="safe-bottom">BOTTOM PLATFORM UI (\(bottomPct)%)</div>
                </div>
                <div style="font-size:12px;color:#94a3b8;text-align:center;">Red zones avoid Reels / TikTok / Shorts UI chrome.</div>
              </section>
            </div>

            <section class="card">
              <h2>Dated Revision Rules (\(kit.datedRules.count))</h2>
              <table>
                <thead><tr><th>Date</th><th>Rule</th><th>Source</th></tr></thead>
                <tbody>\(rulesRows)</tbody>
              </table>
            </section>
          </main>
        </body>
        </html>
        """
    }

    public static func generateFontFaceCSS(for kit: BrandKit) -> String {
        guard !kit.fontFilePaths.isEmpty else { return "" }
        let primaryFamily = kit.fontFamily.split(separator: ",").first.map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        } ?? "BrandCustomFont"

        var rules: [String] = []
        for path in kit.fontFilePaths where FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            let ext = url.pathExtension.lowercased()
            let formatName: String
            switch ext {
            case "otf": formatName = "opentype"
            case "woff2": formatName = "woff2"
            case "woff": formatName = "woff"
            default: formatName = "truetype"
            }
            let lowerName = url.deletingPathExtension().lastPathComponent.lowercased()
            let weight: String
            if lowerName.contains("black") || lowerName.contains("heavy") { weight = "900" }
            else if lowerName.contains("extrabold") || lowerName.contains("ultrabold") { weight = "800" }
            else if lowerName.contains("bold") { weight = "700" }
            else if lowerName.contains("semibold") || lowerName.contains("demibold") { weight = "600" }
            else if lowerName.contains("medium") { weight = "500" }
            else if lowerName.contains("light") { weight = "300" }
            else { weight = "400" }
            let style = lowerName.contains("italic") ? "italic" : "normal"
            let escapedFamily = primaryFamily.replacingOccurrences(of: "'", with: "\\'")
            rules.append("""
            @font-face {
              font-family: '\(escapedFamily)';
              src: url('\(url.absoluteString)') format('\(formatName)');
              font-weight: \(weight);
              font-style: \(style);
              font-display: swap;
            }
            """)
        }
        return rules.joined(separator: "\n")
    }

    // MARK: - Private Storage Helpers

    private func loadAllUnlocked() -> [BrandKit] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { decodeKit(at: $0) }
    }

    private func decodeKit(at url: URL) -> BrandKit? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(BrandKit.self, from: data)
    }

    private func encodeKit(_ kit: BrandKit) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(kit)
    }

    private func writeKitUnlocked(_ kit: BrandKit) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = kitFileURL(forSlug: kit.slug)
        let data = try encodeKit(kit)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func validateSafeFilePath(_ path: String) throws {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw BrandKitError.invalidBrandKit("File path must be non-empty.")
        }
        let comps = (trimmed as NSString).pathComponents
        guard !comps.contains("..") else {
            throw BrandKitError.invalidBrandKit("Path traversal ('..') is not permitted.")
        }
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
