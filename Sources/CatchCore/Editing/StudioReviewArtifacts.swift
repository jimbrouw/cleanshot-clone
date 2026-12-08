import Foundation

// MARK: - Storyboard Beat Map, Editor's Summary Notes & 4-Layer QA Report View Models

public enum StudioTone: String, Codable, Equatable, Sendable {
    case accent
    case green
    case amber
    case red
    case mute

    public init(rawTone: String?) {
        switch (rawTone ?? "").lowercased() {
        case "green": self = .green
        case "amber", "yellow", "orange": self = .amber
        case "red": self = .red
        case "mute", "muted", "gray": self = .mute
        default: self = .accent
        }
    }
}

public struct StudioBeatItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let start: Double
    public let end: Double?
    public let title: String
    public let subtitle: String
    public let kind: String // "card" | "callout" | "zoom" | "layout" | "beat"
    public let tone: StudioTone

    public init(
        id: String,
        start: Double,
        end: Double? = nil,
        title: String,
        subtitle: String,
        kind: String = "beat",
        tone: StudioTone = .accent
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.tone = tone
    }
}

public struct StudioEditorSummaryNote: Identifiable, Equatable, Sendable {
    public let id: String
    public let headline: String
    public let detail: String
    public let tone: StudioTone

    public init(id: String = UUID().uuidString, headline: String, detail: String, tone: StudioTone) {
        self.id = id
        self.headline = headline
        self.detail = detail
        self.tone = tone
    }
}

public struct ParsedQAIssue: Identifiable, Equatable, Sendable {
    public let id: String
    public let layer: String
    public let severity: String
    public let message: String
    public let timeSeconds: Double?

    public init(
        id: String = UUID().uuidString,
        layer: String,
        severity: String,
        message: String,
        timeSeconds: Double? = nil
    ) {
        self.id = id
        self.layer = layer
        self.severity = severity
        self.message = message
        self.timeSeconds = timeSeconds
    }
}

public struct ParsedQALayerCard: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let status: String // "pass" | "warn" | "fail" | "skipped"
    public let metrics: [String]
    public let issueCount: Int

    public init(id: String, title: String, status: String, metrics: [String] = [], issueCount: Int = 0) {
        self.id = id
        self.title = title
        self.status = status
        self.metrics = metrics
        self.issueCount = issueCount
    }
}

public struct ParsedQAReport: Equatable, Sendable {
    public let version: String
    public let verdict: String
    public let reportJSONPath: String
    public let reportMarkdownPath: String?
    public let layers: [ParsedQALayerCard]
    public let issues: [ParsedQAIssue]
    public let contactSheetImagePaths: [String]

    public init(
        version: String,
        verdict: String,
        reportJSONPath: String,
        reportMarkdownPath: String? = nil,
        layers: [ParsedQALayerCard],
        issues: [ParsedQAIssue],
        contactSheetImagePaths: [String]
    ) {
        self.version = version
        self.verdict = verdict
        self.reportJSONPath = reportJSONPath
        self.reportMarkdownPath = reportMarkdownPath
        self.layers = layers
        self.issues = issues
        self.contactSheetImagePaths = contactSheetImagePaths
    }
}

// MARK: - Artifact Loaders

public enum StudioReviewArtifactsLoader {
    /// Builds a clickable Beat Map combining `review/review-config.json` beats, `composition/storyboard.json`,
    /// and declarative `catch-edit-state.json` motion graphics, callouts, zooms, and layout switches.
    public static func loadBeats(in projectDir: URL, state: CatchEditProjectState?) -> [StudioBeatItem] {
        var items: [StudioBeatItem] = []
        var seenIDs = Set<String>()

        // 1. Check review/review-config.json `beats` (video-review-canvas format)
        let reviewConfigURL = CatchEditEngine.reviewDirURL(in: projectDir).appendingPathComponent("review-config.json")
        if let data = try? Data(contentsOf: reviewConfigURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rawBeats = json["beats"] as? [[String: Any]] {
            for (idx, beat) in rawBeats.enumerated() {
                let t = (beat["t"] as? Double) ?? Double(beat["t"] as? Int ?? 0)
                let title = (beat["n"] as? String) ?? "Beat \(idx + 1)"
                let desc = (beat["s"] as? String) ?? ""
                let tone = StudioTone(rawTone: beat["tone"] as? String)
                let id = "canvas-beat-\(idx)"
                if seenIDs.insert(id).inserted {
                    items.append(StudioBeatItem(id: id, start: t, title: title, subtitle: desc, kind: "beat", tone: tone))
                }
            }
        }

        // 2. Declarative state elements (Motion Graphics, Callouts, Zooms, Layout Switches)
        if let state {
            for mg in state.motionGraphics where seenIDs.insert(mg.id).inserted {
                let tone: StudioTone = mg.takeover ? .amber : .accent
                items.append(StudioBeatItem(
                    id: mg.id,
                    start: mg.start,
                    end: mg.end,
                    title: mg.title ?? mg.template.replacingOccurrences(of: "_", with: " ").capitalized,
                    subtitle: mg.subtitle ?? (mg.takeover ? "Full-screen graphic takeover" : "Motion graphic card"),
                    kind: "card",
                    tone: tone
                ))
            }
            for callout in state.callouts where seenIDs.insert(callout.id).inserted {
                items.append(StudioBeatItem(
                    id: callout.id,
                    start: callout.start,
                    end: callout.end,
                    title: callout.text,
                    subtitle: "Callout (\(callout.style))",
                    kind: "callout",
                    tone: .green
                ))
            }
            for zoom in state.zooms where seenIDs.insert(zoom.id).inserted {
                items.append(StudioBeatItem(
                    id: zoom.id,
                    start: zoom.start,
                    end: zoom.end,
                    title: String(format: "%.2f× Zoom Punch-In", zoom.scale),
                    subtitle: String(format: "Target (%.0f%%, %.0f%%)", zoom.targetX * 100, zoom.targetY * 100),
                    kind: "zoom",
                    tone: .mute
                ))
            }
            for seg in state.layoutSegments where seenIDs.insert(seg.id).inserted {
                items.append(StudioBeatItem(
                    id: seg.id,
                    start: seg.start,
                    end: seg.end,
                    title: "Layout · \(seg.layout.replacingOccurrences(of: "_", with: " "))",
                    subtitle: "Transition: \(seg.transition ?? "spring")",
                    kind: "layout",
                    tone: .accent
                ))
            }
        }

        // 3. Any extra elements in composition/storyboard.json
        let sbURL = CatchEditEngine.compositionDirURL(in: projectDir).appendingPathComponent("storyboard.json")
        if let data = try? Data(contentsOf: sbURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let elements = json["elements"] as? [[String: Any]] {
            for (idx, el) in elements.enumerated() {
                let id = (el["id"] as? String) ?? "sb-\(idx)"
                guard seenIDs.insert(id).inserted else { continue }
                let start = (el["start"] as? Double) ?? 0
                let end = el["end"] as? Double
                let title = (el["title"] as? String) ?? (el["label"] as? String) ?? id
                let sub = (el["description"] as? String) ?? (el["mode"] as? String) ?? "Storyboard element"
                let tone = StudioTone(rawTone: el["tone"] as? String)
                items.append(StudioBeatItem(id: id, start: start, end: end, title: title, subtitle: sub, kind: "card", tone: tone))
            }
        }

        return items.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.id < rhs.id
        }
    }

    /// Generates Editor's Summary Cards (matching `video-review-canvas` `notes`) showing cuts count,
    /// time removed, runtime, and items needing human decision.
    public static func buildEditorSummaryNotes(
        in projectDir: URL,
        state: CatchEditProjectState?,
        edl: CatchEDLFile?,
        openNotesCount: Int,
        qaVerdict: String?
    ) -> [StudioEditorSummaryNote] {
        var result: [StudioEditorSummaryNote] = []

        // 1. Pull any explicit `notes` from `review/review-config.json`
        let reviewConfigURL = CatchEditEngine.reviewDirURL(in: projectDir).appendingPathComponent("review-config.json")
        if let data = try? Data(contentsOf: reviewConfigURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rawNotes = json["notes"] as? [[String: Any]] {
            for (idx, item) in rawNotes.enumerated() {
                let headline = (item["n"] as? String) ?? "Editor Note"
                let rawBody = (item["b"] as? String) ?? ""
                let cleanBody = rawBody.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                let tone = StudioTone(rawTone: item["tone"] as? String)
                result.append(StudioEditorSummaryNote(
                    id: "canvas-note-\(idx)",
                    headline: headline,
                    detail: cleanBody,
                    tone: tone
                ))
            }
        }

        // 2. Synthesize live telemetry from EDL + state + QA + open revision notes
        if let edl {
            let cutCount = edl.cuts.count
            let removedSeconds = max(0, edl.source_duration - edl.output_duration)
            let silenceCuts = edl.cuts.filter { $0.origin == "silence" }.count
            let manualCuts = cutCount - silenceCuts
            if cutCount > 0 {
                result.append(StudioEditorSummaryNote(
                    id: "edl-summary",
                    headline: "\(cutCount) cut\(cutCount == 1 ? "" : "s"), \(String(format: "%.2fs", removedSeconds)) removed · Output \(VideoThumbnailMetadata.formatDuration(edl.output_duration))",
                    detail: "\(silenceCuts) silence tighten cut(s), \(manualCuts) transcript/manual cut(s). Raw source media remains untouched.",
                    tone: .green
                ))
            } else if edl.source_duration > 0 {
                result.append(StudioEditorSummaryNote(
                    id: "edl-uncut",
                    headline: "Uncut source timeline · \(VideoThumbnailMetadata.formatDuration(edl.source_duration))",
                    detail: "No EDL cuts applied yet. Select words below to cut or run Tighten Silences.",
                    tone: .mute
                ))
            }
        }

        if let qaVerdict {
            switch qaVerdict.uppercased() {
            case "FAIL":
                result.append(StudioEditorSummaryNote(
                    id: "qa-decision",
                    headline: "4-Layer QA flagged blocking issues",
                    detail: "Open the Review & QA tab to inspect flagged timestamps and frame grabs before delivering.",
                    tone: .red
                ))
            case "PASS_WITH_WARNINGS":
                result.append(StudioEditorSummaryNote(
                    id: "qa-warn",
                    headline: "QA passed with advisory warnings",
                    detail: "Technical & transcript seam checks passed; review advisory notes in the Review & QA tab.",
                    tone: .amber
                ))
            default:
                break
            }
        }

        if openNotesCount > 0 {
            result.append(StudioEditorSummaryNote(
                id: "open-notes",
                headline: "\(openNotesCount) open reviewer note\(openNotesCount == 1 ? "" : "s") awaiting revision",
                detail: "Run a Stage 6 Revision Round from the Review & QA tab to resolve every open note with before/after evidence.",
                tone: .amber
            ))
        }

        if let state, state.brandKitID == nil {
            result.append(StudioEditorSummaryNote(
                id: "brand-decision",
                headline: "No Brand Kit assigned yet",
                detail: "Pick a Brand Kit in the Create tab to apply palette, typography, logo, and 9:16 safe zones.",
                tone: .amber
            ))
        }

        return result
    }

    /// Parses `qa/<version>/qa-report.json` and discovers contact-sheet PNG stills in `qa/<version>/inspect/`.
    public static func loadQAReport(at reportJSONPath: String, version: String) -> ParsedQAReport? {
        let jsonURL = URL(fileURLWithPath: reportJSONPath)
        guard FileManager.default.fileExists(atPath: jsonURL.path),
              let data = try? Data(contentsOf: jsonURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let verdict = (obj["verdict"] as? String) ?? "UNKNOWN"
        let mdURL = jsonURL.deletingPathExtension().appendingPathExtension("md")
        let mdPath = FileManager.default.fileExists(atPath: mdURL.path) ? mdURL.path : nil

        var issues: [ParsedQAIssue] = []
        if let rawIssues = obj["issues"] as? [[String: Any]] {
            for (idx, item) in rawIssues.enumerated() {
                let layer = (item["layer"] as? String) ?? (item["source"] as? String) ?? "qa"
                let sev = ((item["severity"] as? String) ?? "medium").uppercased()
                let msg = (item["message"] as? String) ?? (item["summary"] as? String) ?? (item["description"] as? String) ?? (item["code"] as? String) ?? "Issue detected"
                let timeWindow = item["timeWindow"] as? [String: Any]
                let t = numericDouble(timeWindow?["start"])
                    ?? numericDouble(item["timestamp"])
                    ?? numericDouble(item["time"])
                    ?? numericDouble(item["start"])
                    ?? numericDouble(item["t"])
                issues.append(ParsedQAIssue(
                    id: (item["id"] as? String) ?? "issue-\(idx)",
                    layer: layer,
                    severity: sev,
                    message: msg,
                    timeSeconds: t
                ))
            }
        }

        let layersDict = obj["layers"] as? [String: Any] ?? [:]
        let orderedLayers: [(key: String, title: String)] = [
            ("technical", "Layer 1 · Technical (dB / Freeze / Black)"),
            ("transcript", "Layer 2 · Transcript Seam Checks"),
            ("semantic", "Layer 3 · Semantic Watch/Listen"),
            ("frames", "Layer 4 · Frame & Safe-Zone Checks")
        ]

        var layerCards: [ParsedQALayerCard] = []
        for (key, title) in orderedLayers {
            let entry = layersDict[key] as? [String: Any]
            let status = (entry?["status"] as? String) ?? "skipped"
            var metrics: [String] = []
            if let stats = entry?["metrics"] as? [String: Any] ?? entry?["stats"] as? [String: Any] ?? entry {
                if let lufs = numericDouble(stats["integratedLufs"]) ?? numericDouble(stats["lufs"]) {
                    metrics.append(String(format: "%.1f LUFS", lufs))
                }
                if let peak = numericDouble(stats["truePeakDb"]) ?? numericDouble(stats["truePeak"]) ?? numericDouble(stats["maxVolumeDb"]) {
                    metrics.append(String(format: "Peak %.1f dB", peak))
                }
                if let black = stats["blackFrames"] as? Int {
                    metrics.append("Black: \(black)")
                }
                if let freeze = stats["freezeFrames"] as? Int {
                    metrics.append("Freeze: \(freeze)")
                }
                if let seams = stats["seamsChecked"] as? Int {
                    metrics.append("Seams: \(seams)")
                }
                if let summary = entry?["summary"] as? String, !summary.isEmpty {
                    metrics.append(summary)
                } else if let reason = entry?["reason"] as? String, !reason.isEmpty {
                    metrics.append(reason)
                }
            }
            let count = issues.filter { $0.layer.lowercased().contains(key) }.count
            layerCards.append(ParsedQALayerCard(
                id: key,
                title: title,
                status: status,
                metrics: metrics,
                issueCount: count
            ))
        }

        // Discover PNG contact-sheet stills in `inspect/` or sibling QA directory
        let qaVersionDir = jsonURL.deletingLastPathComponent()
        let inspectDir = qaVersionDir.appendingPathComponent("inspect", isDirectory: true)
        var stills: [String] = []
        for dir in [inspectDir, qaVersionDir] {
            if let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                let pngs = entries
                    .filter { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                    .map(\.path)
                stills.append(contentsOf: pngs)
            }
        }

        return ParsedQAReport(
            version: version,
            verdict: verdict,
            reportJSONPath: reportJSONPath,
            reportMarkdownPath: mdPath,
            layers: layerCards,
            issues: issues,
            contactSheetImagePaths: Array(NSOrderedSet(array: stills).compactMap { $0 as? String })
        )
    }

    private static func numericDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }
}
