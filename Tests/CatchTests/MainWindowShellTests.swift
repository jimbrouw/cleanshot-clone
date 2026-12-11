import AppKit
import SwiftUI
import XCTest
@testable import CatchCore

final class MainWindowShellTests: XCTestCase {

    // MARK: - 1. Sidebar Section Model & Badge Counts from HistoryStore

    @MainActor
    func testSidebarSectionModelAndBadgeCountsFromHistoryStore() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainShellSidebar-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let history = HistoryStore(rootDirectory: dir.appendingPathComponent("History", isDirectory: true))
        let defaults = UserDefaults(suiteName: "MainShellSidebar-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        let brandStore = BrandKitStore(directory: dir.appendingPathComponent("BrandKits", isDirectory: true))
        let clipboard = ClipboardHistoryStore(storageURL: nil, defaults: defaults)

        let img = CaptureEngine.makeSyntheticImage(width: 320, height: 200, label: "Shot")
        let png = try XCTUnwrap(CatchDocument.pngData(from: img))

        let shot1 = history.recordCapture(image: img, imageData: png, title: "Dashboard", mediaType: .screenshot)
        let shot2 = history.recordCapture(image: img, imageData: png, title: "Billing Modal", mediaType: .screenshot)
        let gif1 = history.recordCapture(image: img, imageData: png, title: "Hover Animation", mediaType: .gif)
        let videoURL = dir.appendingPathComponent("demo.mp4")
        try Data("video-stub".utf8).write(to: videoURL)
        _ = history.recordExistingMedia(poster: img, fileURL: videoURL, title: "Product Demo", mediaType: .video)

        history.setPinned(true, ids: [shot1.id])
        history.moveToRecentlyDeleted(ids: [shot2.id])

        let state = CatchMainWindowState(
            historyStore: history,
            settings: settings,
            brandKitStore: brandStore,
            clipboardStore: clipboard,
            defaults: defaults
        )

        XCTAssertEqual(state.badgeCount(for: .allCaptures), 3)
        XCTAssertEqual(state.badgeCount(for: .screenshots), 1)
        XCTAssertEqual(state.badgeCount(for: .recordings), 1)
        XCTAssertEqual(state.badgeCount(for: .gifs), 1)
        XCTAssertEqual(state.badgeCount(for: .pinned), 1)
        XCTAssertEqual(state.badgeCount(for: .recentlyDeleted), 1)
        XCTAssertGreaterThanOrEqual(state.badgeCount(for: .brandKits), 1)

        // Move GIF to Recently Deleted and verify ⌘Z undo restores it
        state.selectedSection = .allCaptures
        state.selectItem(gif1.id, extending: false, toggling: false)
        state.moveSelectedToRecentlyDeleted()
        XCTAssertEqual(state.badgeCount(for: .allCaptures), 2)
        XCTAssertEqual(state.badgeCount(for: .recentlyDeleted), 2)
        XCTAssertTrue(state.canUndoDelete)

        XCTAssertTrue(state.undoLastDelete())
        XCTAssertEqual(state.badgeCount(for: .allCaptures), 3)
        XCTAssertEqual(state.badgeCount(for: .recentlyDeleted), 1)
    }

    // MARK: - 2. Library Filtering, Search (Title / OCR / Transcript) & Sort

    @MainActor
    func testLibraryFilteringSearchByTitleOCRTranscriptAndSorting() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainShellSearch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let history = HistoryStore(rootDirectory: dir.appendingPathComponent("History", isDirectory: true))
        let defaults = UserDefaults(suiteName: "MainShellSearch-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        let brandStore = BrandKitStore(directory: dir.appendingPathComponent("BrandKits", isDirectory: true))
        let clipboard = ClipboardHistoryStore(storageURL: nil, defaults: defaults)

        let img = CaptureEngine.makeSyntheticImage(width: 240, height: 160, label: "Search")
        let png = try XCTUnwrap(CatchDocument.pngData(from: img))

        let now = Date()
        let shotA = history.recordCapture(
            image: img,
            imageData: png,
            title: "Alpha Architecture",
            mediaType: .screenshot,
            createdAt: now.addingTimeInterval(-3600)
        )
        history.updateOCRText(for: shotA.id, text: "Quarterly Revenue Forecast Q4")
        history.flushPendingSearchFolding()

        let shotB = history.recordCapture(
            image: img,
            imageData: png,
            title: "Zeta Wireframe",
            mediaType: .screenshot,
            createdAt: now.addingTimeInterval(-60)
        )

        let videoURL = dir.appendingPathComponent("founder-interview.mp4")
        try Data(repeating: 0x11, count: 4096).write(to: videoURL)
        let projectDir = CatchEditEngine.defaultProjectDirectory(for: videoURL)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let transcript = CatchTranscriptDocument(
            engine: "test",
            language: "en",
            sourceAudioPath: videoURL.path,
            words: [
                TranscriptWord(text: "We", start: 3.0, end: 3.2),
                TranscriptWord(text: "rebuilt", start: 3.2, end: 3.6),
                TranscriptWord(text: "deterministic", start: 4.0, end: 4.7),
                TranscriptWord(text: "HyperFrames", start: 4.8, end: 5.5)
            ]
        )
        try JSONEncoder().encode(transcript).write(to: CatchEditEngine.sourceTranscriptURL(in: projectDir))

        let videoItem = history.recordExistingMedia(
            poster: img,
            fileURL: videoURL,
            title: "Episode 04",
            mediaType: .video,
            projectPath: projectDir.path,
            createdAt: now.addingTimeInterval(-1800)
        )

        let state = CatchMainWindowState(
            historyStore: history,
            settings: settings,
            brandKitStore: brandStore,
            clipboardStore: clipboard,
            defaults: defaults
        )

        // Title search
        state.selectedSection = .allCaptures
        state.searchQuery = "Zeta"
        XCTAssertEqual(state.displayedItems().map(\.id), [shotB.id])

        // OCR text search
        state.searchQuery = "Quarterly Revenue"
        XCTAssertEqual(state.displayedItems().map(\.id), [shotA.id])

        // Video transcript search
        state.searchQuery = "HyperFrames"
        XCTAssertEqual(state.displayedItems().map(\.id), [videoItem.id])

        // Clear search and test sorting
        state.searchQuery = ""
        state.sortKey = .name
        state.sortAscending = true
        XCTAssertEqual(state.displayedItems().map(\.title), ["Alpha Architecture", "Episode 04", "Zeta Wireframe"])

        state.sortKey = .date
        state.sortAscending = false
        XCTAssertEqual(state.displayedItems().map(\.id), [shotB.id, videoItem.id, shotA.id])

        // Multi-selection: click, Cmd-click toggle, Shift-click range
        state.selectItem(shotB.id, extending: false, toggling: false)
        XCTAssertEqual(state.selectedItemIDs, [shotB.id])
        state.selectItem(shotA.id, extending: false, toggling: true)
        XCTAssertEqual(state.selectedItemIDs, [shotB.id, shotA.id])
        state.selectItem(shotB.id, extending: false, toggling: false)
        state.selectItem(shotA.id, extending: true, toggling: false)
        XCTAssertEqual(state.selectedItemIDs, [shotB.id, videoItem.id, shotA.id])
    }

    // MARK: - 3. Grid/List, Sidebar & Section State Persisted Between Launches

    @MainActor
    func testMainWindowStatePersistsAcrossRelaunches() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainShellPersist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suite = "MainShellPersist-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let history = HistoryStore(rootDirectory: dir.appendingPathComponent("History", isDirectory: true))
        let settings = SettingsStore(defaults: defaults)
        let brandStore = BrandKitStore(directory: dir.appendingPathComponent("BrandKits", isDirectory: true))
        let clipboard = ClipboardHistoryStore(storageURL: nil, defaults: defaults)

        let firstLaunch = CatchMainWindowState(
            historyStore: history,
            settings: settings,
            brandKitStore: brandStore,
            clipboardStore: clipboard,
            defaults: defaults
        )
        firstLaunch.selectedSection = .recordings
        firstLaunch.viewMode = .list
        firstLaunch.columnVisibility = .detailOnly
        firstLaunch.sidebarWidth = 284
        firstLaunch.isInspectorVisible = false
        firstLaunch.gridTileSize = 276
        firstLaunch.sortKey = .size
        firstLaunch.sortAscending = true

        let relaunched = CatchMainWindowState(
            historyStore: history,
            settings: settings,
            brandKitStore: brandStore,
            clipboardStore: clipboard,
            defaults: defaults
        )
        XCTAssertEqual(relaunched.selectedSection, .recordings)
        XCTAssertEqual(relaunched.viewMode, .list)
        XCTAssertTrue(relaunched.isSidebarCollapsed)
        XCTAssertEqual(relaunched.sidebarWidth, 284, accuracy: 0.5)
        XCTAssertFalse(relaunched.isInspectorVisible)
        XCTAssertEqual(relaunched.gridTileSize, 276, accuracy: 0.5)
        XCTAssertEqual(relaunched.sortKey, .size)
        XCTAssertTrue(relaunched.sortAscending)
    }

    // MARK: - 4. Reopen Handling & Launch Preference

    @MainActor
    func testReopenActionRoutesToMainWindowAndOnboardingFirstRunOnly() {
        final class StubWindow: NSWindow {
            var stubVisible: Bool
            var stubMiniaturized: Bool

            init(styleMask: NSWindow.StyleMask, level: NSWindow.Level = .normal, visible: Bool, miniaturized: Bool = false) {
                self.stubVisible = visible
                self.stubMiniaturized = miniaturized
                super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: styleMask, backing: .buffered, defer: true)
                self.level = level
            }

            override var isVisible: Bool { stubVisible }
            override var isMiniaturized: Bool { stubMiniaturized }
            override var canBecomeKey: Bool { true }
        }

        let hud = StubWindow(styleMask: [.borderless], level: .floating, visible: true)
        let mainWin = StubWindow(styleMask: [.titled, .closable, .miniaturizable, .resizable], visible: true)
        let minimizedWin = StubWindow(styleMask: [.titled, .closable, .miniaturizable], visible: false, miniaturized: true)

        XCTAssertEqual(
            CatchAppRunner.resolveReopenAction(windows: [hud], hasCompletedOnboarding: true, isRecordingActive: false),
            .showMainWindow
        )
        XCTAssertEqual(
            CatchAppRunner.resolveReopenAction(windows: [], hasCompletedOnboarding: false, isRecordingActive: false),
            .showOnboarding
        )
        XCTAssertEqual(
            CatchAppRunner.resolveReopenAction(windows: [mainWin], hasCompletedOnboarding: true, isRecordingActive: false),
            .focusWindow(mainWin)
        )
        XCTAssertEqual(
            CatchAppRunner.resolveReopenAction(windows: [minimizedWin], hasCompletedOnboarding: true, isRecordingActive: false),
            .deminiaturizeWindow(minimizedWin)
        )
        XCTAssertEqual(
            CatchAppRunner.resolveReopenAction(windows: [], hasCompletedOnboarding: true, isRecordingActive: true),
            .keepCurrentSession
        )

        // Verify `showMainWindowAtLaunch` preference defaults to true and persists
        let defaults = UserDefaults(suiteName: "MainShellLaunchPref-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        XCTAssertTrue(settings.showMainWindowAtLaunch)
        settings.showMainWindowAtLaunch = false
        XCTAssertFalse(SettingsStore(defaults: defaults).showMainWindowAtLaunch)
    }

    // MARK: - 5. Main Menu Completeness & Zero Duplicate Key Equivalents

    @MainActor
    func testMainMenuHasViewAndHelpAndNoDuplicateShortcuts() throws {
        let mainMenu = CatchAppRunner.shared.buildMainMenu()
        let topMenus = mainMenu.items.compactMap(\.submenu)
        let titles = topMenus.map(\.title)

        XCTAssertEqual(titles, ["Catch", "File", "Edit", "View", "Capture", "Window", "Help"])

        let viewMenu = try XCTUnwrap(topMenus.first { $0.title == "View" })
        XCTAssertEqual(viewMenu.item(withTitle: "as Grid")?.keyEquivalent, "1")
        XCTAssertEqual(viewMenu.item(withTitle: "as List")?.keyEquivalent, "2")
        XCTAssertEqual(viewMenu.item(withTitle: "Show/Hide Sidebar")?.keyEquivalent, "s")
        XCTAssertEqual(viewMenu.item(withTitle: "Show/Hide Sidebar")?.keyEquivalentModifierMask, [.command, .control])
        XCTAssertEqual(viewMenu.item(withTitle: "Show/Hide Inspector")?.keyEquivalent, "i")
        XCTAssertEqual(viewMenu.item(withTitle: "Show/Hide Inspector")?.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(viewMenu.item(withTitle: "Enter Full Screen")?.keyEquivalent, "f")

        let helpMenu = try XCTUnwrap(topMenus.first { $0.title == "Help" })
        XCTAssertNotNil(helpMenu.item(withTitle: "Catch Help"))
        XCTAssertNotNil(helpMenu.item(withTitle: "Keyboard Shortcuts"))
        XCTAssertNotNil(helpMenu.item(withTitle: "Privacy & Permissions…"))

        // Recursively collect every key equivalent + modifier pair and verify zero duplicates
        struct ShortcutKey: Hashable {
            let key: String
            let modifiers: UInt
        }

        var seen: [ShortcutKey: String] = [:]
        func walk(_ menu: NSMenu, path: String) {
            for item in menu.items {
                if !item.keyEquivalent.isEmpty {
                    let normalized = ShortcutKey(
                        key: item.keyEquivalent.lowercased(),
                        modifiers: item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]).rawValue
                    )
                    let fullLabel = "\(path) > \(item.title)"
                    if let existing = seen[normalized] {
                        XCTFail("Duplicate menu shortcut '\(item.keyEquivalent)' (\(item.keyEquivalentModifierMask.rawValue)) shared by '\(existing)' and '\(fullLabel)'")
                    } else {
                        seen[normalized] = fullLabel
                    }
                }
                if let sub = item.submenu {
                    walk(sub, path: "\(path) > \(sub.title)")
                }
            }
        }
        walk(mainMenu, path: "MainMenu")
        XCTAssertGreaterThan(seen.count, 30)

        // Status menu starts with Open Catch Library
        let statusMenu = CatchAppRunner.shared.buildStatusMenu()
        XCTAssertEqual(statusMenu.items.first?.title, "Open Catch Library")
    }

    // MARK: - 6. Dock Menu Contents

    @MainActor
    func testDockMenuContainsCaptureActionsImportAndRecentProjects() {
        let fakeProjects = (1...7).map { idx in
            StudioProjectSummary(
                id: "proj-\(idx)",
                title: "Episode \(idx)",
                sourceVideoURL: URL(fileURLWithPath: "/tmp/ep\(idx).mp4"),
                projectDir: URL(fileURLWithPath: "/tmp/ep\(idx).catch-edit"),
                lane: "branded-ad-edit",
                brandKitID: nil,
                referenceReel: nil,
                stages: [],
                currentVersion: nil,
                qaVerdict: nil,
                openNotesCount: 0,
                updatedAt: Date(),
                hasMultiStream: false
            )
        }

        let dockMenu = CatchAppRunner.shared.buildDockMenu(recentProjects: fakeProjects)
        let titles = dockMenu.items.filter { !$0.isSeparatorItem }.map(\.title)

        XCTAssertTrue(titles.contains("Open Catch Library"))
        XCTAssertTrue(titles.contains("Capture Area"))
        XCTAssertTrue(titles.contains("Capture Fullscreen"))
        XCTAssertTrue(titles.contains("Record Studio Take…"))
        XCTAssertTrue(titles.contains("Import Video / Episode…"))
        XCTAssertTrue(titles.contains("Recent Projects"))

        // Capped at 5 most recent projects
        XCTAssertTrue(titles.contains("Episode 1"))
        XCTAssertTrue(titles.contains("Episode 5"))
        XCTAssertFalse(titles.contains("Episode 6"))
        XCTAssertFalse(titles.contains("Episode 7"))
    }

    // MARK: - 7. Settings Toolbar Tabs & All SettingsStore Keys Reachable

    func testAllSettingsStoreKeysAreReachableFromSettingsToolbarTabs() {
        XCTAssertEqual(
            SettingsPane.allCases,
            [.general, .capture, .recording, .videoStudio, .clipboard, .shortcuts, .cloud, .advanced]
        )
        for pane in SettingsPane.allCases {
            XCTAssertFalse(pane.title.isEmpty)
            XCTAssertNotNil(
                NSImage(systemSymbolName: pane.systemImage, accessibilityDescription: pane.title),
                "Missing SF Symbol \(pane.systemImage) for Settings pane \(pane.title)"
            )
        }

        // Every legacy SettingsTab maps cleanly to one of the 8 canonical panes
        for legacy in SettingsTab.allCases {
            let mapped = SettingsPane(from: legacy)
            XCTAssertTrue(SettingsPane.allCases.contains(mapped))
        }

        // Exact key coverage check: no SettingsStore key was dropped when reorganizing Settings
        let missing = SettingsStore.allSettingKeys.subtracting(SettingsPane.allExposedSettingKeys)
        let unknown = SettingsPane.allExposedSettingKeys.subtracting(SettingsStore.allSettingKeys)
        XCTAssertTrue(missing.isEmpty, "SettingsStore keys missing from Settings panes: \(missing.sorted())")
        XCTAssertTrue(unknown.isEmpty, "SettingsPane references unknown SettingsStore keys: \(unknown.sorted())")
    }

    // MARK: - 8. Opt-In Main Window Visual Inspection Screenshots (Light/Dark × Default/Min)

    @MainActor
    func testCaptureMainWindowScreenshotsForVisualInspection() async throws {
        guard ProcessInfo.processInfo.environment["CATCH_CAPTURE_MAIN_WINDOW_SHOTS"] == "1" else {
            throw XCTSkip("Set CATCH_CAPTURE_MAIN_WINDOW_SHOTS=1 to render and capture Main Window Light/Dark inspection screenshots.")
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let outDir = repoRoot.appendingPathComponent("docs/screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatchVisualShots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let history = HistoryStore(rootDirectory: tmpDir.appendingPathComponent("History", isDirectory: true))
        let defaults = UserDefaults(suiteName: "CatchVisualShots-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        settings.clipboardHistoryEnabled = true
        let brandStore = BrandKitStore(directory: tmpDir.appendingPathComponent("BrandKits", isDirectory: true))
        let clipboard = ClipboardHistoryStore(storageURL: nil, defaults: defaults)
        _ = clipboard.recordText("https://catch.app/studio", sourceAppName: "Safari")

        // Seed synthetic, non-personal captures for visual layout verification
        let now = Date()
        let img1 = CaptureEngine.makeSyntheticImage(width: 1280, height: 800, label: "Landing Page Hero")
        let img2 = CaptureEngine.makeSyntheticImage(width: 1440, height: 900, label: "API Latency Dashboard")
        let img3 = CaptureEngine.makeSyntheticImage(width: 1080, height: 1080, label: "Release Notes Card")
        let shot1 = history.recordCapture(
            image: img1,
            imageData: try XCTUnwrap(CatchDocument.pngData(from: img1)),
            title: "Landing Page Hero",
            mediaType: .screenshot,
            createdAt: now.addingTimeInterval(-120),
            sourceAppName: "Safari",
            sourceWindowTitle: "Design System Spec"
        )
        history.setPinned(true, ids: [shot1.id])
        history.addTag("launch", to: shot1.id)
        history.addTag("hero", to: shot1.id)
        history.updateOCRText(for: shot1.id, text: "Catch Video Studio — Local-first non-destructive editing on macOS.")
        history.flushPendingSearchFolding()

        let shot2 = history.recordCapture(
            image: img2,
            imageData: try XCTUnwrap(CatchDocument.pngData(from: img2)),
            title: "API Latency Dashboard",
            mediaType: .screenshot,
            createdAt: now.addingTimeInterval(-3600),
            sourceAppName: "Grafana",
            sourceWindowTitle: "P99 Overview"
        )
        history.addTag("metrics", to: shot2.id)

        _ = history.recordCapture(
            image: img3,
            imageData: try XCTUnwrap(CatchDocument.pngData(from: img3)),
            title: "Release Notes Loop",
            mediaType: .gif,
            createdAt: now.addingTimeInterval(-90_000),
            sourceAppName: "Keynote",
            sourceWindowTitle: "v2.0 Deck"
        )

        // Create a real synthetic MP4 clip so VideoThumbnailCache generates an actual poster + duration + aspect badge
        let videoURL = tmpDir.appendingPathComponent("Product-Demo-Take.mp4")
        let studio = ScreenRecordingStudio()
        studio.startRecording(outputDirectory: tmpDir, headlessSynthetic: true)
        for _ in 0..<80 where !studio.state.isActive {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(1200))
        let recordedURL: URL? = await withCheckedContinuation { cont in
            studio.stopRecording(historyStore: history, presentQuickAccess: false) { url, _ in
                cont.resume(returning: url)
            }
        }
        let targetVideo = recordedURL ?? videoURL
        if let firstVideo = history.items.first(where: { $0.mediaType == .video }) {
            history.renameItem(id: firstVideo.id, title: "Product Demo Take 01")
            let projectDir = CatchEditEngine.defaultProjectDirectory(for: targetVideo)
            try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
            let transcript = CatchTranscriptDocument(
                engine: "synthetic",
                language: "en",
                sourceAudioPath: targetVideo.path,
                words: [
                    TranscriptWord(text: "Welcome", start: 0.2, end: 0.6),
                    TranscriptWord(text: "to", start: 0.6, end: 0.7),
                    TranscriptWord(text: "Catch", start: 0.7, end: 1.0),
                    TranscriptWord(text: "Video", start: 1.0, end: 1.3),
                    TranscriptWord(text: "Studio.", start: 1.3, end: 1.8)
                ]
            )
            try JSONEncoder().encode(transcript).write(to: CatchEditEngine.sourceTranscriptURL(in: projectDir))
            _ = await VideoThumbnailCache.shared.thumbnail(for: targetVideo)
        }

        let state = CatchMainWindowState(
            historyStore: history,
            settings: settings,
            brandKitStore: brandStore,
            clipboardStore: clipboard,
            defaults: defaults
        )
        state.selectedSection = .allCaptures
        state.viewMode = .grid
        state.isInspectorVisible = true
        state.selectItem(shot1.id, extending: false, toggling: false)

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)

        let win = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 1200, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: 960, height: 620)
        win.title = "Catch"
        win.titleVisibility = .visible
        win.titlebarAppearsTransparent = true
        win.toolbarStyle = .unified
        win.contentViewController = NSHostingController(rootView: CatchMainWindowRootView(state: state))
        win.center()
        win.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)

        let configs: [(name: String, appearance: NSAppearance.Name, size: NSSize)] = [
            ("main-window-light-default.png", .aqua, NSSize(width: 1200, height: 780)),
            ("main-window-dark-default.png", .darkAqua, NSSize(width: 1200, height: 780)),
            ("main-window-light-min.png", .aqua, NSSize(width: 960, height: 620)),
            ("main-window-dark-min.png", .darkAqua, NSSize(width: 960, height: 620))
        ]

        for cfg in configs {
            win.appearance = NSAppearance(named: cfg.appearance)
            win.setContentSize(cfg.size)
            win.layoutIfNeeded()
            win.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            win.displayIfNeeded()

            let outURL = outDir.appendingPathComponent(cfg.name)
            try? FileManager.default.removeItem(at: outURL)

            // Prefer real macOS `screencapture -l <windowID>`
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-l", "\(win.windowNumber)", "-o", "-x", outURL.path]
            try? proc.run()
            proc.waitUntilExit()

            // Fallback to AppKit theme-frame rendering when Screen Recording TCC is unavailable in test runner
            if !FileManager.default.fileExists(atPath: outURL.path),
               let frameView = win.contentView?.superview ?? win.contentView {
                frameView.layoutSubtreeIfNeeded()
                let bounds = frameView.bounds
                if let rep = frameView.bitmapImageRepForCachingDisplay(in: bounds) {
                    frameView.cacheDisplay(in: bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try png.write(to: outURL)
                    }
                }
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path), "Missing screenshot \(cfg.name)")
        }

        win.orderOut(nil)
    }
}

// MARK: - QA Audit 2026-12-11 Regressions (P2-2 transcript cache, P2-3 undo, P2-6 snapshot ordering)

extension MainWindowShellTests {
    @MainActor
    private func makeShellState(_ prefix: String) -> (state: CatchMainWindowState, history: HistoryStore, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        let history = HistoryStore(rootDirectory: dir.appendingPathComponent("History", isDirectory: true))
        let defaults = UserDefaults(suiteName: "\(prefix)-\(UUID().uuidString)")!
        let state = CatchMainWindowState(
            historyStore: history,
            settings: SettingsStore(defaults: defaults),
            brandKitStore: BrandKitStore(directory: dir.appendingPathComponent("BrandKits", isDirectory: true)),
            clipboardStore: ClipboardHistoryStore(storageURL: nil, defaults: defaults),
            defaults: defaults
        )
        return (state, history, dir)
    }

    @MainActor
    func testTranscriptSearchAndInspectorPickUpAttachedAndReplacedTranscripts() throws {
        let (state, history, dir) = makeShellState("TranscriptCache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let img = CaptureEngine.makeSyntheticImage(width: 64, height: 64, label: "V")
        let videoURL = dir.appendingPathComponent("interview.mp4")
        try Data("video-stub".utf8).write(to: videoURL)
        let item = history.recordExistingMedia(poster: img, fileURL: videoURL, title: "Interview", mediaType: .video)
        let videoMTime = try FileManager.default.attributesOfItem(atPath: videoURL.path)[.modificationDate] as? Date

        // 1. Cache a miss before any transcript exists.
        XCTAssertNil(state.cachedTranscriptText(for: item))

        // 2. Attach a transcript to the sidecar without touching the video.
        try TakeCaptions.save([CaptionCue(start: 0, end: 1, text: "zanzibar quokka")], for: videoURL)
        XCTAssertEqual(state.cachedTranscriptText(for: item), "zanzibar quokka")

        // 3. Replace it with a source transcript in the edit project: the stale words must disappear.
        let projectDir = CatchEditEngine.defaultProjectDirectory(for: videoURL)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try QAAuditFixtures.writeTranscript(words: [TranscriptWord(text: "marmalade", start: 0, end: 0.5)], source: videoURL, projectDir: projectDir)
        try FileManager.default.removeItem(at: TakeCaptions.sidecar(for: videoURL))
        let replaced = state.cachedTranscriptText(for: item)
        XCTAssertEqual(replaced, "marmalade")
        XCTAssertFalse(replaced?.contains("zanzibar") ?? false)

        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: videoURL.path)[.modificationDate] as? Date, videoMTime,
                       "the raw media mtime never changed, so it can't be the cache key")
    }

    @MainActor
    func testUndoReportsOnlyItemsThatStillExist() throws {
        let (state, history, dir) = makeShellState("UndoPurged")
        defer { try? FileManager.default.removeItem(at: dir) }
        let img = CaptureEngine.makeSyntheticImage(width: 64, height: 64, label: "S")
        let png = try XCTUnwrap(CatchDocument.pngData(from: img))
        let a = history.recordCapture(image: img, imageData: png, title: "A", mediaType: .screenshot)
        let b = history.recordCapture(image: img, imageData: png, title: "B", mediaType: .screenshot)
        state.selectedSection = .allCaptures

        // One of two purged: undo restores exactly one and says so.
        state.moveItemsToRecentlyDeleted([a.id, b.id])
        history.deleteItem(id: a.id)
        XCTAssertTrue(state.undoLastDelete())
        XCTAssertEqual(state.selectedItemIDs, [b.id])
        XCTAssertTrue(state.statusBannerMessage?.hasPrefix("Restored 1 item(s)") ?? false, state.statusBannerMessage ?? "")
        XCTAssertTrue(history.items.contains { $0.id == b.id })

        // Both purged: undo reports nothing restored.
        state.moveItemsToRecentlyDeleted([b.id])
        history.deleteItem(id: b.id)
        XCTAssertFalse(state.undoLastDelete())
        XCTAssertFalse(state.statusBannerMessage?.hasPrefix("Restored") ?? true)
        XCTAssertFalse(state.canUndoDelete)
    }

    @MainActor
    func testOlderBackgroundReloadCannotOverwriteNewerSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("StaleReload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = HistoryStore(rootDirectory: dir)
        let img = CaptureEngine.makeSyntheticImage(width: 32, height: 32, label: "R")
        let png = try XCTUnwrap(CatchDocument.pngData(from: img))
        let item = history.recordCapture(image: img, imageData: png, title: "Race", mediaType: .screenshot)

        // Hold a background reload's publication (snapshot still shows the item as active).
        let held = LockedBox<(() -> Void)?>(nil)
        history.backgroundPublishInterceptor = { release in held.value = release }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                history.reload()
                cont.resume()
            }
        }
        history.backgroundPublishInterceptor = nil

        // A newer main-thread mutation publishes immediately.
        history.moveToRecentlyDeleted(ids: [item.id])
        XCTAssertTrue(history.deletedItems.contains { $0.id == item.id })

        // Release the older publication; it must be discarded.
        try XCTUnwrap(held.value)()
        for _ in 0..<10 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(history.deletedItems.contains { $0.id == item.id }, "stale snapshot must not resurrect the item")
        XCTAssertFalse(history.items.contains { $0.id == item.id })
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
