import Foundation
import AppKit
import Carbon
import Combine
import SwiftUI
import UniformTypeIdentifiers

public final class CatchAppRunner: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    public static let shared = CatchAppRunner()
    public static let preferredActivationPolicy: NSApplication.ActivationPolicy = .regular

    public enum ReopenAction: Equatable {
        case focusWindow(NSWindow)
        case deminiaturizeWindow(NSWindow)
        case showOnboarding
        case showMainWindow
        case keepCurrentSession
    }

    private var statusItem: NSStatusItem?
    private var statusMenuTrackingObserver: NSObjectProtocol?
    private var openRecentMenu: NSMenu?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var hotKeyHandlers: [UInt32: () -> Void] = [:]
    private var isHotKeyHandlerInstalled = false
    private var clipboardMonitoringPreference: AnyCancellable?
    private var menuBarIconPreference: AnyCancellable?
    private var hasHandledOpenEvent = false
    private var brandImportWindow: NSWindow?

    public static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(preferredActivationPolicy)
        app.delegate = CatchAppRunner.shared
        app.run()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(Self.preferredActivationPolicy)
        registerAppleEventHandler()
        setupMainMenu()
        setupMenuBar()
        reregisterHotkeys()
        NotificationCenter.default.addObserver(forName: .catchHotkeysShouldReload, object: nil, queue: .main) { [weak self] _ in
            self?.reregisterHotkeys()
        }
        _ = HistoryStore.shared.pruneExpiredItems(retention: SettingsStore.shared.keepHistoryDuration)
        clipboardMonitoringPreference = SettingsStore.shared.$clipboardHistoryEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { enabled in
                if enabled {
                    ClipboardHistoryStore.shared.pruneExpired(days: SettingsStore.shared.clipboardRetentionDays)
                    ClipboardHistoryStore.shared.startMonitoring()
                } else {
                    ClipboardHistoryStore.shared.stopMonitoring()
                }
            }
        menuBarIconPreference = SettingsStore.shared.$showMenuBarIcon
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                self?.updateMenuBarVisibility(enabled)
            }

        SystemPermissionsManager.shared.refreshStatus()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !SettingsStore.shared.hasCompletedOnboarding {
                OnboardingWindowController.shared.show()
            } else if !self.hasHandledOpenEvent && SettingsStore.shared.showMainWindowAtLaunch {
                var candidates = NSApp.orderedWindows
                for window in NSApp.windows where !candidates.contains(window) {
                    candidates.append(window)
                }
                if Self.resolveReopenAction(
                    windows: candidates,
                    hasCompletedOnboarding: true,
                    isRecordingActive: ScreenRecordingStudio.shared.state != .idle
                ) == .showMainWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    CatchMainWindowController.shared.show()
                }
            }
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public static func isStandardAppWindow(_ window: NSWindow) -> Bool {
        guard window.level != .statusBar else { return false }
        guard !NSStringFromClass(type(of: window)).contains("StatusBar") else { return false }
        return window.styleMask.contains(.titled) && window.canBecomeKey
    }

    public static func resolveReopenAction(
        windows: [NSWindow],
        hasCompletedOnboarding: Bool,
        isRecordingActive: Bool
    ) -> ReopenAction {
        let standardWindows = windows.filter(isStandardAppWindow)
        if let visibleWindow = standardWindows.first(where: { $0.isVisible && !$0.isMiniaturized }) {
            return .focusWindow(visibleWindow)
        }
        if let minimizedWindow = standardWindows.first(where: { $0.isMiniaturized }) {
            return .deminiaturizeWindow(minimizedWindow)
        }
        if isRecordingActive {
            return .keepCurrentSession
        }
        return hasCompletedOnboarding ? .showMainWindow : .showOnboarding
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SystemPermissionsManager.shared.refreshStatus()
        sender.activate(ignoringOtherApps: true)
        var candidates = sender.orderedWindows
        for window in sender.windows where !candidates.contains(window) {
            candidates.append(window)
        }
        switch Self.resolveReopenAction(
            windows: candidates,
            hasCompletedOnboarding: SettingsStore.shared.hasCompletedOnboarding,
            isRecordingActive: ScreenRecordingStudio.shared.state != .idle
        ) {
        case .focusWindow(let window):
            window.makeKeyAndOrderFront(nil)
        case .deminiaturizeWindow(let window):
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        case .showOnboarding:
            OnboardingWindowController.shared.show()
        case .showMainWindow:
            CatchMainWindowController.shared.show()
        case .keepCurrentSession:
            break
        }
        return true
    }

    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let recentProjects = ProjectStageReader.recentVideoProjects(historyStore: .shared, limit: 5)
        return buildDockMenu(recentProjects: recentProjects)
    }

    public func buildDockMenu(recentProjects: [StudioProjectSummary]) -> NSMenu {
        let menu = NSMenu(title: "Dock")
        menu.addItem(makeItem("Open Catch Library", action: #selector(cmdOpenMainLibrary), key: ""))
        menu.addItem(.separator())
        menu.addItem(makeItem("Capture Area", action: #selector(cmdCaptureArea), key: ""))
        menu.addItem(makeItem("Capture Fullscreen", action: #selector(cmdCaptureFullscreen), key: ""))
        menu.addItem(makeItem("Record Studio Take…", action: #selector(cmdOpenDualISOStudio), key: ""))
        menu.addItem(makeItem("Import Video / Episode…", action: #selector(cmdImportVideoEpisode), key: ""))

        if !recentProjects.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Recent Projects", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for project in recentProjects.prefix(5) {
                let item = makeItem(project.title, action: #selector(cmdOpenRecentURL(_:)), key: "")
                item.representedObject = project.sourceVideoURL
                menu.addItem(item)
            }
        }
        return menu
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        hasHandledOpenEvent = true
        for url in urls {
            if url.isFileURL {
                AnnotateWindowController.openFile(url: url)
            } else {
                URLSchemeRouter.execute(url: url)
            }
        }
    }

    private func registerAppleEventHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlStr = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: urlStr) else {
            return
        }
        hasHandledOpenEvent = true
        URLSchemeRouter.execute(url: url)
    }

    public func setupMainMenu() {
        let app = NSApplication.shared
        let mainMenu = buildMainMenu()
        app.mainMenu = mainMenu
        if let appMenu = mainMenu.items.first?.submenu,
           let servicesItem = appMenu.item(withTitle: "Services") {
            app.servicesMenu = servicesItem.submenu
        }
        if let windowItem = mainMenu.item(withTitle: "Window") {
            app.windowsMenu = windowItem.submenu
        }
        if let helpItem = mainMenu.item(withTitle: "Help") {
            app.helpMenu = helpItem.submenu
        }
    }

    public func buildMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        // 1. Catch (Application) menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Catch")
        appMenu.addItem(makeResponderItem("About Catch", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), key: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("Settings...", action: #selector(cmdOpenSettings), key: ","))
        appMenu.addItem(.separator())
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = NSMenu(title: "Services")
        appMenu.addItem(servicesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(makeResponderItem("Hide Catch", action: #selector(NSApplication.hide(_:)), key: "h"))
        appMenu.addItem(makeResponderItem("Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option]))
        appMenu.addItem(makeResponderItem("Show All", action: #selector(NSApplication.unhideAllApplications(_:)), key: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(makeResponderItem("Quit Catch", action: #selector(NSApplication.terminate(_:)), key: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 2. File menu
        let fileMenuItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(makeItem("New Recording", action: #selector(cmdOpenLoomStudio), key: "n"))
        fileMenu.addItem(makeItem("Import Video / Episode…", action: #selector(cmdImportVideoEpisode), key: "i"))
        fileMenu.addItem(makeItem("Import Brand Folder…", action: #selector(cmdImportBrandFolder), key: "b", modifiers: [.command, .option]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("Open in Annotate…", action: #selector(cmdOpenAnnotate), key: "o"))
        fileMenu.addItem(makeItem("Open from Clipboard", action: #selector(cmdOpenFromClipboard), key: "o", modifiers: [.command, .shift]))
        fileMenu.addItem(makeItem("Pin Screenshot…", action: #selector(cmdPinFile), key: "t", modifiers: [.command, .option]))
        let openRecentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentSubmenu = NSMenu(title: "Open Recent")
        recentSubmenu.delegate = self
        openRecentItem.submenu = recentSubmenu
        self.openRecentMenu = recentSubmenu
        fileMenu.addItem(openRecentItem)
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeResponderItem("Close Window", action: #selector(NSWindow.performClose(_:)), key: "w"))
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // 3. Edit menu
        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(makeResponderItem("Undo", action: Selector(("undo:")), key: "z"))
        editMenu.addItem(makeResponderItem("Redo", action: Selector(("redo:")), key: "z", modifiers: [.command, .shift]))
        editMenu.addItem(.separator())
        editMenu.addItem(makeResponderItem("Cut", action: #selector(NSText.cut(_:)), key: "x"))
        editMenu.addItem(makeResponderItem("Copy", action: #selector(NSText.copy(_:)), key: "c"))
        editMenu.addItem(makeResponderItem("Paste", action: #selector(NSText.paste(_:)), key: "v"))
        editMenu.addItem(makeResponderItem("Delete", action: #selector(NSText.delete(_:)), key: ""))
        editMenu.addItem(makeResponderItem("Select All", action: #selector(NSText.selectAll(_:)), key: "a"))
        editMenu.addItem(.separator())
        editMenu.addItem(makeItem("Find…", action: #selector(cmdFocusSearch), key: "f"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 4. View menu
        let viewMenuItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(makeItem("as Grid", action: #selector(cmdViewAsGrid), key: "1"))
        viewMenu.addItem(makeItem("as List", action: #selector(cmdViewAsList), key: "2"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeItem("Show/Hide Sidebar", action: #selector(cmdToggleSidebar), key: "s", modifiers: [.command, .control]))
        viewMenu.addItem(makeItem("Show/Hide Inspector", action: #selector(cmdToggleInspector), key: "i", modifiers: [.command, .option]))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeResponderItem("Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: [.command, .control]))
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // 5. Capture menu
        let captureMenuItem = NSMenuItem(title: "Capture", action: nil, keyEquivalent: "")
        let captureMenu = NSMenu(title: "Capture")
        captureMenu.addItem(makeItem("All-In-One", action: #selector(cmdAllInOne), key: "5", modifiers: [.command, .shift]))
        captureMenu.addItem(.separator())
        captureMenu.addItem(makeItem("Capture Area", action: #selector(cmdCaptureArea), key: "4", modifiers: [.command, .shift]))
        captureMenu.addItem(makeItem("Capture Previous Area", action: #selector(cmdCapturePreviousArea), key: "p", modifiers: [.command, .shift]))
        captureMenu.addItem(makeItem("Capture Fullscreen", action: #selector(cmdCaptureFullscreen), key: "3", modifiers: [.command, .shift]))
        captureMenu.addItem(makeItem("Capture Window", action: #selector(cmdCaptureWindow), key: "w", modifiers: [.command, .shift, .option]))
        captureMenu.addItem(makeItem("Self-Timer", action: #selector(cmdSelfTimer), key: "6", modifiers: [.command, .shift]))
        captureMenu.addItem(makeItem("Scrolling Capture", action: #selector(cmdScrollingCapture), key: "s", modifiers: [.command, .shift, .option]))
        captureMenu.addItem(.separator())
        captureMenu.addItem(makeItem("Catch Studio — Screen + Loom Bubble…", action: #selector(cmdOpenLoomStudio), key: "l", modifiers: [.command, .shift, .option]))
        captureMenu.addItem(makeItem("Catch Studio — Dual 4K ISO…", action: #selector(cmdOpenDualISOStudio), key: "k", modifiers: [.command, .shift, .option]))
        captureMenu.addItem(makeItem("Catch Studio — Podcast Camera…", action: #selector(cmdOpenPodcastCameraStudio), key: "p", modifiers: [.command, .shift, .option]))
        captureMenu.addItem(makeItem("Toggle Teleprompter", action: #selector(cmdToggleTeleprompter), key: "t", modifiers: [.command, .shift, .option]))
        captureMenu.addItem(makeItem("Toggle Camera Bubble", action: #selector(cmdToggleCameraBubble), key: "b", modifiers: [.command, .shift, .option]))
        captureMenu.addItem(.separator())
        captureMenu.addItem(makeItem("Capture Text (OCR)", action: #selector(cmdCaptureText), key: "2", modifiers: [.command, .shift]))
        captureMenu.addItem(makeItem("Read Aloud (Screenshot)", action: #selector(cmdReadAloud), key: "r", modifiers: [.command, .shift, .option]))
        captureMenuItem.submenu = captureMenu
        mainMenu.addItem(captureMenuItem)

        // 6. Window menu
        let windowMenuItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(makeResponderItem("Minimize", action: #selector(NSWindow.performMiniaturize(_:)), key: "m"))
        windowMenu.addItem(makeResponderItem("Zoom", action: #selector(NSWindow.performZoom(_:)), key: ""))
        windowMenu.addItem(.separator())
        windowMenu.addItem(makeItem("Main Library", action: #selector(cmdOpenMainLibrary), key: "0"))
        windowMenu.addItem(makeItem("Video Studio", action: #selector(cmdOpenVideoStudio), key: "e", modifiers: [.command, .shift]))
        windowMenu.addItem(makeItem("Capture History", action: #selector(cmdOpenHistory), key: "h", modifiers: [.command, .shift, .option]))
        windowMenu.addItem(makeItem("Clipboard History", action: #selector(cmdOpenClipboardHistory), key: "v", modifiers: [.command, .shift, .option]))
        windowMenu.addItem(makeItem("Restore Last Capture", action: #selector(cmdRestoreLast), key: "z", modifiers: [.command, .shift, .option]))
        windowMenu.addItem(.separator())
        windowMenu.addItem(makeResponderItem("Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), key: ""))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        // 7. Help menu
        let helpMenuItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(makeItem("Catch Help", action: #selector(cmdOpenHelp), key: "?"))
        helpMenu.addItem(makeItem("Keyboard Shortcuts", action: #selector(cmdOpenKeyboardShortcuts), key: "/", modifiers: [.command, .option]))
        helpMenu.addItem(makeItem("Onboarding & Feature Tour…", action: #selector(cmdOpenOnboarding), key: "o", modifiers: [.command, .option]))
        helpMenu.addItem(.separator())
        helpMenu.addItem(makeItem("Privacy & Permissions…", action: #selector(cmdOpenPrivacyPermissions), key: "p", modifiers: [.command, .option]))
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)

        return mainMenu
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(cmdViewAsGrid):
            let available = MainActor.assumeIsolated {
                CatchMainWindowController.shared.isMainWindowVisible
                    && CatchMainWindowController.shared.state.selectedSection.isLibrarySection
            }
            menuItem.state = MainActor.assumeIsolated {
                CatchMainWindowController.shared.state.viewMode == .grid ? .on : .off
            }
            return available
        case #selector(cmdViewAsList):
            let available = MainActor.assumeIsolated {
                CatchMainWindowController.shared.isMainWindowVisible
                    && CatchMainWindowController.shared.state.selectedSection.isLibrarySection
            }
            menuItem.state = MainActor.assumeIsolated {
                CatchMainWindowController.shared.state.viewMode == .list ? .on : .off
            }
            return available
        case #selector(cmdToggleSidebar):
            let visible = CatchMainWindowController.shared.isMainWindowVisible
            let collapsed = MainActor.assumeIsolated { CatchMainWindowController.shared.state.isSidebarCollapsed }
            menuItem.title = collapsed ? "Show Sidebar" : "Hide Sidebar"
            return visible
        case #selector(cmdToggleInspector):
            let visible = CatchMainWindowController.shared.isMainWindowVisible
            let inspectorOn = MainActor.assumeIsolated { CatchMainWindowController.shared.state.isInspectorVisible }
            menuItem.title = inspectorOn ? "Hide Inspector" : "Show Inspector"
            return visible
        case #selector(cmdFocusSearch):
            return CatchMainWindowController.shared.isMainWindowVisible
        case #selector(cmdOpenClipboardHistory):
            return SettingsStore.shared.clipboardHistoryEnabled
        default:
            return true
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === openRecentMenu else { return }
        menu.removeAllItems()
        let recentItems = Array(HistoryStore.shared.items.prefix(10))
        if recentItems.isEmpty {
            let empty = NSMenuItem(title: "No Recent Captures", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        for item in recentItems {
            let mi = makeItem(item.title, action: #selector(cmdOpenRecentURL(_:)), key: "")
            mi.representedObject = URL(fileURLWithPath: item.filePath)
            menu.addItem(mi)
        }
    }

    public func setupMenuBar() {
        updateMenuBarVisibility(SettingsStore.shared.showMenuBarIcon)
    }

    private func updateMenuBarVisibility(_ visible: Bool) {
        if !visible {
            if let observer = statusMenuTrackingObserver {
                NotificationCenter.default.removeObserver(observer)
                statusMenuTrackingObserver = nil
            }
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let mark = Bundle.module.url(forResource: "CatchMenuBar", withExtension: "png")
            .flatMap { NSImage(contentsOf: $0) }
        mark?.size = NSSize(width: 18, height: 18)
        mark?.isTemplate = true
        mark?.accessibilityDescription = "Catch"
        item.button?.image = mark ?? NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Catch")
        item.menu = buildStatusMenu()
        self.statusItem = item
    }

    public func buildStatusMenu() -> NSMenu {
        if let observer = statusMenuTrackingObserver {
            NotificationCenter.default.removeObserver(observer)
            statusMenuTrackingObserver = nil
        }
        let menu = NSMenu()
        menu.addItem(makeItem("Open Catch Library", action: #selector(cmdOpenMainLibrary), key: "0"))
        menu.addItem(.separator())
        menu.addItem(makeItem("All-In-One", action: #selector(cmdAllInOne), key: "5"))
        menu.addItem(.separator())
        menu.addItem(makeItem("Capture Area", action: #selector(cmdCaptureArea), key: "4"))
        menu.addItem(makeItem("Capture Previous Area", action: #selector(cmdCapturePreviousArea), key: ""))
        menu.addItem(makeItem("Capture Fullscreen", action: #selector(cmdCaptureFullscreen), key: "3"))
        menu.addItem(makeItem("Capture Window", action: #selector(cmdCaptureWindow), key: ""))
        menu.addItem(makeItem("Self-Timer", action: #selector(cmdSelfTimer), key: ""))
        menu.addItem(makeItem("Scrolling Capture", action: #selector(cmdScrollingCapture), key: ""))
        menu.addItem(.separator())
        menu.addItem(makeItem("Catch Studio — Screen + Loom Bubble...", action: #selector(cmdOpenLoomStudio), key: ""))
        menu.addItem(makeItem("Catch Studio — Dual 4K ISO (Clean Screen + 4K Cam + WAV)...", action: #selector(cmdOpenDualISOStudio), key: ""))
        menu.addItem(makeItem("Catch Studio — Podcast Camera (Full 4K Cam + Teleprompter + WAV)...", action: #selector(cmdOpenPodcastCameraStudio), key: ""))
        menu.addItem(makeItem("Video Studio…", action: #selector(cmdOpenVideoStudio), key: "e", modifiers: [.command, .shift]))
        menu.addItem(makeItem("Import Video / Episode…", action: #selector(cmdImportVideoEpisode), key: "i"))
        menu.addItem(makeItem("Import Brand Folder…", action: #selector(cmdImportBrandFolder), key: ""))
        menu.addItem(makeItem("Toggle Teleprompter", action: #selector(cmdToggleTeleprompter), key: ""))
        let endSession = makeItem("End Agent Capture Session", action: #selector(cmdEndAgentCaptureSession), key: "")
        menu.addItem(endSession)
        statusMenuTrackingObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: menu, queue: nil) { _ in
            endSession.isHidden = LocalStudioBridge.shared.captureKey == nil
        }
        menu.addItem(makeItem("Toggle Camera Bubble", action: #selector(cmdToggleCameraBubble), key: ""))
        menu.addItem(.separator())
        menu.addItem(makeItem("Capture Text (OCR)", action: #selector(cmdCaptureText), key: "2"))
        menu.addItem(makeItem("Read Aloud (Screenshot)", action: #selector(cmdReadAloud), key: ""))
        menu.addItem(makeItem("Open Annotate...", action: #selector(cmdOpenAnnotate), key: ""))
        menu.addItem(makeItem("Open from Clipboard", action: #selector(cmdOpenFromClipboard), key: ""))
        menu.addItem(makeItem("Pin Screenshot...", action: #selector(cmdPinFile), key: ""))
        menu.addItem(makeItem("Unlock All Pinned Screenshots", action: #selector(cmdUnlockPinned), key: ""))
        menu.addItem(.separator())
        menu.addItem(makeItem("Clipboard History...", action: #selector(cmdOpenClipboardHistory), key: ""))
        menu.addItem(makeItem("Paste Sequentially", action: #selector(cmdPasteSequential), key: ""))
        menu.addItem(.separator())
        menu.addItem(makeItem("Capture History", action: #selector(cmdOpenHistory), key: ""))
        menu.addItem(makeItem("Restore Last Capture", action: #selector(cmdRestoreLast), key: ""))
        menu.addItem(makeItem("Toggle Desktop Icons", action: #selector(cmdToggleDesktopIcons), key: ""))
        menu.addItem(makeItem("Toggle Quick Access Visibility", action: #selector(cmdToggleQuickAccess), key: ""))
        menu.addItem(.separator())
        menu.addItem(makeItem("Settings...", action: #selector(cmdOpenSettings), key: ","))
        menu.addItem(makeItem("Quit Catch", action: #selector(cmdQuit), key: "q"))
        return menu
    }

    private func makeItem(
        _ title: String,
        action: Selector,
        key: String,
        modifiers: NSEvent.ModifierFlags? = nil
    ) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
        mi.target = self
        if let modifiers {
            mi.keyEquivalentModifierMask = modifiers
        }
        return mi
    }

    private func makeResponderItem(
        _ title: String,
        action: Selector,
        key: String,
        modifiers: NSEvent.ModifierFlags? = nil
    ) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
        mi.target = nil
        if let modifiers {
            mi.keyEquivalentModifierMask = modifiers
        }
        return mi
    }

    @objc private func cmdAllInOne() { AllInOneHUDController.shared.show() }
    @objc private func cmdCaptureArea() { CaptureEngine.shared.captureArea() }
    @objc private func cmdCapturePreviousArea() { CaptureEngine.shared.capturePreviousArea() }
    @objc private func cmdCaptureFullscreen() { CaptureEngine.shared.captureFullscreen() }
    @objc private func cmdCaptureWindow() { CaptureEngine.shared.captureWindow() }
    @objc private func cmdSelfTimer() { CaptureEngine.shared.captureWithSelfTimer() }
    @objc private func cmdScrollingCapture() { ScrollingCaptureController.shared.beginScrollingCapture() }
    @objc private func cmdOpenLoomStudio() {
        ScreenRecordingStudio.shared.presentStudio(captureMode: .fullscreen, cameraMode: .floatingBubble)
    }
    @objc private func cmdOpenDualISOStudio() {
        ScreenRecordingStudio.shared.presentStudio(captureMode: .fullscreen, cameraMode: .separateFullResFile, exportWAVStems: true)
    }
    @objc private func cmdOpenPodcastCameraStudio() {
        ScreenRecordingStudio.shared.presentStudio(captureMode: .cameraOnly, exportWAVStems: true)
    }
    @objc private func cmdToggleTeleprompter() { TeleprompterController.shared.toggle() }
    @objc private func cmdEndAgentCaptureSession() { LocalStudioBridge.shared.endCaptureSession() }
    @objc private func cmdToggleCameraBubble() { CameraBubbleController.shared.toggle() }
    @objc private func cmdCaptureText() { OCRService.shared.captureTextFromScreen() }
    @objc private func cmdReadAloud() {
        Task { @MainActor in
            ReadAloudService.shared.captureAndReadAloud()
        }
    }
    @objc private func cmdOpenMainLibrary() { CatchMainWindowController.shared.show() }
    @objc private func cmdOpenAnnotate() { openFileForAnnotate() }
    @objc private func cmdOpenVideoStudio() { CatchMainWindowController.shared.show(section: .videoProjects) }
    @objc private func cmdImportVideoEpisode() { importVideoEpisodeFromPanel() }
    @objc private func cmdImportBrandFolder() { importBrandFolderFromPanel() }
    @objc private func cmdOpenFromClipboard() { AnnotateWindowController.openFromClipboard() }
    @objc private func cmdPinFile() { openFileForPin() }
    @objc private func cmdUnlockPinned() { PinnedScreenshotController.shared.unlockAll() }
    @objc private func cmdOpenClipboardHistory() { ClipboardWindowController.shared.show() }
    @objc private func cmdPasteSequential() { _ = ClipboardHistoryStore.shared.pasteNextSequential() }
    @objc private func cmdOpenHistory() { CatchMainWindowController.shared.show(section: .allCaptures) }
    @objc private func cmdRestoreLast() { QuickAccessOverlayManager.shared.restoreRecentlyClosed() }
    @objc private func cmdToggleDesktopIcons() { DesktopIconsManager.shared.toggleDesktopIcons() }
    @objc private func cmdToggleQuickAccess() { QuickAccessOverlayManager.shared.toggleTemporarilyHide() }
    @objc private func cmdOpenOnboarding() { OnboardingWindowController.shared.show() }
    @objc private func cmdOpenSettings() { SettingsWindowController.shared.show() }
    @objc private func cmdViewAsGrid() {
        MainActor.assumeIsolated { CatchMainWindowController.shared.setViewMode(.grid) }
    }
    @objc private func cmdViewAsList() {
        MainActor.assumeIsolated { CatchMainWindowController.shared.setViewMode(.list) }
    }
    @objc private func cmdToggleSidebar() {
        MainActor.assumeIsolated { CatchMainWindowController.shared.toggleSidebar() }
    }
    @objc private func cmdToggleInspector() {
        MainActor.assumeIsolated { CatchMainWindowController.shared.toggleInspector() }
    }
    @objc private func cmdFocusSearch() {
        MainActor.assumeIsolated { CatchMainWindowController.shared.focusSearchField() }
    }
    @objc private func cmdOpenHelp() {
        OnboardingWindowController.shared.show()
    }
    @objc private func cmdOpenKeyboardShortcuts() {
        SettingsWindowController.shared.show(pane: .shortcuts)
    }
    @objc private func cmdOpenPrivacyPermissions() {
        SystemPermissionsManager.shared.refreshStatus()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func cmdOpenRecentURL(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL,
              FileManager.default.fileExists(atPath: url.path) else { return }
        if ExternalMediaImporter.supportedExtensions.contains(url.pathExtension.lowercased()) {
            TakeReviewWindowController.shared.show(url: url)
        } else {
            AnnotateWindowController.openFile(url: url)
        }
    }
    @objc private func cmdQuit() { NSApp.terminate(nil) }

    public func openFileForAnnotate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url {
            AnnotateWindowController.openFile(url: url)
        }
    }

    public func openFileForPin() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url {
            PinnedScreenshotController.shared.pinFromFile(url: url)
        }
    }

    public func importVideoEpisodeFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Video / Episode"
        panel.message = "Select a local video or audio episode (referenced in place, never copied)."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.mpeg4Movie, .quickTimeMovie, .movie, .wav, .mpeg4Audio]
        for ext in ["m4v", "mkv"] {
            if let t = UTType(filenameExtension: ext) {
                types.append(t)
            }
        }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let result = try ExternalMediaImporter.importFile(at: url)
            TakeReviewWindowController.shared.show(url: result.sourceURL)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Could Not Import Media"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    public func importBrandFolderFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Brand Folder"
        panel.message = "Select a folder containing your logos, fonts, stings, music, SFX, or brand guide."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        do {
            let scan = try BrandFolderImporter.scanFolder(at: folderURL)
            let window = NSWindow(
                contentRect: NSRect(x: 200, y: 140, width: 760, height: 580),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Import Brand Kit — \(scan.suggestedName)"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: BrandFolderImportSheetView(
                scan: scan,
                brandKitStore: .shared
            ) { [weak window] _ in
                window?.close()
            })
            brandImportWindow = window
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Could Not Scan Brand Folder"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    public func reregisterHotkeys() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        hotKeyHandlers.removeAll()
        registerGlobalHotkeys()
    }

    private func registerGlobalHotkeys() {
        if !isHotKeyHandlerInstalled {
            var eventSpecs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                              EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
                guard let userData, let event else { return noErr }
                var hkID = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
                let runner = Unmanaged<CatchAppRunner>.fromOpaque(userData).takeUnretainedValue()
                if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
                    if hkID.id == 22 { StudioInkOverlay.shared.end() }
                } else {
                    runner.hotKeyHandlers[hkID.id]?()
                }
                return noErr
            }, eventSpecs.count, &eventSpecs, Unmanaged.passUnretained(self).toOpaque(), nil)
            isHotKeyHandlerInstalled = true
        }

        // Standard shortcuts (active immediately once macOS system screenshot shortcuts are disabled)
        registerHotKey(id: 1, keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(cmdKey | shiftKey)) {
            AllInOneHUDController.shared.show()
        }
        registerHotKey(id: 2, keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey)) {
            CaptureEngine.shared.captureArea()
        }
        registerHotKey(id: 3, keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey | shiftKey)) {
            CaptureEngine.shared.captureFullscreen()
        }
        registerHotKey(id: 4, keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | shiftKey)) {
            OCRService.shared.captureTextFromScreen()
        }

        // Conflict-free Option+Shift+Cmd shortcuts (always work alongside macOS defaults)
        registerHotKey(id: 10, keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            AllInOneHUDController.shared.show()
        }
        registerHotKey(id: 11, keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            CaptureEngine.shared.captureArea()
        }
        registerHotKey(id: 12, keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            CaptureEngine.shared.captureFullscreen()
        }
        registerHotKey(id: 13, keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            CaptureEngine.shared.captureWindow()
        }
        registerHotKey(id: 14, keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            ScrollingCaptureController.shared.beginScrollingCapture()
        }
        registerHotKey(id: 15, keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            OCRService.shared.captureTextFromScreen()
        }
        registerHotKey(id: 16, keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            HistoryWindowController.shared.show()
        }
        registerHotKey(id: 17, keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | shiftKey | optionKey)) { [weak self] in
            self?.openFileForAnnotate()
        }
        registerHotKey(id: 18, keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            ClipboardWindowController.shared.toggle()
        }
        registerHotKey(id: 19, keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | shiftKey | controlKey)) {
            _ = ClipboardHistoryStore.shared.pasteNextSequential()
        }
        registerHotKey(id: 20, keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            Task { @MainActor in
                ReadAloudService.shared.captureAndReadAloud()
            }
        }
        registerHotKey(id: 21, keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            ScreenRecordingStudio.shared.presentStudio()
        }
        registerHotKey(id: 22, keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(cmdKey | shiftKey | optionKey)) {
            StudioInkOverlay.shared.begin()
        }
    }

    private func registerHotKey(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        hotKeyHandlers[id] = handler
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: 0x43534854, id: id) // 'CSHT'
        RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        if let ref {
            hotKeyRefs.append(ref)
        }
    }
}
