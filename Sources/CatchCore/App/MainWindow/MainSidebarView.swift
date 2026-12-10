import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct MainSidebarView: View {
    @ObservedObject var state: CatchMainWindowState
    @ObservedObject private var settings: SettingsStore
    @State private var hoveredDropSection: MainSidebarSection?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(state: CatchMainWindowState) {
        self.state = state
        self._settings = ObservedObject(wrappedValue: state.settings)
    }

    private var selectionBinding: Binding<MainSidebarSection?> {
        Binding(
            get: { state.selectedSection },
            set: { newValue in
                if let newValue {
                    state.selectedSection = newValue
                }
            }
        )
    }

    public var body: some View {
        List(selection: selectionBinding) {
            Section(isExpanded: $state.isLibraryGroupExpanded) {
                ForEach(MainSidebarSection.librarySections, id: \.self) { section in
                    sidebarRow(for: section)
                        .tag(section)
                }
            } header: {
                Text("Library")
            }

            Section(isExpanded: $state.isStudioGroupExpanded) {
                ForEach(MainSidebarSection.studioSections, id: \.self) { section in
                    sidebarRow(for: section)
                        .tag(section)
                }
            } header: {
                Text("Studio")
            }

            if settings.clipboardHistoryEnabled {
                Section(isExpanded: $state.isClipboardGroupExpanded) {
                    sidebarRow(for: .clipboard)
                        .tag(MainSidebarSection.clipboard)
                } header: {
                    Text("Clipboard")
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(reduceTransparency ? .hidden : .automatic)
        .background(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.clear)
        .accessibilityLabel("Catch Navigation Sidebar")
    }

    private func sidebarRow(for section: MainSidebarSection) -> some View {
        let count = state.badgeCount(for: section)
        let isDropTarget = hoveredDropSection == section

        return Label(section.title, systemImage: section.systemImage)
            .badge(section.isLibrarySection ? count : (count > 0 ? count : 0))
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: isDropTarget ? 1.5 : 0)
            )
            .dropDestination(for: URL.self) { urls, _ in
                state.importDroppedURLs(urls, targetSection: section)
                return true
            } isTargeted: { targeted in
                if targeted {
                    hoveredDropSection = section
                } else if hoveredDropSection == section {
                    hoveredDropSection = nil
                }
            }
            .accessibilityLabel("\(section.title), \(count) \(count == 1 ? "item" : "items")")
            .help(dropHelpText(for: section))
    }

    private func dropHelpText(for section: MainSidebarSection) -> String {
        switch section {
        case .videoProjects, .recordings, .podcastClips:
            return "Drop video or audio files here to import in place"
        case .allCaptures, .screenshots, .pinned:
            return "Drop screenshots or videos here to add to your library"
        default:
            return section.title
        }
    }
}
