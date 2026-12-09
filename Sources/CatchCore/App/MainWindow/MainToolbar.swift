import AppKit
import SwiftUI

public struct MainLibraryToolbarModifier: ViewModifier {
    @ObservedObject var state: CatchMainWindowState

    public init(state: CatchMainWindowState) {
        self.state = state
    }

    public func body(content: Content) -> some View {
        content
            .toolbar(id: "catch.main.toolbar") {
                ToolbarItem(id: "capture", placement: .primaryAction) {
                    Menu {
                        Button {
                            CaptureEngine.shared.captureArea()
                        } label: {
                            Label("Capture Area", systemImage: "viewfinder")
                        }

                        Button {
                            CaptureEngine.shared.captureWindow()
                        } label: {
                            Label("Capture Window", systemImage: "macwindow")
                        }

                        Button {
                            CaptureEngine.shared.captureFullscreen()
                        } label: {
                            Label("Capture Fullscreen", systemImage: "macwindow.on.rectangle")
                        }

                        Button {
                            ScrollingCaptureController.shared.beginScrollingCapture()
                        } label: {
                            Label("Scrolling Capture", systemImage: "arrow.up.and.down.text.horizontal")
                        }

                        Divider()

                        Button {
                            ScreenRecordingStudio.shared.presentStudio(
                                captureMode: .fullscreen,
                                cameraMode: .floatingBubble
                            )
                        } label: {
                            Label("Record Screen", systemImage: "record.circle")
                        }

                        Button {
                            ScreenRecordingStudio.shared.presentStudio(
                                captureMode: .fullscreen,
                                cameraMode: .separateFullResFile,
                                exportWAVStems: true
                            )
                        } label: {
                            Label("Record Studio Take", systemImage: "video.badge.waveform")
                        }

                        Button {
                            ScreenRecordingStudio.shared.presentStudio(
                                captureMode: .cameraOnly,
                                exportWAVStems: true
                            )
                        } label: {
                            Label("Record Podcast Camera", systemImage: "camera.aperture")
                        }
                    } label: {
                        Label("Capture", systemImage: "camera.viewfinder")
                    }
                    .menuIndicator(.visible)
                    .help("Capture screenshot or record Studio take")
                    .accessibilityLabel("Capture Menu")
                }

                ToolbarItem(id: "import", placement: .automatic) {
                    Button {
                        state.importMediaViaPanel()
                    } label: {
                        Label("Import…", systemImage: "plus.rectangle.on.folder")
                    }
                    .help("Import video, audio, or image in place (⌘I)")
                    .accessibilityLabel("Import Media")
                }

                ToolbarItem(id: "viewMode", placement: .principal) {
                    if state.selectedSection.isLibrarySection {
                        Picker("View Mode", selection: $state.viewMode) {
                            Label("Grid", systemImage: "square.grid.2x2")
                                .tag(LibraryViewMode.grid)
                            Label("List", systemImage: "list.bullet")
                                .tag(LibraryViewMode.list)
                        }
                        .pickerStyle(.segmented)
                        .help("Switch between Grid (⌘1) and List (⌘2) view")
                        .accessibilityLabel("Library View Mode")
                    }
                }

                ToolbarItem(id: "share", placement: .automatic) {
                    Button {
                        state.shareItems(state.selectedItems())
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(state.selectedItems().isEmpty)
                    .help("Share selected capture(s)")
                    .accessibilityLabel("Share Selected Captures")
                }

                ToolbarItem(id: "inspector", placement: .automatic) {
                    Button {
                        state.isInspectorVisible.toggle()
                    } label: {
                        Label("Inspector", systemImage: "sidebar.trailing")
                    }
                    .help("Show or hide Inspector (⌥⌘I)")
                    .accessibilityLabel(state.isInspectorVisible ? "Hide Inspector" : "Show Inspector")
                }
            }
            .toolbarRole(.automatic)
    }
}
