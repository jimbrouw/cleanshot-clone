import Foundation

// MARK: - Outcome-Driven Creative Edit Lanes (Backed by Tools/video-editor-agent/.claude/skills/)

public enum SkillLaneID: String, Codable, CaseIterable, Identifiable, Sendable {
    case autoFullEdit = "video-edit-pipeline"
    case brandedAdEdit = "branded-ad-edit"
    case cloneReferenceReel = "reel-style-clone"
    case creatorSignatureReel = "reel-recut"
    case screenCameraDemo = "arcads-video-edit"
    case podcastHookSplitter = "hook-splitter"
    case hookABVariations = "hook-variations"
    case imageOverlayEssay = "talking-head-image-overlays"
    case aiAudioPolish = "ai-audio-sound-design"

    public var id: String { rawValue }
}

public struct SkillLaneDefinition: Identifiable, Equatable, Sendable {
    public let id: SkillLaneID
    public let title: String
    public let tagline: String
    public let detailDescription: String
    public let symbol: String
    public let accentHex: String
    public let primarySkillSlug: String
    public let supportingSkillSlugs: [String]
    public let editorPyLane: String
    public let requiresReferenceReel: Bool
    public let prefersBrandKit: Bool
    public let recommendedAspectRatio: String
    public let outputSummary: String

    public var allSkillSlugs: [String] {
        [primarySkillSlug] + supportingSkillSlugs
    }

    public func skillMarkdownURLs(toolkitRoot: URL) -> [URL] {
        allSkillSlugs.map { slug in
            toolkitRoot
                .appendingPathComponent(".claude", isDirectory: true)
                .appendingPathComponent("skills", isDirectory: true)
                .appendingPathComponent(slug, isDirectory: true)
                .appendingPathComponent("SKILL.md")
        }
    }
}

public struct SkillEditPromptContext: Sendable {
    public let lane: SkillLaneDefinition
    public let takeURL: URL
    public let projectDir: URL
    public let toolkitRoot: URL?
    public let brandKit: BrandKit?
    public let referenceReel: String?
    public let cropMode: String?
    public let aspectRatio: String
    public let customInstructions: String
    public let openRevisionNotes: [RevisionLedgerNote]
    public let isRevisionRound: Bool
    public let revisionFrameGrabPaths: [String: String] // noteID -> PNG path
    public let projectMemory: ProjectMemory?
    public let mcpScriptPath: String?
    public let mcpSocketPath: String
    /// Validated Python interpreter from Video Studio Settings / runtime resolution (nil = unavailable).
    public let pythonExecutablePath: String?

    public init(
        lane: SkillLaneDefinition,
        takeURL: URL,
        projectDir: URL,
        toolkitRoot: URL? = nil,
        brandKit: BrandKit? = nil,
        referenceReel: String? = nil,
        cropMode: String? = nil,
        aspectRatio: String = "9:16",
        customInstructions: String = "",
        openRevisionNotes: [RevisionLedgerNote] = [],
        isRevisionRound: Bool = false,
        revisionFrameGrabPaths: [String: String] = [:],
        projectMemory: ProjectMemory? = nil,
        mcpScriptPath: String? = nil,
        mcpSocketPath: String = "/tmp/catch-studio-\(getuid())/bridge.sock",
        pythonExecutablePath: String? = nil
    ) {
        self.lane = lane
        self.takeURL = takeURL
        self.projectDir = projectDir
        self.toolkitRoot = toolkitRoot
        self.brandKit = brandKit
        self.referenceReel = referenceReel
        self.cropMode = cropMode
        self.aspectRatio = aspectRatio
        self.customInstructions = customInstructions
        self.openRevisionNotes = openRevisionNotes
        self.isRevisionRound = isRevisionRound
        self.revisionFrameGrabPaths = revisionFrameGrabPaths
        self.projectMemory = projectMemory
        self.mcpScriptPath = mcpScriptPath ?? Self.resolveDefaultMCPScriptPath(toolkitRoot: toolkitRoot)
        self.mcpSocketPath = mcpSocketPath
        let trimmedPython = pythonExecutablePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pythonExecutablePath = (trimmedPython?.isEmpty ?? true) ? nil : trimmedPython
    }

    public static func resolveDefaultMCPScriptPath(toolkitRoot: URL?) -> String? {
        if let toolkitRoot {
            // toolkitRoot is usually <repo>/Tools/video-editor-agent
            let repoRoot = toolkitRoot.deletingLastPathComponent().deletingLastPathComponent()
            let candidate = repoRoot.appendingPathComponent("scripts/catch-studio-mcp.py")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate.path
            }
        }
        let cwdCandidate = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/catch-studio-mcp.py")
        if FileManager.default.fileExists(atPath: cwdCandidate.path) {
            return cwdCandidate.path
        }
        return nil
    }
}

public enum SkillLaneCatalog {
    public static let lanes: [SkillLaneDefinition] = [
        SkillLaneDefinition(
            id: .autoFullEdit,
            title: "Auto Full Edit",
            tagline: "End-to-end intake → style → build → sound → 4-layer QA → review",
            detailDescription: "Automatically routes raw footage, optional reference reel, and Brand Kit through the full production pipeline with verified MP4 pixels and dB.",
            symbol: "wand.and.stars",
            accentHex: "#3B82F6",
            primarySkillSlug: "video-edit-pipeline",
            supportingSkillSlugs: ["video-qa", "video-review-canvas"],
            editorPyLane: "branded-ad-edit",
            requiresReferenceReel: false,
            prefersBrandKit: true,
            recommendedAspectRatio: "9:16",
            outputSummary: "Finished mastered cut + 4-layer QA + Review Canvas"
        ),
        SkillLaneDefinition(
            id: .brandedAdEdit,
            title: "Branded Motion-Graphics Ad",
            tagline: "4-mode framing grammar, card-per-spoken-line, karaoke captions & SFX",
            detailDescription: "Uses split, solo, full-bleed, and takeover framing modes with a designed motion-graphic card per spoken line, word-synced karaoke captions, and ducked music + SFX.",
            symbol: "sparkles.rectangle.stack",
            accentHex: "#8B5CF6",
            primarySkillSlug: "branded-ad-edit",
            supportingSkillSlugs: ["sound-design", "video-qa", "video-review-canvas"],
            editorPyLane: "branded-ad-edit",
            requiresReferenceReel: false,
            prefersBrandKit: true,
            recommendedAspectRatio: "9:16",
            outputSummary: "1080×1920 ad cut + storyboard.json + SFX mix"
        ),
        SkillLaneDefinition(
            id: .cloneReferenceReel,
            title: "Clone Reference Reel",
            tagline: "Extract frame-by-frame STYLE-GUIDE.md and build to match",
            detailDescription: "Reverse-engineers a reference reel's pacing, framing grammar, captions, card style, palette, and sound character into STYLE-GUIDE.md, then builds your edit to match.",
            symbol: "doc.on.doc.fill",
            accentHex: "#EC4899",
            primarySkillSlug: "reel-style-clone",
            supportingSkillSlugs: ["branded-ad-edit", "sound-design", "video-qa"],
            editorPyLane: "branded-ad-edit",
            requiresReferenceReel: true,
            prefersBrandKit: true,
            recommendedAspectRatio: "9:16",
            outputSummary: "STYLE-GUIDE.md + style-matched master MP4"
        ),
        SkillLaneDefinition(
            id: .creatorSignatureReel,
            title: "Creator Signature Reel",
            tagline: "Title banner, surgical silence/pacing cuts, callouts & karaoke",
            detailDescription: "Tightens silences and retakes using cumulative EDL remapping, adds a crisp title banner, timely callout cards, and word-synced karaoke captions.",
            symbol: "scissors.badge.ellipsis",
            accentHex: "#F59E0B",
            primarySkillSlug: "reel-recut",
            supportingSkillSlugs: ["edl-tighten", "video-qa", "video-review-canvas"],
            editorPyLane: "reel-recut",
            requiresReferenceReel: false,
            prefersBrandKit: true,
            recommendedAspectRatio: "9:16",
            outputSummary: "Tightened signature reel + remapped captions"
        ),
        SkillLaneDefinition(
            id: .screenCameraDemo,
            title: "Screen + Camera Demo",
            tagline: "Multi-stream screen + ISO camera → locked EDL → zooms & layout switches",
            detailDescription: "Assembles multi-stream screen + 4K camera + mic stems into a locked EDL base cut, then adds Tella-style layout switches, region zooms, and callout badges.",
            symbol: "rectangle.inset.filled.and.person.filled",
            accentHex: "#06B6D4",
            primarySkillSlug: "arcads-video-edit",
            supportingSkillSlugs: ["edl-tighten", "video-qa"],
            editorPyLane: "arcads-video-edit",
            requiresReferenceReel: false,
            prefersBrandKit: false,
            recommendedAspectRatio: "16:9",
            outputSummary: "Polished product demo with dynamic layouts"
        ),
        SkillLaneDefinition(
            id: .podcastHookSplitter,
            title: "Podcast / Hook Splitter",
            tagline: "Long episode or multi-hook take → scored 9:16 clips + batch QA",
            detailDescription: "Scores self-contained hooks and moments with waveform-snapped boundaries, previews 9:16 Zoom vs Blur-Pad crops, renders batch clips, and exports Premiere lists.",
            symbol: "film.stack",
            accentHex: "#10B981",
            primarySkillSlug: "hook-splitter",
            supportingSkillSlugs: ["edl-tighten", "naming-convention", "video-qa"],
            editorPyLane: "hook-splitter",
            requiresReferenceReel: false,
            prefersBrandKit: true,
            recommendedAspectRatio: "9:16",
            outputSummary: "Batch 9:16 clips + SRT/VTT + Premiere CSV"
        ),
        SkillLaneDefinition(
            id: .hookABVariations,
            title: "Hook A/B Variations",
            tagline: "1 approved body × N openers, loudness-matched & AVFoundation-verified",
            detailDescription: "Joins alternate opening hooks onto an approved body cut cleanly, loudness-matches each opener, verifies with AVFoundation, and names deliverables consistently.",
            symbol: "arrow.triangle.branch",
            accentHex: "#6366F1",
            primarySkillSlug: "hook-variations",
            supportingSkillSlugs: ["naming-convention", "video-qa"],
            editorPyLane: "hook-variations",
            requiresReferenceReel: false,
            prefersBrandKit: false,
            recommendedAspectRatio: "9:16",
            outputSummary: "Named hook A/B batch verified for playback"
        ),
        SkillLaneDefinition(
            id: .imageOverlayEssay,
            title: "Image-Overlay Essay",
            tagline: "Uncut take with hard-cut inserts, skeleton-UI cards & early CTA",
            detailDescription: "Keeps natural spoken pauses intact while layering hard-cut visual inserts above the eyeline, opaque skeleton-UI cards, karaoke captions, and an early CTA banner.",
            symbol: "photo.stack.fill",
            accentHex: "#14B8A6",
            primarySkillSlug: "talking-head-image-overlays",
            supportingSkillSlugs: ["video-qa", "video-review-canvas"],
            editorPyLane: "talking-head-image-overlays",
            requiresReferenceReel: false,
            prefersBrandKit: true,
            recommendedAspectRatio: "9:16",
            outputSummary: "Uncut visual essay with timed graphic overlays"
        ),
        SkillLaneDefinition(
            id: .aiAudioPolish,
            title: "AI Audio Polish",
            tagline: "Natural room ambience, subtle reverb, cleanup & loudness master",
            detailDescription: "Upgrades sterile or AI-generated voice audio with natural room tone, micro-reverb, watermark whine cleanup, and -14 LUFS mastering without touching picture.",
            symbol: "waveform.circle.fill",
            accentHex: "#F97316",
            primarySkillSlug: "ai-audio-sound-design",
            supportingSkillSlugs: ["video-qa"],
            editorPyLane: "ai-audio-sound-design",
            requiresReferenceReel: false,
            prefersBrandKit: false,
            recommendedAspectRatio: "9:16",
            outputSummary: "Picture-untouched audio master (-14 LUFS)"
        )
    ]

    public static func lane(for id: SkillLaneID) -> SkillLaneDefinition {
        lanes.first(where: { $0.id == id }) ?? lanes[0]
    }

    public static func lane(matchingRawID raw: String) -> SkillLaneDefinition {
        if let id = SkillLaneID(rawValue: raw) {
            return lane(for: id)
        }
        return lanes.first(where: { $0.primarySkillSlug == raw || $0.editorPyLane == raw }) ?? lanes[0]
    }

    /// Returns any missing `SKILL.md` URLs across all 9 registered lanes for `toolkitRoot`.
    public static func missingSkillPaths(toolkitRoot: URL) -> [URL] {
        var missing: [URL] = []
        var seen = Set<String>()
        for lane in lanes {
            for url in lane.skillMarkdownURLs(toolkitRoot: toolkitRoot) {
                if seen.insert(url.path).inserted, !FileManager.default.fileExists(atPath: url.path) {
                    missing.append(url)
                }
            }
        }
        return missing
    }

    /// Builds a structured prompt for local agent CLIs (`claude`, `codex`, `gemini`) or external IDE handoff,
    /// injecting `catch-studio` MCP tools, exact `SKILL.md` paths, Brand Kit, Reference Reel,
    /// crop preference, and open revision notes + frame grabs.
    public static func buildStructuredPrompt(context: SkillEditPromptContext) -> String {
        var lines: [String] = []
        if context.isRevisionRound {
            lines.append("Run a Stage 6 Revision Round on the selected Catch video take using the `catch-studio` MCP tools and vendored skill workflows.")
        } else {
            lines.append("Edit the selected Catch video take using the `catch-studio` MCP tools and the vendored `\(context.lane.primarySkillSlug)` workflow.")
        }
        lines.append("")
        lines.append("## Project & Media Context")
        lines.append("- Creative Lane: \(context.lane.title) (`\(context.lane.primarySkillSlug)`)")
        lines.append("- Raw Source Take (IMMUTABLE — never overwrite): `\(context.takeURL.path)`")
        lines.append("- Sidecar Project Dir: `\(context.projectDir.path)`")
        lines.append("- Target Aspect Ratio: `\(context.aspectRatio)`")
        if let crop = context.cropMode, !crop.isEmpty {
            lines.append("- Selected Crop Mode: `\(crop)`")
        }

        if let toolkitRoot = context.toolkitRoot {
            let skillPaths = context.lane.skillMarkdownURLs(toolkitRoot: toolkitRoot)
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !skillPaths.isEmpty {
                lines.append("")
                lines.append("## Required Specialist Skill Instructions (Read First)")
                for url in skillPaths {
                    lines.append("- `\(url.path)`")
                }
            }
        }

        if let kit = context.brandKit {
            lines.append("")
            lines.append("## Active Brand Kit")
            lines.append("- Name: \(kit.name) (slug: `\(kit.slug)`)")
            lines.append("- Palette: primary `\(kit.primaryColor)`, secondary `\(kit.secondaryColor)`, accent `\(kit.accentColor)`, text `\(kit.textColor)`")
            lines.append("- Typography: `\(kit.fontFamily)` (hook headline \(Int(kit.hookHeadlineFontSize))px)")
            lines.append("- Captions: style=`\(kit.captionConfig.style)`, highlight=`\(kit.captionConfig.highlightColor)`, maxWords=\(kit.captionConfig.maxWordsPerLine)")
            lines.append("- Default Crop: `\(kit.cropMode)`")
            if let logo = kit.logoPath, !logo.isEmpty {
                lines.append("- Logo: `\(logo)` (\(kit.logoPosition))")
            }
            if let music = kit.musicBedPath, !music.isEmpty {
                lines.append("- Music Bed: `\(music)` (duck \(String(format: "%.1f", kit.musicGainDB)) dB)")
            }
            if !kit.datedRules.isEmpty {
                lines.append("- Dated Brand Rules:")
                for rule in kit.datedRules.suffix(6) {
                    lines.append("  - [\(rule.date)] \(rule.rule)")
                }
            }
        }

        if let ref = context.referenceReel?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
            lines.append("")
            lines.append("## Reference Reel (Stage 1: reel-style-clone)")
            lines.append("- Reference: `\(ref)`")
            lines.append("- Action: Reverse-engineer frame by frame into `\(context.projectDir.appendingPathComponent("STYLE-GUIDE.md").path)` before storyboarding and composing.")
        }

        let trimmedNotes = context.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            lines.append("")
            lines.append("## Director / Edit Notes")
            lines.append(trimmedNotes)
        }

        if let memory = context.projectMemory {
            let hasBrief = !(memory.brief?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasMemoryContent = hasBrief || memory.cutBrief != nil || !memory.notes.isEmpty || !memory.referenceLinks.isEmpty || !memory.decisions.isEmpty
            if hasMemoryContent {
                lines.append("")
                lines.append("## Project Memory, Cut Brief & Decisions (`project-memory.json`)")
                if let brief = memory.brief?.trimmingCharacters(in: .whitespacesAndNewlines), !brief.isEmpty {
                    let excerpt = brief.count > 2000 ? String(brief.prefix(2000)) + "…" : brief
                    lines.append("- Project Brief: \(excerpt)")
                }
                if let cb = memory.cutBrief {
                    lines.append("- Active Cut Brief (hash `\(cb.hash.prefix(12))`): platform=`\(cb.platform.rawValue)`, targetClips=\(cb.targetClipCount), duration=\(Int(cb.minDuration))–\(Int(cb.maxDuration))s, tone=`\(cb.tone.rawValue)`")
                    if !cb.mustInclude.isEmpty {
                        lines.append("  - Must Include: \(cb.mustInclude.joined(separator: ", "))")
                    }
                    if !cb.exclude.isEmpty {
                        lines.append("  - Exclude: \(cb.exclude.joined(separator: ", "))")
                    }
                    if let cta = cb.callToAction, !cta.isEmpty {
                        lines.append("  - Call to Action: \(cta)")
                    }
                }
                if !memory.notes.isEmpty {
                    lines.append("- Project Notes:")
                    for note in memory.notes.suffix(8) {
                        lines.append("  - [\(note.source.rawValue)] \(note.text)")
                    }
                }
                if !memory.referenceLinks.isEmpty {
                    lines.append("- Reference Links (stored context):")
                    for link in memory.referenceLinks.prefix(8) {
                        let label = link.title.map { "\($0): \(link.url)" } ?? link.url
                        lines.append("  - \(label)")
                    }
                }
                if !memory.decisions.isEmpty {
                    lines.append("- Recent Clip Decisions:")
                    for dec in memory.decisions.suffix(10) {
                        let clipPrefix = dec.clipID.map { "[\($0)] " } ?? ""
                        lines.append("  - \(clipPrefix)(\(dec.kind.rawValue)) \(dec.summary)")
                    }
                }
            }
        }

        if !context.openRevisionNotes.isEmpty {
            lines.append("")
            lines.append("## Open Revision Notes (revision-ledger.json — Address Every Note With Rendered Evidence)")
            for (idx, note) in context.openRevisionNotes.enumerated() {
                let tc = HyperFramesFrameMarker.formatTimecode(note.t)
                var line = "\(idx + 1). [id:\(note.id)] (\(note.version) @ \(tc) · f\(note.frame)): \(note.text)"
                if let grabPath = context.revisionFrameGrabPaths[note.id] ?? note.frameGrabPath {
                    line += " — Before frame grab: `\(grabPath)`"
                }
                lines.append(line)
            }
            lines.append("- Update `\(RevisionLedgerStore.ledgerFileURL(in: context.projectDir).path)` with before/after frame evidence for every addressed note.")
        }

        lines.append("")
        lines.append("## Catch Studio MCP Configuration")
        let mcpScript = context.mcpScriptPath ?? "scripts/catch-studio-mcp.py"
        lines.append("- Bridge Socket: `\(context.mcpSocketPath)`")
        if let python = context.pythonExecutablePath {
            lines.append("- MCP Server Entry (`catch-studio`):")
            lines.append("```json")
            lines.append(Self.mcpServerConfigJSON(pythonExecutable: python, scriptPath: mcpScript))
            lines.append("```")
        } else {
            lines.append("- MCP Server Entry (`catch-studio`): unavailable — no validated Python 3 runtime is configured. Set the Python path in Catch Settings › Video Studio (Runtime Doctor) before connecting the `catch-studio` MCP server.")
        }

        lines.append("")
        lines.append("## Execution Contract")
        lines.append("1. Preserve raw source media untouched; write all edits into `\(context.projectDir.path)` using one cumulative source-time `edl.json`.")
        lines.append("2. Use `catch-studio` MCP tools (`selected_take`, `init_edit_project`, `transcribe_take`, `cut_by_transcript` / `tighten_pauses`, `set_layout_and_framing`, `add_zoom`, `add_callout`, `set_captions`, `add_motion_graphics`, `render_take`, `qa_take`, `import_edited_take`, `open_review`).")
        lines.append("3. Render to a NEW immutable versioned file (`renders/vN.mp4`), run 4-layer `tools/video-qa`, and call `import_edited_take` so Catch switches playback to the new version automatically.")
        return lines.joined(separator: "\n")
    }

    /// JSON-encodes the `catch-studio` MCP server entry so interpreter and script paths containing
    /// spaces, quotes or backslashes round-trip exactly.
    public static func mcpServerConfigJSON(pythonExecutable: String, scriptPath: String) -> String {
        let object: [String: Any] = [
            "mcpServers": [
                "catch-studio": [
                    "command": pythonExecutable,
                    "args": [scriptPath]
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
