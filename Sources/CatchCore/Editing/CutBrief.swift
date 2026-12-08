import CryptoKit
import Foundation

// MARK: - Cut Brief Models

public enum CutBriefError: LocalizedError, Equatable {
    case invalidClipCount(Int)
    case invalidDurationRange(Double, Double)
    case invalidPlatform(String)
    case invalidTone(String)

    public var errorDescription: String? {
        switch self {
        case .invalidClipCount(let count):
            return "targetClipCount must be between 1 and 20 (got \(count))."
        case .invalidDurationRange(let minD, let maxD):
            return "Invalid duration range (\(minD)s–\(maxD)s): minDuration must be >= 3s and maxDuration > minDuration."
        case .invalidPlatform(let raw):
            return "Unsupported platform '\(raw)'. Expected: shorts, reels, tiktok, linkedin, youtube_16x9."
        case .invalidTone(let raw):
            return "Unsupported tone '\(raw)'. Expected: educational, story, contrarian, funny, inspirational."
        }
    }
}

public enum CutBriefPlatform: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case shorts
    case reels
    case tiktok
    case linkedin
    case youtube16x9 = "youtube_16x9"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .shorts: return "YouTube Shorts"
        case .reels: return "Instagram Reels"
        case .tiktok: return "TikTok"
        case .linkedin: return "LinkedIn"
        case .youtube16x9: return "YouTube 16:9"
        }
    }

    public var defaultDurationRange: (min: Double, max: Double) {
        switch self {
        case .shorts: return (20.0, 58.0)
        case .reels: return (20.0, 60.0)
        case .tiktok: return (20.0, 65.0)
        case .linkedin: return (30.0, 90.0)
        case .youtube16x9: return (45.0, 120.0)
        }
    }

    public var defaultDurationRangeLabel: String {
        let r = defaultDurationRange
        return "\(Int(r.min))-\(Int(r.max))"
    }
}

public enum CutBriefTone: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case educational
    case story
    case contrarian
    case funny
    case inspirational

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .educational: return "Educational"
        case .story: return "Story"
        case .contrarian: return "Contrarian"
        case .funny: return "Funny"
        case .inspirational: return "Inspirational"
        }
    }
}

public struct CutBrief: Codable, Equatable, Sendable {
    public var platform: CutBriefPlatform
    public var targetClipCount: Int
    public var minDuration: Double
    public var maxDuration: Double
    public var tone: CutBriefTone
    public var mustInclude: [String]
    public var exclude: [String]
    public var callToAction: String?
    public var answeredAt: String

    public init(
        platform: CutBriefPlatform = .reels,
        targetClipCount: Int = 6,
        minDuration: Double = 20.0,
        maxDuration: Double = 60.0,
        tone: CutBriefTone = .educational,
        mustInclude: [String] = [],
        exclude: [String] = [],
        callToAction: String? = nil,
        answeredAt: String = ProjectMemoryStore.isoNow()
    ) {
        self.platform = platform
        self.targetClipCount = targetClipCount
        self.minDuration = minDuration
        self.maxDuration = maxDuration
        self.tone = tone
        self.mustInclude = Self.normalizeTerms(mustInclude)
        self.exclude = Self.normalizeTerms(exclude)
        let trimmedCTA = callToAction?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.callToAction = (trimmedCTA?.isEmpty == false) ? trimmedCTA : nil
        self.answeredAt = answeredAt
    }

    public func validate() throws {
        guard (1...20).contains(targetClipCount) else {
            throw CutBriefError.invalidClipCount(targetClipCount)
        }
        guard minDuration.isFinite, maxDuration.isFinite, minDuration >= 3.0, maxDuration > minDuration else {
            throw CutBriefError.invalidDurationRange(minDuration, maxDuration)
        }
    }

    /// Deterministic SHA-256 hex digest of the semantic Cut Brief fields (excluding `answeredAt`).
    public var hash: String {
        let canonicalMust = Self.normalizeTerms(mustInclude).map { $0.lowercased() }.sorted().joined(separator: ",")
        let canonicalExclude = Self.normalizeTerms(exclude).map { $0.lowercased() }.sorted().joined(separator: ",")
        let cta = (callToAction ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonical = [
            "platform=\(platform.rawValue)",
            "count=\(targetClipCount)",
            String(format: "min=%.3f", minDuration),
            String(format: "max=%.3f", maxDuration),
            "tone=\(tone.rawValue)",
            "must=\(canonicalMust)",
            "exclude=\(canonicalExclude)",
            "cta=\(cta)"
        ].joined(separator: "|")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func normalizeTerms(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let cleaned = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            let key = cleaned.lowercased()
            if seen.insert(key).inserted {
                result.append(cleaned)
            }
        }
        return result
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

// MARK: - Cut Brief Question Models & Deterministic Generator

public enum CutBriefQuestionKind: String, Codable, Equatable, Sendable {
    case choice
    case multiChoice = "multi_choice"
    case text
    case range
}

public struct CutBriefQuestion: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let prompt: String
    public let kind: CutBriefQuestionKind
    public let options: [String]
    public let suggestedDefault: String

    public init(
        id: String,
        prompt: String,
        kind: CutBriefQuestionKind,
        options: [String],
        suggestedDefault: String
    ) {
        self.id = id
        self.prompt = prompt
        self.kind = kind
        self.options = options
        self.suggestedDefault = suggestedDefault
    }

    public func jsonDictionary() -> [String: Any] {
        [
            "id": id,
            "prompt": prompt,
            "kind": kind.rawValue,
            "options": options,
            "suggested_default": suggestedDefault
        ]
    }
}

public enum CutBriefQuestionGenerator {
    public static let maxQuestions = 5

    private static let stopwords: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "they", "have", "were",
        "been", "what", "when", "where", "which", "while", "there", "their", "about",
        "would", "could", "should", "into", "your", "youre", "you", "just", "like",
        "really", "actually", "going", "know", "think", "because", "then", "than",
        "them", "these", "those", "very", "some", "more", "most", "much", "also",
        "only", "even", "over", "such", "make", "made", "well", "back", "down",
        "here", "will", "dont", "cant", "wont", "didnt", "doesnt", "isnt", "arent",
        "wasnt", "werent", "being", "doing", "having", "yeah", "okay", "right", "kind",
        "sort", "thing", "things", "people", "something", "everything", "nothing"
    ]

    /// Deterministically generates up to 5 targeted Cut Brief questions for fields still open.
    /// Skips fields already answered by `memory.cutBrief`, implied by `brandKit.defaultAspectRatio`,
    /// or stated explicitly in `memory.brief`.
    public static func questions(
        memory: ProjectMemory,
        transcript: CatchTranscriptDocument?,
        brandKit: BrandKit?,
        sourceDuration: Double
    ) -> [CutBriefQuestion] {
        // If a Cut Brief has already been saved, nothing remains open
        if memory.cutBrief != nil {
            return []
        }

        let briefText = memory.brief ?? ""
        let parsedBrief = parseBriefHints(from: briefText)
        let brandImpliedPlatform = impliedPlatform(from: brandKit)
        let resolvedPlatform = parsedBrief.platform ?? brandImpliedPlatform ?? .reels
        let suggestedCount = parsedBrief.clipCount ?? suggestedClipCount(for: sourceDuration)
        let suggestedRange = parsedBrief.durationRange ?? resolvedPlatform.defaultDurationRange
        let suggestedRangeStr = "\(Int(suggestedRange.min))-\(Int(suggestedRange.max))"
        let suggestedTone = parsedBrief.tone ?? .educational
        let topNGrams = extractTopNGrams(from: transcript?.words ?? [], limit: 8)

        var result: [CutBriefQuestion] = []

        // 1. Platform (skip when Brand Kit defaultAspectRatio implies one or brief states it)
        if brandImpliedPlatform == nil && parsedBrief.platform == nil {
            result.append(CutBriefQuestion(
                id: "platform",
                prompt: "Which destination platform are these clips for?",
                kind: .choice,
                options: CutBriefPlatform.allCases.map(\.rawValue),
                suggestedDefault: resolvedPlatform.rawValue
            ))
        }

        // 2. Target clip count (skip when brief explicitly states a count)
        if parsedBrief.clipCount == nil {
            result.append(CutBriefQuestion(
                id: "target_clip_count",
                prompt: "How many clips should we target from this episode?",
                kind: .choice,
                options: ["4", "6", "8", "10"],
                suggestedDefault: "\(suggestedCount)"
            ))
        }

        // 3. Duration range (skip when brief explicitly states seconds/range)
        if parsedBrief.durationRange == nil {
            var rangeOptions = ["20-45", "20-58", "20-60", "20-65", "30-90", "45-120"]
            if !rangeOptions.contains(suggestedRangeStr) {
                rangeOptions.insert(suggestedRangeStr, at: 0)
            }
            result.append(CutBriefQuestion(
                id: "duration_range",
                prompt: "Preferred clip length window (seconds)?",
                kind: .range,
                options: rangeOptions,
                suggestedDefault: suggestedRangeStr
            ))
        }

        // 4. Tone (skip when brief explicitly states a tone)
        if parsedBrief.tone == nil {
            result.append(CutBriefQuestion(
                id: "tone",
                prompt: "What tone should the moment scorer prioritize?",
                kind: .choice,
                options: CutBriefTone.allCases.map(\.rawValue),
                suggestedDefault: suggestedTone.rawValue
            ))
        }

        // 5. Must-include topics (derived from top 8 non-stopword transcript bigrams/trigrams)
        if !parsedBrief.hasExplicitMustInclude && result.count < maxQuestions {
            result.append(CutBriefQuestion(
                id: "must_include",
                prompt: "Any topics or phrases that must be included? (Optional)",
                kind: topNGrams.isEmpty ? .text : .multiChoice,
                options: topNGrams,
                suggestedDefault: ""
            ))
        }

        return Array(result.prefix(maxQuestions))
    }

    /// Builds a complete pre-filled `CutBrief` using saved answers, brief hints, Brand Kit, and episode duration.
    public static func suggestedCutBrief(
        memory: ProjectMemory,
        transcript: CatchTranscriptDocument?,
        brandKit: BrandKit?,
        sourceDuration: Double
    ) -> CutBrief {
        if let existing = memory.cutBrief {
            return existing
        }
        let parsed = parseBriefHints(from: memory.brief ?? "")
        let platform = parsed.platform ?? impliedPlatform(from: brandKit) ?? .reels
        let count = parsed.clipCount ?? suggestedClipCount(for: sourceDuration)
        let range = parsed.durationRange ?? platform.defaultDurationRange
        let tone = parsed.tone ?? .educational
        return CutBrief(
            platform: platform,
            targetClipCount: count,
            minDuration: range.min,
            maxDuration: range.max,
            tone: tone,
            mustInclude: parsed.mustInclude,
            exclude: parsed.exclude,
            callToAction: nil
        )
    }

    public static func suggestedClipCount(for sourceDuration: Double) -> Int {
        guard sourceDuration.isFinite, sourceDuration > 0 else { return 4 }
        let raw = Int((sourceDuration / 480.0).rounded())
        return max(4, min(10, raw))
    }

    public static func impliedPlatform(from brandKit: BrandKit?) -> CutBriefPlatform? {
        guard let ratio = brandKit?.defaultAspectRatio.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        switch ratio {
        case "16:9": return .youtube16x9
        case "4:5", "1:1": return .linkedin
        default: return nil // 9:16 spans shorts/reels/tiktok, so leave platform open unless brief specifies
        }
    }

    /// Extracts up to `limit` most frequent non-stopword bigrams and trigrams from timed transcript words.
    public static func extractTopNGrams(from words: [TranscriptWord], limit: Int = 8) -> [String] {
        guard !words.isEmpty, limit > 0 else { return [] }
        let cleanedTokens: [String] = words.compactMap { w in
            let lowered = w.text.lowercased()
            let scalars = lowered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" }
            let token = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            return token.isEmpty ? nil : token
        }
        guard cleanedTokens.count >= 2 else { return [] }

        var counts: [String: Int] = [:]
        for n in [2, 3] where cleanedTokens.count >= n {
            for i in 0...(cleanedTokens.count - n) {
                let slice = Array(cleanedTokens[i..<(i + n)])
                // Reject n-grams containing stopwords, very short tokens, or pure numbers
                let allMeaningful = slice.allSatisfy { tok in
                    tok.count >= 3 && !stopwords.contains(tok) && tok.rangeOfCharacter(from: .letters) != nil
                }
                guard allMeaningful else { continue }
                let phrase = slice.joined(separator: " ")
                counts[phrase, default: 0] += 1
            }
        }

        // Prefer phrases occurring >= 2 times; fall back to single-occurrence phrases if transcript is short
        let repeated = counts.filter { $0.value >= 2 }
        let pool = repeated.isEmpty ? counts : repeated

        let sorted = pool.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            let lhsWords = lhs.key.split(separator: " ").count
            let rhsWords = rhs.key.split(separator: " ").count
            if lhsWords != rhsWords { return lhsWords > rhsWords }
            return lhs.key < rhs.key
        }

        var selected: [String] = []
        for (phrase, _) in sorted {
            // Avoid redundant bigram completely contained inside an already-picked trigram
            if selected.contains(where: { $0.contains(phrase) }) {
                continue
            }
            selected.append(phrase)
            if selected.count >= limit { break }
        }
        return selected
    }

    // MARK: - Brief Text Keyword Hints

    private struct BriefHints {
        var platform: CutBriefPlatform?
        var clipCount: Int?
        var durationRange: (min: Double, max: Double)?
        var tone: CutBriefTone?
        var mustInclude: [String] = []
        var exclude: [String] = []
        var hasExplicitMustInclude: Bool = false
    }

    private static func parseBriefHints(from brief: String) -> BriefHints {
        var hints = BriefHints()
        let trimmed = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return hints }
        let lower = trimmed.lowercased()

        // Platform detection
        if matchesWholeWord(lower, "linkedin") {
            hints.platform = .linkedin
        } else if matchesWholeWord(lower, "tiktok") || lower.contains("tik tok") {
            hints.platform = .tiktok
        } else if lower.contains("youtube shorts") || matchesWholeWord(lower, "shorts") {
            hints.platform = .shorts
        } else if matchesWholeWord(lower, "reels") || matchesWholeWord(lower, "instagram") {
            hints.platform = .reels
        } else if lower.contains("youtube 16:9") || lower.contains("16:9") || matchesWholeWord(lower, "landscape") {
            hints.platform = .youtube16x9
        }

        // Clip count detection: e.g. "6 clips", "8 shorts", "5 reels"
        if let regex = try? NSRegularExpression(pattern: #"\b([1-9]|1[0-9]|20)\s+(?:clips?|shorts?|reels?|cuts?|moments?)\b"#, options: .caseInsensitive) {
            let ns = NSRange(lower.startIndex..., in: lower)
            if let match = regex.firstMatch(in: lower, range: ns),
               let r = Range(match.range(at: 1), in: lower),
               let count = Int(lower[r]), (1...20).contains(count) {
                hints.clipCount = count
            }
        }

        // Duration range detection: "25-60 seconds", "30 to 90 sec", or single cap "60 seconds" / "45s"
        let rangeRegex = try? NSRegularExpression(pattern: #"\b(\d{1,3})\s*(?:-|–|to)\s*(\d{1,3})\s*(?:s|sec|secs|seconds)\b"#, options: .caseInsensitive)
        let singleRegex = try? NSRegularExpression(pattern: #"\b(\d{2,3})\s*(?:s|sec|secs|seconds)\b"#, options: .caseInsensitive)
        let nsLower = NSRange(lower.startIndex..., in: lower)
        if let match = rangeRegex?.firstMatch(in: lower, range: nsLower),
           let r1 = Range(match.range(at: 1), in: lower),
           let r2 = Range(match.range(at: 2), in: lower),
           let a = Double(lower[r1]), let b = Double(lower[r2]), a >= 3, b > a {
            hints.durationRange = (a, b)
        } else if let match = singleRegex?.firstMatch(in: lower, range: nsLower),
                  let r1 = Range(match.range(at: 1), in: lower),
                  let cap = Double(lower[r1]), cap >= 15, cap <= 300 {
            let minD = max(10.0, min(cap * 0.45, 30.0))
            hints.durationRange = (minD.rounded(), cap)
        }

        // Tone detection
        if matchesWholeWord(lower, "contrarian") || lower.contains("hot take") {
            hints.tone = .contrarian
        } else if matchesWholeWord(lower, "funny") || matchesWholeWord(lower, "humor") || matchesWholeWord(lower, "comedic") {
            hints.tone = .funny
        } else if matchesWholeWord(lower, "inspirational") || matchesWholeWord(lower, "motivational") {
            hints.tone = .inspirational
        } else if matchesWholeWord(lower, "story") || matchesWholeWord(lower, "storytelling") || matchesWholeWord(lower, "narrative") {
            hints.tone = .story
        } else if matchesWholeWord(lower, "educational") || matchesWholeWord(lower, "tutorial") || lower.contains("how-to") {
            hints.tone = .educational
        }

        // Explicit must-include / exclude lines
        for line in trimmed.components(separatedBy: .newlines) {
            let l = line.trimmingCharacters(in: .whitespaces)
            let ll = l.lowercased()
            if ll.hasPrefix("must include:") || ll.hasPrefix("focus on:") {
                let tail = l.split(separator: ":", maxSplits: 1).dropFirst().joined()
                let terms = tail.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !terms.isEmpty {
                    hints.mustInclude.append(contentsOf: terms)
                    hints.hasExplicitMustInclude = true
                }
            } else if ll.hasPrefix("exclude:") || ll.hasPrefix("avoid:") {
                let tail = l.split(separator: ":", maxSplits: 1).dropFirst().joined()
                let terms = tail.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !terms.isEmpty {
                    hints.exclude.append(contentsOf: terms)
                }
            }
        }

        return hints
    }

    private static func matchesWholeWord(_ text: String, _ term: String) -> Bool {
        CutBriefScoring.containsWholeWord(term, in: text)
    }
}

// MARK: - Brief-Aware Moment Scoring Post-Pass

public struct ScoredMomentCandidate: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var score: Double
    public var reasons: [String]
    public var hook: String
    public var title: String

    public init(
        start: Double,
        end: Double,
        score: Double,
        reasons: [String],
        hook: String,
        title: String
    ) {
        self.start = start
        self.end = end
        self.score = score
        self.reasons = reasons
        self.hook = hook
        self.title = title
    }
}

public struct CutBriefAdjustmentResult: Equatable, Sendable {
    public let candidates: [ScoredMomentCandidate]
    public let excludedCount: Int
}

public enum CutBriefScoring {
    public static let mustIncludeBoostPerTerm: Double = 15.0
    public static let mustIncludeBoostCap: Double = 30.0
    public static let toneBoost: Double = 5.0

    /// Adjusts scored candidate windows using the active `CutBrief`:
    /// - Drops any window matching an `exclude` term (counting drops in `excludedCount`)
    /// - Adds +15 per matching `mustInclude` term (capped at +30) with reason `matches brief: "<term>"`
    /// - Adds +5 tone boost reusing `ClipPipelineEngine` prefix/stat/contrarian-story matchers
    /// All term matching is case-insensitive on whole words.
    public static func adjust(
        candidates: [ScoredMomentCandidate],
        brief: CutBrief,
        words: [TranscriptWord]
    ) -> CutBriefAdjustmentResult {
        let mustTerms = CutBrief.normalizeTerms(brief.mustInclude)
        let excludeTerms = CutBrief.normalizeTerms(brief.exclude)

        var adjusted: [ScoredMomentCandidate] = []
        var excludedCount = 0

        for candidate in candidates {
            let windowWords = words.filter { $0.end > candidate.start + 0.01 && $0.start < candidate.end - 0.01 }
            let windowText = windowWords.map(\.text).joined(separator: " ")
            let openingText = windowWords
                .filter { $0.start <= candidate.start + 3.5 }
                .map(\.text)
                .joined(separator: " ")
            let windowLower = windowText.lowercased()
            let openingLower = openingText.lowercased()

            // 1. Exclude check (whole-word, case-insensitive)
            if excludeTerms.contains(where: { containsWholeWord($0, in: windowText) }) {
                excludedCount += 1
                continue
            }

            var updated = candidate

            // 2. mustInclude boost (+15 each, capped at +30)
            var mustBoost = 0.0
            for term in mustTerms where containsWholeWord(term, in: windowText) {
                if mustBoost < mustIncludeBoostCap {
                    mustBoost = min(mustIncludeBoostCap, mustBoost + mustIncludeBoostPerTerm)
                }
                updated.reasons.append("matches brief: \"\(term)\"")
            }
            updated.score += mustBoost

            // 3. Tone weight (+5) reusing ClipPipelineEngine helpers
            if matchesTone(brief.tone, openingLower: openingLower, windowLower: windowLower) {
                updated.score += toneBoost
                updated.reasons.append("matches tone: \(brief.tone.rawValue)")
            }

            adjusted.append(updated)
        }

        return CutBriefAdjustmentResult(candidates: adjusted, excludedCount: excludedCount)
    }

    public static func containsWholeWord(_ term: String, in text: String) -> Bool {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !text.isEmpty else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: trimmed)
        let pattern = "(?<![\\p{L}\\p{N}_])\(escaped)(?![\\p{L}\\p{N}_])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func matchesTone(_ tone: CutBriefTone, openingLower: String, windowLower: String) -> Bool {
        switch tone {
        case .educational:
            return ClipPipelineEngine.hasPrefixPhrase(openingLower, ["how ", "why ", "what ", "here's ", "step "])
                || ClipPipelineEngine.containsNumberOrStat(windowLower)
        case .contrarian:
            return ClipPipelineEngine.containsContrarianOrStoryTrigger(windowLower)
        case .story:
            return ClipPipelineEngine.containsContrarianOrStoryTrigger(windowLower)
                || ClipPipelineEngine.hasPrefixPhrase(openingLower, ["when ", "last ", "one day", "i remember", "imagine "])
        case .funny:
            return ["funny", "hilarious", "joke", "laugh", "laughing", "ridiculous"].contains {
                containsWholeWord($0, in: windowLower)
            }
        case .inspirational:
            return ClipPipelineEngine.containsContrarianOrStoryTrigger(windowLower)
                || ["possible", "believe", "dream", "transform", "achieve", "breakthrough"].contains {
                    containsWholeWord($0, in: windowLower)
                }
        }
    }
}
