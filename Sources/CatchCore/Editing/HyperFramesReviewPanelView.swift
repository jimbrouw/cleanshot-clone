import AppKit
import SwiftUI

struct HyperFramesReviewPanelView: View {
    @ObservedObject var controller: HyperFramesEditController
    let rawFallbackURL: URL
    let onOpenSettings: () -> Void

    @State private var showDiagnostics = false
    @State private var showLogs = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            runtimeStatusBanner
            versionSwitcherRow
            presetsSection
            agentEditSection
            jobStatusSection
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
                )
        )
        .onAppear {
            if controller.doctorReport == nil {
                controller.refreshDoctor()
            }
            controller.reloadVersions()
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 8) {
            Label("Edit with HyperFrames", systemImage: "wand.and.stars")
                .font(.headline)
            Text("Non-Destructive")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.secondary.opacity(0.14)))
            Spacer()
            if let verdict = controller.activeQAVerdict {
                qaBadge(verdict: verdict)
            }
            if controller.activeQAReportPath != nil {
                Button("Open QA Report") {
                    controller.openQAReport()
                }
                .controlSize(.small)
            }
            Button("Open Review Canvas") {
                controller.openReviewCanvas()
            }
            .controlSize(.small)
            .disabled(controller.jobState.isRunning)
        }
    }

    // MARK: - Runtime Status Banner

    private var runtimeStatusBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(runtimeDotColor)
                    .frame(width: 8, height: 8)
                Text(runtimeSummaryText)
                    .font(.caption.weight(.medium))
                Spacer()
                if let report = controller.doctorReport, !report.missingDependencies.isEmpty {
                    Button(showDiagnostics ? "Hide Diagnostics" : "Diagnostics (\(report.missingDependencies.count))") {
                        showDiagnostics.toggle()
                    }
                    .controlSize(.mini)
                    Button("Settings…") {
                        onOpenSettings()
                    }
                    .controlSize(.mini)
                }
                Button {
                    controller.refreshDoctor()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Re-check local HyperFrames, FFmpeg, Whisper, and QA tools")
                .disabled(controller.checkingDoctor)
            }

            if showDiagnostics, let report = controller.doctorReport, !report.missingDependencies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.missingDependencies, id: \.toolID) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Image(systemName: item.severity == .required ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(item.severity == .required ? .red : .orange)
                                    .font(.caption2)
                                Text(item.title)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text(item.severity.rawValue)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(item.reason)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(item.suggestedCommand)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                                .foregroundStyle(.primary)
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(runtimeDotColor.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(runtimeDotColor.opacity(0.24), lineWidth: 1)
                )
        )
    }

    // MARK: - Version Switcher

    private var versionSwitcherRow: some View {
        HStack(spacing: 8) {
            Text("Version")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    versionPill(
                        selection: .rawTake,
                        title: "Raw Take",
                        qaVerdict: controller.lastRawTakeQAResult?.verdict
                    )
                    ForEach(controller.versions) { item in
                        versionPill(
                            selection: .editedVersion(item.version),
                            title: item.version,
                            qaVerdict: item.qaVerdict
                        )
                    }
                }
            }

            Button {
                controller.reloadVersions()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Refresh rendered versions imported by MCP agents")
        }
    }

    private func versionPill(
        selection: ReviewTakeVersionSelection,
        title: String,
        qaVerdict: String?
    ) -> some View {
        let isSelected = controller.selectedVersion == selection
        return Button {
            controller.selectVersion(selection, rawFallback: rawFallbackURL)
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.weight(isSelected ? .bold : .medium))
                if let qaVerdict {
                    Circle()
                        .fill(qaColor(for: qaVerdict))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
                    .overlay(
                        Capsule()
                            .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quick Deterministic Presets

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Quick Deterministic Presets (No LLM Required)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(HyperFramesQuickPreset.allCases) { preset in
                    Button {
                        controller.startPreset(preset)
                    } label: {
                        Label(preset.title, systemImage: preset.symbol)
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .help(preset.subtitle)
                    .disabled(controller.jobState.isRunning)
                }
            }
        }
    }

    // MARK: - Agent Edit Flow

    private var agentEditSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AI Agent Edit Instructions (MCP / Local CLI)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField(
                    "Describe pacing, zooms, callouts, layout switches, or style notes…",
                    text: $controller.customInstructions
                )
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .disabled(controller.jobState.isRunning)

                Button("Hand Off to Agent (MCP)") {
                    controller.startAgentEditHandoff(
                        enableBridgeAndSelect: true,
                        copyPromptToPasteboard: true
                    )
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(controller.jobState.isRunning)
            }
        }
    }

    // MARK: - Live Progress, Cancel & Logs

    @ViewBuilder
    private var jobStatusSection: some View {
        switch controller.jobState {
        case .idle:
            EmptyView()
        case let .running(title, step, progress):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    ProgressView(value: progress)
                        .frame(maxWidth: 220)
                    Text("\(title): \(step)")
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                    Button("Cancel") {
                        controller.cancelCurrentJob()
                    }
                    .controlSize(.small)
                }
            }
        case .completed(let summary):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
                Text(summary)
                    .font(.caption)
                    .textSelection(.enabled)
                Spacer()
            }
        case .cancelled(let msg):
            HStack(spacing: 6) {
                Image(systemName: "slash.circle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                Text(msg)
                    .font(.caption)
                Spacer()
            }
        case .failed(let msg):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                Spacer()
            }
        }

        if !controller.jobLogs.isEmpty {
            DisclosureGroup("Edit Job Logs (\(controller.jobLogs.count))", isExpanded: $showLogs) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(controller.jobLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxHeight: 96)
            }
            .font(.caption)
        }
    }

    // MARK: - Helpers

    private var runtimeDotColor: Color {
        guard let report = controller.doctorReport else { return .secondary }
        switch report.overallStatus {
        case .ready: return .green
        case .degraded: return .orange
        case .missingRequired: return .red
        }
    }

    private var runtimeSummaryText: String {
        if controller.checkingDoctor {
            return "Checking local HyperFrames, FFmpeg, Whisper & QA tools…"
        }
        guard let report = controller.doctorReport else {
            return "Local HyperFrames runtime not checked yet."
        }
        switch report.overallStatus {
        case .ready:
            return "Local editing runtime ready (HyperFrames, FFmpeg, Python, Whisper, Video QA)."
        case .degraded:
            return "Core editing ready (\(report.missingDependencies.count) optional/recommended tool notice)."
        case .missingRequired:
            return "Missing required local editing tools (\(report.missingDependencies.count) issue(s))."
        }
    }

    private func qaColor(for verdict: String) -> Color {
        switch verdict.uppercased() {
        case "PASS": return .green
        case "PASS_WITH_WARNINGS": return .orange
        default: return .red
        }
    }

    private func qaBadge(verdict: String) -> some View {
        let color = qaColor(for: verdict)
        let label = verdict == "PASS_WITH_WARNINGS" ? "QA WARN" : "QA \(verdict.uppercased())"
        return Text(label)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(color.opacity(0.15))
                    .overlay(Capsule().strokeBorder(color.opacity(0.4), lineWidth: 1))
            )
    }
}
