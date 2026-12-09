import AppKit
import Foundation
import SwiftUI

// MARK: - Native Toolbar-Tab Settings Window Controller

@MainActor
private final class SettingsPaneSelectionModel: ObservableObject {
    @Published var selectedPane: SettingsPane

    init(selectedPane: SettingsPane = .general) {
        self.selectedPane = selectedPane
    }
}

public final class SettingsWindowController: NSObject, NSToolbarDelegate, NSWindowDelegate {
    public static let shared = SettingsWindowController()
    public static let fixedWindowWidth: CGFloat = 680

    private var window: NSWindow?
    private var toolbar: NSToolbar?
    @MainActor private lazy var selectionModel = SettingsPaneSelectionModel()

    public func show(tab: SettingsTab = .general) {
        show(pane: SettingsPane(from: tab))
    }

    public func show(pane: SettingsPane) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.selectionModel.selectedPane = pane
                if let existing = self.window {
                    self.toolbar?.selectedItemIdentifier = Self.toolbarIdentifier(for: pane)
                    existing.title = pane.title
                    existing.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    return
                }

                let win = NSWindow(
                    contentRect: NSRect(x: 240, y: 160, width: Self.fixedWindowWidth, height: 580),
                    styleMask: [.titled, .closable, .miniaturizable],
                    backing: .buffered,
                    defer: false
                )
                win.minSize = NSSize(width: Self.fixedWindowWidth, height: 480)
                win.maxSize = NSSize(width: Self.fixedWindowWidth, height: 920)
                win.title = pane.title
                win.toolbarStyle = .preference
                win.isReleasedWhenClosed = false
                win.delegate = self

                let tb = NSToolbar(identifier: "CatchSettingsToolbar")
                tb.delegate = self
                tb.allowsUserCustomization = false
                tb.autosavesConfiguration = false
                tb.displayMode = .iconAndLabel
                tb.selectedItemIdentifier = Self.toolbarIdentifier(for: pane)
                win.toolbar = tb
                self.toolbar = tb

                let rootView = SettingsWindowView(selectionModel: self.selectionModel)
                win.contentViewController = NSHostingController(rootView: rootView)
                if !win.setFrameUsingName("CatchSettingsWindow") {
                    win.center()
                }
                win.setFrameAutosaveName("CatchSettingsWindow")

                self.window = win
                win.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private static func toolbarIdentifier(for pane: SettingsPane) -> NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("catch.settings.\(pane.rawValue)")
    }

    private static func pane(for identifier: NSToolbarItem.Identifier) -> SettingsPane? {
        let prefix = "catch.settings."
        guard identifier.rawValue.hasPrefix(prefix) else { return nil }
        return SettingsPane(rawValue: String(identifier.rawValue.dropFirst(prefix.count)))
    }

    // MARK: - NSToolbarDelegate

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(Self.toolbarIdentifier)
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(Self.toolbarIdentifier)
    }

    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(Self.toolbarIdentifier)
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let pane = Self.pane(for: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = pane.title
        item.paletteLabel = pane.title
        item.toolTip = pane.title
        item.image = NSImage(systemSymbolName: pane.systemImage, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(selectToolbarTab(_:))
        return item
    }

    @objc private func selectToolbarTab(_ sender: NSToolbarItem) {
        guard let pane = Self.pane(for: sender.itemIdentifier) else { return }
        MainActor.assumeIsolated {
            selectionModel.selectedPane = pane
            window?.title = pane.title
        }
    }
}

// MARK: - Native Grouped-Form Settings View

public struct SettingsWindowView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var clipboardStore = ClipboardHistoryStore.shared
    @ObservedObject private var drive = GoogleDrive.shared
    @ObservedObject private var selectionModel: SettingsPaneSelectionModel

    @State private var shortcutSearch = ""
    @State private var showFileNameBuilder = false
    @State private var clipboardClearedMessage: String?

    @MainActor
    public init(initialTab: SettingsTab = .general) {
        self._selectionModel = ObservedObject(wrappedValue: SettingsPaneSelectionModel(selectedPane: SettingsPane(from: initialTab)))
    }

    @MainActor
    fileprivate init(selectionModel: SettingsPaneSelectionModel) {
        self._selectionModel = ObservedObject(wrappedValue: selectionModel)
    }

    public var body: some View {
        Group {
            switch selectionModel.selectedPane {
            case .general: generalPane
            case .capture: capturePane
            case .recording: recordingPane
            case .videoStudio: videoStudioPane
            case .clipboard: clipboardPane
            case .shortcuts: shortcutsPane
            case .cloud: cloudPane
            case .advanced: advancedPane
            }
        }
        .frame(width: SettingsWindowController.fixedWindowWidth, height: 540)
        .sheet(isPresented: $showFileNameBuilder) {
            FileNameFormatBuilderSheet(settings: settings)
        }
    }

    // MARK: - 1. General

    private var generalPane: some View {
        Form {
            Section("Startup & Menu Bar") {
                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                Toggle("Show main window at launch", isOn: $settings.showMainWindowAtLaunch)
                Toggle("Show menu bar icon", isOn: $settings.showMenuBarIcon)
                Toggle("Hide desktop icons while capturing", isOn: $settings.hideDesktopIconsWhileCapturing)
                Toggle("Play sounds", isOn: $settings.playSounds)
                TextField("Shutter sound", text: $settings.shutterSound)
                    .disabled(!settings.playSounds)
            }

            Section("Export Location") {
                LabeledContent("Save folder") {
                    HStack(spacing: 8) {
                        Text(settings.exportLocationPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 280, alignment: .trailing)
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            if panel.runModal() == .OK, let url = panel.url {
                                settings.exportLocationURL = url
                            }
                        }
                    }
                }
            }

            Section("After Capture Actions") {
                ForEach(AfterCaptureAction.allCases, id: \.self) { action in
                    Toggle(afterCaptureLabel(action), isOn: Binding(
                        get: { settings.afterCaptureActions.contains(action) },
                        set: { enabled in
                            if enabled {
                                if !settings.afterCaptureActions.contains(action) {
                                    settings.afterCaptureActions.append(action)
                                }
                            } else {
                                settings.afterCaptureActions.removeAll { $0 == action }
                            }
                        }
                    ))
                }
            }

            Section("About Catch") {
                LabeledContent("Version", value: "Catch 2.0 — Video Studio Edition")
                HStack {
                    Button("Open Onboarding & Feature Tour…") {
                        OnboardingWindowController.shared.show()
                    }
                    Spacer()
                    Toggle("Onboarding completed", isOn: $settings.hasCompletedOnboarding)
                        .labelsHidden()
                        .help("Toggle whether onboarding runs on next launch")
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 2. Capture (Screenshots, Quick Access, Wallpaper, Annotate)

    private var capturePane: some View {
        Form {
            Section("Screenshots") {
                Picker("File format", selection: $settings.outputFormat) {
                    ForEach(ScreenshotFormat.allCases, id: \.self) { fmt in
                        Text(fmt.rawValue.uppercased()).tag(fmt)
                    }
                }
                Toggle("Convert to sRGB profile", isOn: $settings.convertToSRGB)
                Toggle("Scale Retina screenshots to 1x", isOn: $settings.scaleRetinaTo1x)
                Toggle("Add 1px border to all screenshots", isOn: $settings.add1pxBorder)
                Stepper("Self-Timer interval: \(settings.selfTimerIntervalSeconds) seconds", value: $settings.selfTimerIntervalSeconds, in: 1...30)
                Toggle("Show cursor on screenshots", isOn: $settings.showCursorOnScreenshots)
                Toggle("Freeze screen when taking a screenshot", isOn: $settings.freezeScreenWhenCapturing)
            }

            Section("Window Screenshots & Crosshair") {
                Picker("Background", selection: $settings.windowScreenshotBackgroundMode) {
                    Text("With wallpaper").tag(WindowBackgroundMode.withWallpaper)
                    Text("Transparent").tag(WindowBackgroundMode.transparent)
                }
                Slider(value: $settings.windowScreenshotPadding, in: 0...120) {
                    Text("Padding: \(Int(settings.windowScreenshotPadding)) px")
                }
                Toggle("Capture window shadow", isOn: $settings.captureWindowShadow)
                Picker("Crosshair Mode", selection: $settings.crosshairMode) {
                    Text("Enabled").tag(CrosshairMode.enabled)
                    Text("Disabled").tag(CrosshairMode.disabled)
                }
                Toggle("Show magnifier", isOn: $settings.showMagnifier)
                    .disabled(settings.crosshairMode == .disabled)
            }

            Section("Quick Access Overlay") {
                Picker("Position on screen", selection: $settings.overlayPosition) {
                    Text("Left").tag(OverlayPosition.left)
                    Text("Right").tag(OverlayPosition.right)
                }
                .pickerStyle(.segmented)
                Toggle("Move to active screen", isOn: $settings.moveToActiveScreen)
                Slider(value: $settings.overlaySize, in: 0.75...1.5) {
                    Text("Overlay size: \(Int(settings.overlaySize * 100))%")
                }
                Toggle("Auto-close", isOn: $settings.autoCloseEnabled)
                Picker("Auto-close action", selection: $settings.autoCloseAction) {
                    Text("Save and Close").tag(AutoCloseAction.saveAndClose)
                    Text("Close").tag(AutoCloseAction.close)
                }
                Stepper("Interval: \(settings.autoCloseIntervalSeconds) seconds", value: $settings.autoCloseIntervalSeconds, in: 5...300, step: 5)
                Toggle("Close after dragging", isOn: $settings.closeAfterDragging)
                Toggle("Close after uploading", isOn: $settings.closeAfterUploading)
                Picker("Save button behavior", selection: $settings.saveButtonBehavior) {
                    Text("Save to Export location").tag(SaveButtonBehavior.saveToExportLocation)
                    Text("Ask destination").tag(SaveButtonBehavior.askDestination)
                }
            }

            Section("Wallpaper") {
                Picker("Background source", selection: $settings.desktopWallpaperMode) {
                    Text("Desktop wallpaper").tag(DesktopWallpaperMode.desktopWallpaper)
                    Text("Custom image").tag(DesktopWallpaperMode.customImage)
                    Text("Plain color").tag(DesktopWallpaperMode.plainColor)
                }
                if settings.desktopWallpaperMode == .customImage {
                    LabeledContent("Custom image") {
                        HStack {
                            Text(settings.customWallpaperPath.isEmpty ? "None" : settings.customWallpaperPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                            Button("Choose…") {
                                let panel = NSOpenPanel()
                                panel.allowedContentTypes = [.image]
                                if panel.runModal() == .OK, let url = panel.url {
                                    settings.customWallpaperPath = url.path
                                }
                            }
                        }
                    }
                } else if settings.desktopWallpaperMode == .plainColor {
                    TextField("Color Hex", text: $settings.customWallpaperColorHex)
                }
                Toggle("Update wallpaper when switching Spaces", isOn: $settings.updateWallpaperWhenSwitchingSpaces)
            }

            Section("Annotate") {
                Toggle("Inverse arrow direction", isOn: $settings.inverseArrowDirection)
                Toggle("Smooth drawing", isOn: $settings.smoothDrawing)
                Toggle("Remember if background tool was opened", isOn: $settings.rememberBackgroundToolOpened)
                Toggle("Draw shadow on objects", isOn: $settings.drawShadowOnObjects)
                Toggle("Automatically expand canvas", isOn: $settings.automaticallyExpandCanvas)
                Toggle("Always on top", isOn: $settings.annotateAlwaysOnTop)
                Toggle("Show Dock icon in Annotate", isOn: $settings.showDockIconInAnnotate)
                Toggle("Show color names", isOn: $settings.showColorNames)
                LabeledContent("Saved color swatches") {
                    HStack(spacing: 4) {
                        ForEach(settings.savedColors.prefix(8)) { swatch in
                            Circle()
                                .fill(Color(catchHex: swatch.hex))
                                .frame(width: 14, height: 14)
                                .help(swatch.name)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 3. Recording

    private var recordingPane: some View {
        Form {
            Section("Camera & Microphone") {
                StudioInputSelectors(studio: ScreenRecordingStudio.shared)
            }

            Section("Catch Studio Multi-Stream") {
                Picker("Camera mode", selection: $settings.recordingCameraMode) {
                    Text("Floating Bubble").tag(CameraRecordingMode.floatingBubble)
                    Text("Separate 4K ISO File").tag(CameraRecordingMode.separateFullResFile)
                }
                Picker("Camera aspect ratio", selection: $settings.recordingCameraAspectRatio) {
                    ForEach(CameraAspectRatioPreference.allCases, id: \.self) { pref in
                        Text(pref.settingsLabel).tag(pref)
                    }
                }
                Toggle("Export separate 48 kHz WAV audio stems", isOn: $settings.recordingExportAudioStems)
                HStack(spacing: 8) {
                    Button("Open Catch Studio (⌥⇧⌘L)") {
                        ScreenRecordingStudio.shared.presentStudio()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Toggle Teleprompter") {
                        TeleprompterController.shared.toggle()
                    }
                    Button("Toggle Camera Bubble") {
                        CameraBubbleController.shared.toggle()
                    }
                }
            }

            Section("Video & Audio Encoding") {
                Toggle("Show controls while recording", isOn: $settings.recordingShowControls)
                Toggle("Remember last selection", isOn: $settings.recordingRememberLastSelection)
                Stepper("Video frame rate: \(settings.recordingFrameRate) fps", value: $settings.recordingFrameRate, in: 15...60, step: 15)
                Toggle("Scale Retina videos to 1x", isOn: $settings.recordingScaleRetinaTo1x)
                Toggle("Record system audio", isOn: $settings.recordingRecordSystemAudio)
                Stepper("GIF frame rate: \(settings.recordingGifFrameRate) fps", value: $settings.recordingGifFrameRate, in: 5...30, step: 5)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 4. Video Studio

    private var videoStudioPane: some View {
        Form {
            Section("AI Video Editing Runtime & Agent CLI") {
                VideoEditingRuntimeSettingsView()
            }

            Section("Local Studio MCP Bridge (Opt-In)") {
                StudioBridgeSettingsView()
            }

            Section("Google Drive Delivery") {
                LabeledContent("Status", value: drive.account.map { "Connected: \($0)" } ?? "Not connected")
                HStack(spacing: 8) {
                    Button("Connect Google Drive") { drive.connect() }
                        .disabled(drive.connecting || drive.account != nil)
                    Button("Disconnect") { drive.disconnect() }
                        .disabled(drive.connecting || drive.transferring || drive.account == nil)
                }
                if let message = drive.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 5. Clipboard

    private var clipboardPane: some View {
        Form {
            Section("Clipboard History") {
                Toggle("Monitor system clipboard history", isOn: $settings.clipboardHistoryEnabled)
                Toggle("Automatically extract OCR text from copied images", isOn: $settings.clipboardOCREnabled)
                Stepper(
                    "Retain clipboard items: \(settings.clipboardRetentionDays) days",
                    value: $settings.clipboardRetentionDays,
                    in: 1...365,
                    step: 7
                )
                Picker("Copy capture to clipboard", selection: $settings.clipboardCopyMode) {
                    Text("File & Image (default)").tag(ClipboardCopyMode.fileAndImage)
                    Text("Image only").tag(ClipboardCopyMode.imageOnly)
                    Text("File only").tag(ClipboardCopyMode.fileOnly)
                }
            }

            Section("Index & Maintenance") {
                LabeledContent("Indexed items", value: "\(clipboardStore.entries.count) (WAL SQLite + Trigram FTS5)")
                if let clipboardClearedMessage {
                    Text(clipboardClearedMessage)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
                HStack(spacing: 8) {
                    Button("Open Clipboard Popup (⌥⇧⌘V)") {
                        ClipboardWindowController.shared.show()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Clear Unpinned History", role: .destructive) {
                        clipboardStore.clearAll(includePinned: false)
                        clipboardClearedMessage = "Cleared unpinned items"
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 6. Shortcuts

    private var shortcutsPane: some View {
        Form {
            Section {
                TextField("Filter shortcuts…", text: $shortcutSearch)
                    .textFieldStyle(.roundedBorder)
            }

            Section("Global Capture & Navigation Shortcuts") {
                ForEach(settings.shortcuts.keys.sorted(), id: \.self) { key in
                    if shortcutSearch.isEmpty || key.localizedCaseInsensitiveContains(shortcutSearch) {
                        LabeledContent(key) {
                            Text(settings.shortcuts[key]?.displayString ?? "")
                                .font(.caption.monospaced())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
            }

            Section {
                Button("Restore Default Shortcuts") {
                    settings.shortcuts = SettingsStore.defaultShortcuts()
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 7. Cloud

    private var cloudPane: some View {
        Form {
            Section("Local Sharing") {
                Text("Links open on this Mac and expire when Catch quits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Account Name", text: $settings.accountName)
                Picker("Screenshot quality", selection: $settings.screenshotUploadQuality) {
                    Text("Optimized for sharing").tag(CloudUploadQuality.optimizedForSharing)
                    Text("Original").tag(CloudUploadQuality.original)
                }
                Toggle("Ask for name & show advanced options", isOn: $settings.askForNameAndAdvancedOptionsOnUpload)
                Toggle("Copy link when upload starts", isOn: $settings.copyLinkWhenUploadStarts)
                Toggle("Show recently uploaded media in Menu Bar", isOn: $settings.showRecentlyUploadedInMenuBar)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 8. Advanced

    private var advancedPane: some View {
        Form {
            Section("Capture Output & Naming") {
                Toggle("Ask for name after every capture", isOn: $settings.askForNameAfterCapture)
                LabeledContent("File name format") {
                    HStack(spacing: 8) {
                        Text(settings.fileNameFormat)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Customize…") {
                            showFileNameBuilder = true
                        }
                    }
                }
                Toggle("Remove illegal filename characters", isOn: $settings.removeIllegalCharacters)
                Toggle("Use UTC time zone in filenames", isOn: $settings.useUTCTimeZone)
                Toggle("Add \"@2x\" suffix to Retina screenshots", isOn: $settings.add2xSuffixToRetina)
                Picker("Keep history", selection: $settings.keepHistoryDuration) {
                    ForEach(HistoryRetentionDuration.allCases, id: \.self) { dur in
                        Text(dur.displayName).tag(dur)
                    }
                }
            }

            Section("Text Recognition (OCR)") {
                TextField("Language (auto or ISO code e.g. en-US)", text: $settings.ocrLanguage)
                Toggle("Keep line breaks", isOn: $settings.ocrKeepLineBreaks)
                Toggle("Detect links", isOn: $settings.ocrDetectLinks)
            }

            Section("All-In-One & Pinned Screenshots") {
                Toggle("Remember last selection", isOn: $settings.allInOneRememberLastSelection)
                Toggle("Pinned: Rounded corners", isOn: $settings.pinnedRoundedCorners)
                Toggle("Pinned: Shadow", isOn: $settings.pinnedShadow)
                Toggle("Pinned: Border", isOn: $settings.pinnedBorder)
            }

            Section("Automation") {
                Toggle("Allow URL scheme API (catch://)", isOn: $settings.allowURLSchemeAPI)
                Text("Allows websites and other apps to trigger Catch commands locally.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func afterCaptureLabel(_ action: AfterCaptureAction) -> String {
        switch action {
        case .showQuickAccessOverlay: return "Show Quick Access Overlay"
        case .copyToClipboard: return "Copy file to clipboard"
        case .save: return "Save"
        case .uploadToCloud: return "Create local preview link"
        case .openAnnotate: return "Open Annotate tool"
        case .pinToScreen: return "Pin to the screen"
        }
    }
}

private struct FileNameFormatBuilderSheet: View {
    @ObservedObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var draftFormat: String

    init(settings: SettingsStore) {
        self.settings = settings
        _draftFormat = State(initialValue: settings.fileNameFormat)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Customize File Name Format").font(.headline)
            TextField("Pattern", text: $draftFormat)
                .textFieldStyle(.roundedBorder)

            Text("Preview: \(FileNameFormatter.format(pattern: draftFormat, windowTitle: "Browser", appName: "Safari", useUTC: settings.useUTCTimeZone, removeIllegalCharacters: settings.removeIllegalCharacters))")
                .font(.caption)
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
                ForEach(FileNameFormatter.availableTokens) { token in
                    Button("\(token.label): \(token.token)") {
                        draftFormat += token.token
                    }
                    .controlSize(.small)
                }
            }

            Toggle("Remove illegal characters", isOn: $settings.removeIllegalCharacters)
            Toggle("Use UTC time zone", isOn: $settings.useUTCTimeZone)

            HStack {
                Button("Restore Defaults") {
                    draftFormat = "Catch %y-%m-%d at %H.%M.%S"
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("OK") {
                    settings.fileNameFormat = draftFormat
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
