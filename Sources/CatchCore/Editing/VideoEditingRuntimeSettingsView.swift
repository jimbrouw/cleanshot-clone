import SwiftUI

struct VideoEditingRuntimeSettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @State private var report: VideoEditingDoctorReport?
    @State private var showOverrides = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AI Video Editing Runtime (HyperFrames)")
                    .font(.headline)
                Spacer()
                Button("Run Doctor") {
                    refreshReport()
                }
                .controlSize(.small)
            }

            if let report {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor(report.overallStatus))
                        .frame(width: 8, height: 8)
                    Text(statusTitle(report.overallStatus))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(report.runtimeKind.rawValue)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.checks, id: \.id) { check in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: check.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(check.isAvailable ? .green : (check.requirement == .required ? .red : .orange))
                                .font(.caption)
                            Text(check.displayName)
                                .font(.caption.weight(.semibold))
                                .frame(width: 140, alignment: .leading)
                            Text(check.version ?? check.status.rawValue)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let path = check.resolvedPath {
                                Text(path)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
            } else {
                Text("Check local Node.js 20+, HyperFrames, FFmpeg/FFprobe, Python 3.10+, Whisper, and Video QA readiness.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup("Binary Path Overrides", isExpanded: $showOverrides) {
                VStack(alignment: .leading, spacing: 6) {
                    overrideRow("Node.js 20+", tool: .node)
                    overrideRow("HyperFrames", tool: .hyperframes)
                    overrideRow("FFmpeg", tool: .ffmpeg)
                    overrideRow("FFprobe", tool: .ffprobe)
                    overrideRow("Python 3.10+", tool: .python3)
                    overrideRow("Whisper CLI", tool: .whisper)
                    overrideRow("Toolkit Root", tool: .toolkit)
                    overrideRow("Video QA Dir", tool: .videoQA)
                    overrideRow("Claude CLI", tool: .claude)
                    overrideRow("Codex CLI", tool: .codex)
                    overrideRow("Gemini CLI", tool: .gemini)
                }
                .padding(.top, 4)
            }
            .font(.caption)
        }
        .onAppear {
            if report == nil {
                refreshReport()
            }
        }
    }

    private func overrideRow(_ label: String, tool: VideoEditingToolID) -> some View {
        HStack {
            Text(label)
                .frame(width: 100, alignment: .leading)
            TextField(
                "Auto-discover",
                text: Binding(
                    get: { settings.videoEditingRuntimeOverrides[tool] ?? "" },
                    set: { settings.videoEditingRuntimeOverrides[tool] = $0 }
                )
            )
            .textFieldStyle(.roundedBorder)
            .font(.caption.monospaced())
        }
    }

    private func refreshReport() {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = LocalMacVideoEditingRuntime.shared.diagnose()
            DispatchQueue.main.async {
                self.report = result
            }
        }
    }

    private func statusColor(_ status: RuntimeDoctorOverallStatus) -> Color {
        switch status {
        case .ready: return .green
        case .degraded: return .orange
        case .missingRequired: return .red
        }
    }

    private func statusTitle(_ status: RuntimeDoctorOverallStatus) -> String {
        switch status {
        case .ready: return "All editing tools ready"
        case .degraded: return "Core ready (optional tools missing)"
        case .missingRequired: return "Missing required editing tools"
        }
    }
}
