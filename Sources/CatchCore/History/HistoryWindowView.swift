import Foundation
import AppKit
import SwiftUI

public final class HistoryWindowController {
    public static let shared = HistoryWindowController()
    private var window: NSWindow?

    public func show() {
        DispatchQueue.main.async {
            if let window = self.window {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            let win = NSWindow(
                contentRect: CGRect(x: 200, y: 180, width: 880, height: 580),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.minSize = NSSize(width: 680, height: 420)
            win.title = "Capture History"
            win.toolbarStyle = .unified
            win.collectionBehavior.insert(.fullScreenPrimary)
            win.setFrameAutosaveName("CatchHistoryWindow")
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: HistoryWindowView())
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            self.window = win
        }
    }
}

public struct HistoryWindowView: View {
    @ObservedObject private var store = HistoryStore.shared
    @State private var selectedTab: HistoryFilterTab = .all
    @State private var searchQuery: String = ""

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Filter", selection: $selectedTab) {
                    ForEach(HistoryFilterTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 320)

                Spacer()

                Button {
                    VideoStudioHomeWindowController.shared.show()
                } label: {
                    Label("Video Studio", systemImage: "film.stack")
                }
                .controlSize(.small)
                .help("Open Video Studio Home (⌘⇧E)")

                TextField("Search captures…", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            .padding(12)

            Divider()

            let items = store.filteredItems(tab: selectedTab, query: searchQuery)
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("No captures in history")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 228), spacing: 14)], spacing: 14) {
                        ForEach(items) { item in
                            HistoryCardCell(item: item, store: store)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .onAppear {
            store.reload()
        }
    }
}

private struct HistoryCardCell: View {
    let item: CaptureHistoryItem
    let store: HistoryStore
    @State private var isHovered = false

    private var editBadge: VideoEditBadgeInfo {
        VideoThumbnailCache.editBadge(
            for: item.filePath,
            projectPath: item.projectPath,
            historyStore: store
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if item.mediaType == .video {
                VideoThumbnailView(
                    videoURL: URL(fileURLWithPath: item.filePath),
                    fallbackWidth: item.width,
                    fallbackHeight: item.height,
                    editBadge: editBadge,
                    height: 132
                )
                .onTapGesture(count: 2) {
                    openReview()
                }
            } else if let nsImg = NSImage(contentsOfFile: item.filePath) {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 132)
                    .frame(maxWidth: .infinity)
                    .background(Color.black.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(height: 132)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
            }

            Text(item.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)

            HStack(spacing: 6) {
                Text("\(item.width)×\(item.height)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if item.mediaType == .video {
                    Button("Review") {
                        openReview()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Restore") {
                        QuickAccessOverlayManager.shared.restore(historyItem: item)
                    }
                    .controlSize(.mini)
                    Button("Annotate") {
                        openAnnotate()
                    }
                    .controlSize(.mini)
                }
                Button(role: .destructive) {
                    HistoryStore.shared.deleteItem(id: item.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Delete \(item.title)")
                .help("Remove from History")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isHovered ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                    lineWidth: isHovered ? 1.25 : 1
                )
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            if item.mediaType == .video {
                Button("Open in Review Studio") {
                    openReview()
                }
                Button("Open Video Studio Home") {
                    VideoStudioHomeWindowController.shared.show()
                }
            } else {
                Button("Restore to Quick Access") {
                    QuickAccessOverlayManager.shared.restore(historyItem: item)
                }
                Button("Open in Annotate") {
                    openAnnotate()
                }
            }
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.filePath)])
            }
            Divider()
            Button("Remove from History", role: .destructive) {
                HistoryStore.shared.deleteItem(id: item.id)
            }
        }
    }

    private func openReview() {
        TakeReviewWindowController.shared.show(url: URL(fileURLWithPath: item.filePath))
    }

    private func openAnnotate() {
        if let proj = item.projectPath {
            AnnotateWindowController.openFile(url: URL(fileURLWithPath: proj))
        } else {
            AnnotateWindowController.openFile(url: URL(fileURLWithPath: item.filePath))
        }
    }
}
