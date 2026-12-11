import AppKit
import SwiftUI

// MARK: - Create Inspector Tab (6-Stage Stepper, Skill Lanes, Reference Reel, Brand Kit, Visual Crop A/B, Presets & Agent Runner)

struct InspectorCreateTabView: View {
    @ObservedObject var controller: HyperFramesEditController
    let sourceVideoURL: URL
    let onOpenSettings: () -> Void
    let onOpenPodcastClips: () -> Void
    let onImportBrandFolder: () -> Void

    @State private var showDiagnostics = false
    @State private var cropPreviews: VisualCropPreviewPair?
    @State private var loadingCropPreviews = false
    @State private var isRefDropTargeted = false
    @State private var showingCutBriefEditor = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                stageProgressStepper
                runtimeCompactBanner
                creativeLaneSelector
                cutBriefCardSection
                ProjectMemoryNotesDisclosureView(
                    memory: controller.projectMemory,
                    onSaveBrief: { controller.saveProjectBrief($0) },
                    onAddNote: { controller.addProjectNote($0) },
                    onAddLink: { url, title in controller.addProjectReferenceLink(url: url, title: title) },
                    onRemoveLink: { controller.removeProjectReferenceLink(url: $0) }
                )
                referenceReelCard
                BrandKitVisualPickerView(
                    brandKits: controller.brandKits,
                    selectedSlug: $controller.selectedBrandKitSlug,
                    compact: true,
                    onPreviewKit: { kit in
                        if let url = try? BrandKitStore.shared.writeOnePagePreview(for: kit) {
                            NSWorkspace.shared.open(url)
                        }
                    },
                    onImportBrandFolder: onImportBrandFolder
                )
                visualCropABCards
                quickPresetsSection
                agentRunnerSection
            }
            .padding(14)
        }
        .task(id: sourceVideoURL) {
            loadingCropPreviews = true
            cropPreviews = await VisualCropPreviewService.shared.generatePreviewPair(
                for: sourceVideoURL,
                at: nil,
                canvasWidth: 216,
                canvasHeight: 384
            )
            loadingCropPreviews = false
        }
    }

    // MARK: - 6-Stage Pipeline Progress Stepper

    private var stageProgressStepper: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Pipeline Progress")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                let doneCount = controller.stageSnapshots.filter { $0.status == .complete || $0.status == .skipped }.count
                Text("\(doneCount)/\(controller.stageSnapshots.count) stages")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                ForEach(controller.stageSnapshots) { snap in
                    VStack(spacing: 4) {
                        HStack(spacing: 3) {
                            Image(systemName: stageIcon(snap.status))
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(stageColor(snap.status))
                            Text("\(snap.stage.stepNumber)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(stageColor(snap.status))
                        }
                        Capsule()
                            .fill(stageColor(snap.status))
                            .frame(height: 4)
                        Text(snap.stage.shortTitle)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(snap.status == .pending ? .secondary : .primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(stageColor(snap.status).opacity(snap.status == .pending ? 0.05 : 0.11))
                    )
                    .help("\(snap.stage.stepNumber) \(snap.stage.shortTitle): \(snap.detail ?? snap.status.rawValue)")
                }
            }
        }
    }

    private func stageColor(_ state: StudioStageState) -> Color {
        switch state {
        case .complete: return .green
        case .running: return .accentColor
        case .skipped: return .secondary
        case .stale: return .orange
        case .failed: return .red
        case .pending: return .secondary.opacity(0.45)
        }
    }

    private func stageIcon(_ state: StudioStageState) -> String {
        switch state {
        case .complete: return "checkmark.circle.fill"
        case .running: return "bolt.circle.fill"
        case .skipped: return "forward.circle.fill"
        case .stale: return "exclamationmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .pending: return "circle"
        }
    }

    // MARK: - Compact Runtime Banner

    private var runtimeCompactBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle()
                    .fill(runtimeDotColor)
                    .frame(width: 7, height: 7)
                Text(runtimeSummaryText)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if let report = controller.doctorReport, !report.missingDependencies.isEmpty {
                    Button(showDiagnostics ? "Hide" : "Issues (\(report.missingDependencies.count))") {
                        showDiagnostics.toggle()
                    }
                    .controlSize(.mini)
                }
                Button("Settings") {
                    onOpenSettings()
                }
                .controlSize(.mini)
                Button {
                    controller.refreshDoctor()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .disabled(controller.checkingDoctor)
                .help("Re-check local HyperFrames, FFmpeg, Whisper, Video QA & Agent CLIs")
            }

            if showDiagnostics, let report = controller.doctorReport, !report.missingDependencies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.missingDependencies, id: \.toolID) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(item.title) (\(item.severity.rawValue))")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(item.severity == .required ? .red : .orange)
                            Text(item.suggestedCommand)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(runtimeDotColor.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(runtimeDotColor.opacity(0.22), lineWidth: 1)
                )
        )
    }

    // MARK: - Creative Lane Card Selector

    private var creativeLaneSelector: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Creative Edit Lane", systemImage: "wand.and.stars")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Ratio", selection: $controller.targetAspectRatio) {
                    Text("9:16").tag("9:16")
                    Text("16:9").tag("16:9")
                    Text("1:1").tag("1:1")
                    Text("4:5").tag("4:5")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 170)
                .controlSize(.mini)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(SkillLaneCatalog.lanes) { lane in
                    CreativeLaneCard(
                        lane: lane,
                        isSelected: controller.selectedSkillLane == lane.id,
                        onSelect: {
                            controller.selectedSkillLane = lane.id
                            controller.targetAspectRatio = lane.recommendedAspectRatio
                        }
                    )
                }
            }

            if controller.selectedSkillLane == .podcastHookSplitter {
                Button {
                    onOpenPodcastClips()
                } label: {
                    Label("Open Podcast → 9:16 Clips Audition Studio…", systemImage: "film.stack")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
        }
    }

    // MARK: - Cut Brief Card (Milestone B)

    private var cutBriefCardSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let brief = controller.projectMemory.cutBrief, !showingCutBriefEditor {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Label("Cut Brief Active", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                            Text("\(brief.platform.displayName) · \(brief.targetClipCount) clips · \(Int(brief.minDuration))–\(Int(brief.maxDuration))s · \(brief.tone.displayName)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if !brief.mustInclude.isEmpty {
                            Text("Include: \(brief.mustInclude.joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if !brief.exclude.isEmpty {
                            Text("Exclude: \(brief.exclude.joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    Button("Edit") {
                        showingCutBriefEditor = true
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.green.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.green.opacity(0.28), lineWidth: 1))
                )
            } else if controller.projectMemory.cutBriefSkipped == true && !showingCutBriefEditor {
                HStack {
                    Label("Cut Brief Skipped", systemImage: "forward.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Set Brief…") {
                        showingCutBriefEditor = true
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 1))
                )
            } else {
                CutBriefFormView(
                    suggestedBrief: controller.suggestedCutBriefForWorkspace(),
                    topicOptions: controller.topTranscriptTopicOptions(),
                    primaryActionTitle: "Save Cut Brief",
                    showSkipButton: true,
                    onSave: { brief in
                        controller.saveCutBrief(brief)
                        showingCutBriefEditor = false
                    },
                    onSkip: {
                        controller.skipCutBrief()
                        showingCutBriefEditor = false
                    }
                )
            }
        }
    }

    // MARK: - Optional Reference Reel Slot

    private var referenceReelCard: some View {
        let highlighted = controller.selectedSkillLane == .cloneReferenceReel || !controller.referenceReelInput.isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Reference Reel (Optional)", systemImage: "doc.on.doc.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(highlighted ? Color.pink : .secondary)
                Spacer()
                Text("STYLE-GUIDE.md")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                TextField("Drop .mp4/.mov or paste reference reel URL…", text: $controller.referenceReelInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("Browse…") {
                    chooseReferenceReel()
                }
                .controlSize(.small)
                if !controller.referenceReelInput.isEmpty {
                    Button {
                        controller.referenceReelInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear reference reel")
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isRefDropTargeted ? Color.pink.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isRefDropTargeted ? Color.pink : (highlighted ? Color.pink.opacity(0.38) : Color.primary.opacity(0.08)),
                    lineWidth: 1
                )
        )
        .dropDestination(for: URL.self) { urls, _ in
            if let first = urls.first {
                controller.referenceReelInput = first.path
                controller.selectedSkillLane = .cloneReferenceReel
                return true
            }
            return false
        } isTargeted: { isRefDropTargeted = $0 }
    }

    private func chooseReferenceReel() {
        let panel = NSOpenPanel()
        panel.title = "Choose Reference Reel"
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        if panel.runModal() == .OK, let url = panel.url {
            controller.referenceReelInput = url.path
            controller.selectedSkillLane = .cloneReferenceReel
        }
    }

    // MARK: - Visual Crop A/B Cards (Real Frame Rendered in Zoom to Speaker vs Blur-Pad)

    private var visualCropABCards: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Visual 9:16 Crop A/B", systemImage: "crop")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Click the framing you prefer")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                cropOptionCard(
                    mode: "zoom_to_speaker",
                    title: "Zoom to Speaker",
                    subtitle: "Full-bleed punch-in on face",
                    image: cropPreviews?.zoomToSpeakerImage
                )
                cropOptionCard(
                    mode: "blur_pad",
                    title: "Blur-Pad",
                    subtitle: "Crisp frame over blurred backdrop",
                    image: cropPreviews?.blurPadImage
                )
            }
        }
    }

    private func cropOptionCard(mode: String, title: String, subtitle: String, image: NSImage?) -> some View {
        let selected = controller.selectedCropMode == mode
        return Button {
            controller.applyCropModeSelection(mode)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black)
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(9.0 / 16.0, contentMode: .fit)
                    } else if loadingCropPreviews {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: "person.crop.rectangle")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 152)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack(spacing: 4) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.caption2)
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.11) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quick Deterministic Presets

    private var quickPresetsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Quick Deterministic Presets (Offline, No LLM)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(HyperFramesQuickPreset.allCases) { preset in
                    Button {
                        controller.startPreset(preset)
                    } label: {
                        Label(preset.title, systemImage: preset.symbol)
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help(preset.subtitle)
                    .disabled(controller.jobState.isRunning)
                }
            }
        }
    }

    // MARK: - In-App Agent Runner ("Run Skill Edit")

    private var agentRunnerSection: some View {
        let activeLane = SkillLaneCatalog.lane(for: controller.selectedSkillLane)
        let detectedCLI = controller.resolvedAgentCLI

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Director Notes & In-App Agent Runner", systemImage: "terminal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let cli = detectedCLI {
                    Label(cli.toolID.displayName, systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    Text("External IDE Fallback")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            TextEditor(text: $controller.customInstructions)
                .font(.caption)
                .frame(minHeight: 68, maxHeight: 104)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                .disabled(controller.jobState.isRunning)

            HStack(spacing: 8) {
                Button {
                    controller.startSkillEdit(enableBridgeAndSelect: true)
                } label: {
                    Label("Run Skill Edit — \(activeLane.title)", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(controller.jobState.isRunning)

                Menu {
                    Button("Copy Prompt for External IDE", systemImage: "doc.on.doc") {
                        controller.copyPromptForExternalIDE(isRevisionRound: false)
                    }
                    Divider()
                    let clis = controller.availableAgentCLIs
                    if clis.isEmpty {
                        Text("No local claude / codex / gemini CLI detected")
                    } else {
                        ForEach(clis, id: \.toolID) { cli in
                            Button {
                                controller.preferredAgentCLI = cli.toolID
                            } label: {
                                let isActive = controller.resolvedAgentCLI?.toolID == cli.toolID
                                Text(isActive ? "✓ Use \(cli.toolID.displayName)" : "Use \(cli.toolID.displayName)")
                            }
                        }
                    }
                    Divider()
                    Button("Configure Agent CLIs in Settings…", systemImage: "gearshape") {
                        onOpenSettings()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
                .help("External IDE handoff & local agent CLI selection")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
        )
    }

    private var runtimeDotColor: Color {
        guard let report = controller.doctorReport else { return .secondary }
        switch report.overallStatus {
        case .ready: return .green
        case .degraded: return .orange
        case .missingRequired: return .red
        }
    }

    private var runtimeSummaryText: String {
        if controller.checkingDoctor { return "Checking HyperFrames runtime…" }
        guard let report = controller.doctorReport else { return "Runtime not checked yet" }
        switch report.overallStatus {
        case .ready: return "Runtime ready · HyperFrames, FFmpeg, Python, Video QA"
        case .degraded: return "Core ready (\(report.missingDependencies.count) optional notice)"
        case .missingRequired: return "Missing required tools (\(report.missingDependencies.count))"
        }
    }
}

private struct CreativeLaneCard: View {
    let lane: SkillLaneDefinition
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovered = false

    var body: some View {
        let accent = Color(catchHex: lane.accentHex)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: lane.symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? accent : .secondary)
                    Text(lane.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(accent)
                    }
                }
                Text(lane.tagline)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? accent.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent : (isHovered ? Color.primary.opacity(0.24) : Color.primary.opacity(0.08)),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(lane.detailDescription)
    }
}
