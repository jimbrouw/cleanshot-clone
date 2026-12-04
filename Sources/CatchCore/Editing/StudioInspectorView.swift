import SwiftUI

// MARK: - 4-Tab Right Column Studio Inspector Container

public enum StudioInspectorTab: String, CaseIterable, Identifiable, Sendable {
    case create = "Create"
    case storyboard = "Storyboard"
    case reviewQA = "Review & QA"
    case deliver = "Deliver"

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .create: return "wand.and.stars"
        case .storyboard: return "text.word.spacing"
        case .reviewQA: return "checkmark.shield"
        case .deliver: return "square.and.arrow.up"
        }
    }
}

struct StudioInspectorView: View {
    @ObservedObject var model: TakeReviewModel
    @ObservedObject var controller: HyperFramesEditController
    @Binding var selectedTab: StudioInspectorTab
    let highlightedNoteID: String?
    let onOpenSettings: () -> Void

    @State private var showLogs = false
    @State private var showingPodcastClipsSheet = false
    @State private var podcastClipsModel: PodcastClipsSheetModel?
    @State private var pendingBrandFolderScan: BrandFolderScanResult?
    @State private var showingBrandFolderSheet = false

    var body: some View {
        VStack(spacing: 0) {
            tabBarHeader
            Divider()

            Group {
                switch selectedTab {
                case .create:
                    InspectorCreateTabView(
                        controller: controller,
                        sourceVideoURL: model.rawTrackURL,
                        onOpenSettings: onOpenSettings,
                        onOpenPodcastClips: { openPodcastClipsSheet() },
                        onImportBrandFolder: { chooseBrandFolder() }
                    )
                case .storyboard:
                    InspectorStoryboardTabView(model: model, controller: controller)
                case .reviewQA:
                    InspectorReviewQATabView(
                        model: model,
                        controller: controller,
                        highlightedNoteID: highlightedNoteID
                    )
                case .deliver:
                    InspectorDeliverTabView(
                        model: model,
                        controller: controller,
                        onOpenSettings: onOpenSettings
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if controller.jobState != .idle || !controller.jobLogs.isEmpty {
                Divider()
                jobStatusFooter
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if controller.doctorReport == nil {
                controller.refreshDoctor()
            }
            controller.reloadVersions()
            controller.refreshStudioWorkspaceState()
        }
        .sheet(isPresented: $showingPodcastClipsSheet) {
            if let sheetModel = podcastClipsModel {
                PodcastClipsSheetView(model: sheetModel)
            }
        }
        .sheet(isPresented: $showingBrandFolderSheet) {
            if let scan = pendingBrandFolderScan {
                BrandFolderImportSheetView(scan: scan, brandKitStore: .shared) { savedKit in
                    controller.selectedBrandKitSlug = savedKit.slug
                    controller.refreshStudioWorkspaceState()
                }
            }
        }
    }

    private var tabBarHeader: some View {
        HStack(spacing: 6) {
            ForEach(StudioInspectorTab.allCases) { tab in
                let active = selectedTab == tab
                let badgeCount: Int = (tab == .reviewQA) ? controller.openRevisionNotes.count : 0
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.symbol)
                            .font(.caption.weight(.semibold))
                        Text(tab.rawValue)
                            .font(.caption.weight(active ? .bold : .medium))
                        if badgeCount > 0 {
                            Text("\(badgeCount)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange))
                        }
                    }
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(active ? Color.accentColor.opacity(0.14) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var jobStatusFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch controller.jobState {
            case .idle:
                EmptyView()
            case let .running(title, step, progress):
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                        .frame(width: 96)
                    Text("\(title): \(step)")
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Button("Cancel") {
                        controller.cancelCurrentJob()
                    }
                    .controlSize(.mini)
                }
            case .completed(let summary):
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                    Text(summary)
                        .font(.caption2)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer()
                }
            case .cancelled(let msg):
                HStack(spacing: 6) {
                    Image(systemName: "slash.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text(msg)
                        .font(.caption2)
                    Spacer()
                }
            case .failed(let msg):
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(3)
                        .textSelection(.enabled)
                    Spacer()
                }
            }

            if !controller.jobLogs.isEmpty {
                DisclosureGroup("Live Logs (\(controller.jobLogs.count))", isExpanded: $showLogs) {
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
                    .frame(maxHeight: 110)
                }
                .font(.caption2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func openPodcastClipsSheet() {
        let sheetModel = PodcastClipsSheetModel(
            primaryVideoURL: controller.bundle.primaryVideoURL,
            editEngine: controller.engine,
            brandKitStore: .shared,
            initialBrandKitSlug: controller.selectedBrandKitSlug.isEmpty ? nil : controller.selectedBrandKitSlug
        )
        podcastClipsModel = sheetModel
        showingPodcastClipsSheet = true
    }

    private func chooseBrandFolder() {
        let panel = NSOpenPanel()
        panel.title = "Import Brand Folder"
        panel.message = "Select a folder containing logos, custom fonts, stings, music, SFX, or brand guide."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        if let scan = try? BrandFolderImporter.scanFolder(at: folderURL) {
            pendingBrandFolderScan = scan
            showingBrandFolderSheet = true
        }
    }
}
