import AppKit
import SwiftUI

// MARK: - Deliver Inspector Tab (MP4, SRT/VTT, Local & here.now Review Canvas, Premiere CSV/MD, CapCut & Google Drive)

struct InspectorDeliverTabView: View {
    @ObservedObject var model: TakeReviewModel
    @ObservedObject var controller: HyperFramesEditController
    @ObservedObject private var drive = GoogleDrive.shared
    let onOpenSettings: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                deliveryTargetCard
                localExportsCard
                reviewCanvasCard
                nleHandoffCard
                googleDriveCard
            }
            .padding(14)
        }
    }

    // MARK: - Active Delivery Target

    private var deliveryTargetCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Delivery Target", systemImage: "shippingbox.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if model.availableDeliveryTargets.count > 1 {
                Picker("Target", selection: $model.deliveryTarget) {
                    ForEach(model.availableDeliveryTargets) { target in
                        Text(model.deliveryLabel(for: target)).tag(target)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(model.uploadBusy)
            } else {
                Text("Target: Raw Take")
                    .font(.caption.weight(.medium))
            }

            HStack(spacing: 6) {
                Image(systemName: "film")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                Text(model.resolvedDeliveryURL.lastPathComponent)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.resolvedDeliveryURL])
                }
                .controlSize(.mini)
            }

            Text("Exports always write to a new copy; raw takes are never overwritten.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(cardBackground)
    }

    // MARK: - Local MP4 & Remapped Subtitles

    private var localExportsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Video & Captions Export", systemImage: "square.and.arrow.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button {
                    model.exportCopy()
                } label: {
                    Label("Export Trimmed MP4 (\(HyperFramesFrameMarker.formatTimecode(model.start))–\(HyperFramesFrameMarker.formatTimecode(model.end)))", systemImage: "scissors")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.busy || model.duration <= 0)

                if model.busy {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Button("Export Remapped .SRT") {
                    if !controller.outputWords.isEmpty || !controller.sourceWords.isEmpty {
                        controller.exportRemappedSubtitles(format: "srt")
                    } else {
                        model.exportCaptions()
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(controller.sourceWords.isEmpty && model.captions.isEmpty)

                Button("Export Remapped .VTT") {
                    controller.exportRemappedSubtitles(format: "vtt", fallbackCues: model.captions)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(controller.sourceWords.isEmpty && model.captions.isEmpty)

                if let copy = model.editedCopy {
                    Button("Review Trimmed Copy") {
                        TakeReviewWindowController.shared.show(url: copy)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    // MARK: - Local or here.now Review Canvas

    private var reviewCanvasCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Review Canvas (Frame.io-Style Link)", systemImage: "safari.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if let urlStr = controller.activeReviewURLString {
                HStack(spacing: 6) {
                    Text(urlStr)
                        .font(.caption2.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Copy URL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(urlStr, forType: .string)
                    }
                    .controlSize(.mini)
                    if let url = URL(string: urlStr) {
                        Button("Open") {
                            NSWorkspace.shared.open(url)
                        }
                        .controlSize(.mini)
                    }
                }
                .padding(7)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.10)))
            }

            HStack(spacing: 8) {
                Button {
                    controller.openReviewCanvas()
                } label: {
                    Label("Launch Local Review Canvas", systemImage: "play.display")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(controller.jobState.isRunning)

                Button {
                    controller.prepareHereNowReviewBundle()
                } label: {
                    Label("Prepare here.now Bundle", systemImage: "globe")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(controller.jobState.isRunning)
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    // MARK: - NLE Handoff (Premiere/Resolve XML, Premiere CSV/MD & CapCut Draft)

    private var nleHandoffCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Pro NLE Handoff", systemImage: "film.stack")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if controller.approvedClipCountForXML > 0 {
                    Text("\(controller.approvedClipCountForXML) approved clip\(controller.approvedClipCountForXML == 1 ? "" : "s")")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 8) {
                Picker("XML Layout", selection: $controller.xmlExportLayout) {
                    ForEach(XMEMLLayout.allCases) { layout in
                        Text(layout.displayName).tag(layout)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 180)

                Button {
                    controller.exportTimelineXMLFromPanel()
                } label: {
                    Label("Export Premiere/Resolve XML…", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(controller.approvedClipCountForXML == 0)
                .help("Export approved clips as FCP7 XMEML v4 for Premiere Pro or DaVinci Resolve (no render required)")
            }

            HStack(spacing: 8) {
                Button("Export Premiere CSV / MD…") {
                    controller.exportPremiereEditList()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                Button("CapCut Draft Handoff") {
                    controller.prepareCapCutHandoff()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .help("Copies layered capcut-export handoff prompt referencing this project's composition")
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    // MARK: - Google Drive Share

    private var googleDriveCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Google Drive", systemImage: "externaldrive.badge.icloud")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(drive.account ?? "Not connected")
                    .font(.caption2)
                    .foregroundStyle(drive.account == nil ? .orange : .green)
            }

            HStack(spacing: 8) {
                Picker("Access", selection: $model.anyone) {
                    Text("Restricted").tag(false)
                    Text("Anyone with link").tag(true)
                }
                .labelsHidden()
                .frame(width: 150)
                .controlSize(.small)
                .disabled(model.uploadBusy)

                Button("Upload & Copy Link") {
                    model.upload()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(model.uploadBusy || drive.transferring || drive.account == nil || model.duration <= 0)

                if model.uploadBusy {
                    ProgressView(value: model.uploadProgress)
                        .frame(width: 72)
                }
                if let link = model.driveLink {
                    Button("Open") { NSWorkspace.shared.open(link) }
                        .controlSize(.small)
                }
            }

            if drive.account == nil {
                Button("Connect Google Drive in Settings…") {
                    onOpenSettings()
                }
                .controlSize(.small)
            }

            if let msg = model.message {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
            )
    }
}
