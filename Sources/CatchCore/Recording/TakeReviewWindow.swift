import AppKit
import SwiftUI
import AVFoundation
import AVKit
import Speech
import UniformTypeIdentifiers

public struct TakeReviewLaunchOptions: Sendable {
    public let initialLane: SkillLaneID?
    public let initialBrandKitSlug: String?
    public let initialReferenceReel: String?

    public init(
        initialLane: SkillLaneID? = nil,
        initialBrandKitSlug: String? = nil,
        initialReferenceReel: String? = nil
    ) {
        self.initialLane = initialLane
        self.initialBrandKitSlug = initialBrandKitSlug
        self.initialReferenceReel = initialReferenceReel
    }
}

/// Reviews and edits a finalized take in a 2-column Cinema Stage + Frame.io-style Studio Workspace
/// without ever modifying its raw source files.
public final class TakeReviewWindowController {
    public static let shared = TakeReviewWindowController()
    private var windows: [NSWindow] = []
    private var closeObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    /// Number of Review Studio windows currently retained by the controller.
    var retainedWindowCount: Int { windows.count }

    public func show(url: URL, launchOptions: TakeReviewLaunchOptions? = nil) {
        let discovered = Self.discoverBundle(for: url)
        show(bundle: discovered, launchOptions: launchOptions)
    }

    public func show(bundle: RecordedTakeBundle, launchOptions: TakeReviewLaunchOptions? = nil) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let (window, _) = self.makeWindow(bundle: bundle, launchOptions: launchOptions)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    @MainActor
    @discardableResult
    func makeWindow(bundle: RecordedTakeBundle, launchOptions: TakeReviewLaunchOptions? = nil) -> (NSWindow, TakeReviewModel) {
        let model = TakeReviewModel(bundle: bundle)
        if let opts = launchOptions {
            model.hyperFrames.applyLaunchOptions(
                lane: opts.initialLane,
                brandKitSlug: opts.initialBrandKitSlug,
                referenceReel: opts.initialReferenceReel
            )
        }
        let window = NSWindow(
            contentRect: NSRect(x: 90, y: 70, width: 1320, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 1120, height: 740)
        window.title = "Review Studio — \(bundle.primaryVideoURL.lastPathComponent)"
        window.toolbarStyle = .unified
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.setFrameAutosaveName("CatchTakeReviewStudioWindow")
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: TakeReviewStudioWorkspaceView(model: model, hostWindow: window))
        windows.removeAll { !$0.isVisible && closeObservers[ObjectIdentifier($0)] == nil }
        windows.append(window)

        // Release this specific window (and stop its playback/observers) as soon as it closes,
        // instead of waiting for the next Review Studio to open.
        let id = ObjectIdentifier(window)
        closeObservers[id] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window, weak model] _ in
            MainActor.assumeIsolated {
                model?.teardown()
                guard let self else { return }
                if let observer = self.closeObservers.removeValue(forKey: id) {
                    NotificationCenter.default.removeObserver(observer)
                }
                if let window {
                    window.contentViewController = nil
                    self.windows.removeAll { $0 === window }
                }
            }
        }
        return (window, model)
    }

    static func discoverBundle(for url: URL) -> RecordedTakeBundle {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let base: String?
        if stem.hasSuffix("-screen") {
            base = String(stem.dropLast("-screen".count))
        } else if stem.hasSuffix("-camera") {
            base = String(stem.dropLast("-camera".count))
        } else if stem.hasSuffix("-composite") {
            base = String(stem.dropLast("-composite".count))
        } else {
            base = nil
        }

        let handoff = try? TakeHandoffStore.read(for: url, verifyMediaStamp: false)

        guard let base else {
            let compositeFromHandoff = handoff?.composite_mp4.map { folder.appendingPathComponent($0) }
                .flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            let screenFromHandoff = handoff?.screen_mp4.map { folder.appendingPathComponent($0) }
                .flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            let cameraFromHandoff = handoff?.camera_mp4.map { folder.appendingPathComponent($0) }
                .flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            let micFromHandoff = handoff?.mic_wav.map { folder.appendingPathComponent($0) }
                .flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            let sysFromHandoff = handoff?.system_audio_wav.map { folder.appendingPathComponent($0) }
                .flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            return RecordedTakeBundle(
                primaryVideoURL: url,
                compositePreviewURL: compositeFromHandoff,
                screenVideoURL: screenFromHandoff,
                cameraVideoURL: cameraFromHandoff,
                cameraResolution: handoff?.camera_resolution,
                microphoneStemURL: micFromHandoff,
                systemAudioStemURL: sysFromHandoff
            )
        }
        let compositeCandidate = folder.appendingPathComponent("\(base)-composite.mp4")
        let screenCandidate = folder.appendingPathComponent("\(base)-screen.mp4")
        let cameraCandidate = folder.appendingPathComponent("\(base)-camera.mp4")
        let micCandidate = folder.appendingPathComponent("\(base)-mic.wav")
        let sysCandidate = folder.appendingPathComponent("\(base)-system-audio.wav")

        let compositeURL = fm.fileExists(atPath: compositeCandidate.path) ? compositeCandidate : nil
        let screenURL = fm.fileExists(atPath: screenCandidate.path) ? screenCandidate : nil
        let cameraURL = fm.fileExists(atPath: cameraCandidate.path) ? cameraCandidate : nil
        let micURL = fm.fileExists(atPath: micCandidate.path) ? micCandidate : nil
        let sysURL = fm.fileExists(atPath: sysCandidate.path) ? sysCandidate : nil
        let isTakeFolder = folder.lastPathComponent == base

        return RecordedTakeBundle(
            primaryVideoURL: url,
            compositePreviewURL: compositeURL,
            screenVideoURL: screenURL,
            cameraVideoURL: cameraURL,
            cameraResolution: handoff?.camera_resolution,
            microphoneStemURL: micURL,
            systemAudioStemURL: sysURL,
            takeDirectoryURL: isTakeFolder ? folder : nil
        )
    }
}

enum ReviewVideoTrack: String, CaseIterable {
    case composite = "Composite"
    case screen = "Screen"
    case camera = "Camera (Full-Res)"
}

enum ReviewDeliveryTarget: String, CaseIterable, Identifiable {
    case rawTake
    case editedVersion
    case trimmedCopy

    var id: String { rawValue }
}

@MainActor
final class TakeReviewModel: ObservableObject {
    let bundle: RecordedTakeBundle
    let hyperFrames: HyperFramesEditController
    @Published var selectedTrack: ReviewVideoTrack
    @Published private(set) var rawTrackURL: URL
    @Published private(set) var source: URL
    let player: AVPlayer
    let comparePlayer: AVPlayer
    @Published var duration: Double = 0
    @Published var nominalFPS: Double = 30.0
    @Published var videoAspectRatio: Double = 16.0 / 9.0
    @Published var playable = false
    @Published var start: Double = 0
    @Published var end: Double = 0
    @Published var busy = false
    @Published var message: String?
    @Published var uploadBusy = false
    @Published var uploadProgress: Double = 0
    @Published var anyone = false
    @Published var driveLink: URL?
    @Published var captions: [CaptionCue] = []
    @Published var captionStatus = "Generate captions when you need them."
    @Published var captionsEnabled = true
    @Published var transcribing = false
    @Published var playhead: Double = 0
    @Published var editedCopy: URL?
    @Published var shareEdited = false
    @Published var deliveryTarget: ReviewDeliveryTarget = .rawTake

    // Video Studio UX v2 Cinema Stage Controls
    @Published var abCompareEnabled: Bool = false {
        didSet { syncComparePlayerSourceAndTime() }
    }
    @Published var compareSelection: ReviewTakeVersionSelection = .rawTake {
        didSet { syncComparePlayerSourceAndTime() }
    }
    @Published var compareOffsetSeconds: Double = 0.0 {
        didSet { syncComparePlayerTimeOnly() }
    }
    @Published var phonePreviewEnabled: Bool = false

    // Inline Frame Comment Composer (`C`)
    @Published var isCommentComposerOpen: Bool = false
    @Published var composerCommentText: String = ""
    @Published var composerFrameGrabImage: NSImage?
    @Published private(set) var composerCapturedTime: Double?
    @Published private(set) var composerFrameGrabPath: String?
    private var compareSourceURL: URL?

    private var timeObserver: Any?
    private var transcriptionRequestID = UUID()

    var availableTracks: [ReviewVideoTrack] {
        var tracks: [ReviewVideoTrack] = []
        if bundle.compositePreviewURL != nil { tracks.append(.composite) }
        if bundle.screenVideoURL != nil { tracks.append(.screen) }
        if bundle.cameraVideoURL != nil { tracks.append(.camera) }
        return tracks
    }

    var hasBothVideoTracks: Bool {
        availableTracks.count > 1
    }

    var isViewingEditedVersion: Bool {
        hyperFrames.activeEditedVersion != nil
    }

    var activeDisplayLabel: String {
        if let edited = hyperFrames.activeEditedVersion {
            return "Edited \(edited.version)"
        }
        return "Raw Take (\(selectedTrack.rawValue))"
    }

    var availableDeliveryTargets: [ReviewDeliveryTarget] {
        var targets: [ReviewDeliveryTarget] = [.rawTake]
        if hyperFrames.activeEditedVersion != nil || !hyperFrames.versions.isEmpty {
            targets.append(.editedVersion)
        }
        if editedCopy != nil {
            targets.append(.trimmedCopy)
        }
        return targets
    }

    var resolvedDeliveryURL: URL {
        switch deliveryTarget {
        case .rawTake:
            return rawTrackURL
        case .editedVersion:
            if let active = hyperFrames.activeEditedVersion {
                return URL(fileURLWithPath: active.renderedMP4Path)
            }
            if let latest = hyperFrames.versions.last {
                return URL(fileURLWithPath: latest.renderedMP4Path)
            }
            return rawTrackURL
        case .trimmedCopy:
            return editedCopy ?? source
        }
    }

    func deliveryLabel(for target: ReviewDeliveryTarget) -> String {
        switch target {
        case .rawTake:
            return "Raw Take"
        case .editedVersion:
            let ver = hyperFrames.activeEditedVersion?.version ?? hyperFrames.versions.last?.version ?? "Edited"
            return "HyperFrames \(ver)"
        case .trimmedCopy:
            return "Trimmed Copy"
        }
    }

    var assetSummaryBadges: [String] {
        var badges: [String] = []
        if bundle.compositePreviewURL != nil { badges.append("Composite Preview") }
        if bundle.screenVideoURL != nil { badges.append("Screen MP4") }
        if bundle.cameraVideoURL != nil {
            if let res = bundle.cameraResolution {
                badges.append("Camera \(res) HEVC")
            } else {
                badges.append("Camera HEVC")
            }
        }
        if bundle.microphoneStemURL != nil { badges.append("Mic WAV") }
        if bundle.systemAudioStemURL != nil { badges.append("System WAV") }
        return badges
    }

    var activeCaption: String {
        captions.first { playhead >= $0.start && playhead < $0.end }?.text ?? ""
    }

    func switchTrack(to track: ReviewVideoTrack) {
        let targetURL: URL?
        switch track {
        case .composite: targetURL = bundle.compositePreviewURL
        case .screen: targetURL = bundle.screenVideoURL
        case .camera: targetURL = bundle.cameraVideoURL
        }
        guard let targetURL else { return }
        selectedTrack = track
        rawTrackURL = targetURL
        hyperFrames.selectedVersion = .rawTake
        deliveryTarget = .rawTake
        replacePlaybackSource(with: targetURL, resetTrimmedCopy: true)
    }

    func switchToPlaybackURL(_ url: URL) {
        if let edited = hyperFrames.activeEditedVersion,
           URL(fileURLWithPath: edited.renderedMP4Path).standardizedFileURL == url.standardizedFileURL {
            deliveryTarget = .editedVersion
        } else {
            deliveryTarget = .rawTake
        }
        replacePlaybackSource(with: url, resetTrimmedCopy: false)
    }

    var currentFrameNumber: Int {
        let fps = max(1.0, nominalFPS.isFinite ? nominalFPS : 30.0)
        return Int((max(0, playhead) * fps).rounded())
    }

    var formattedPlayhead: String {
        "\(HyperFramesFrameMarker.formatTimecode(playhead)) · f\(currentFrameNumber)"
    }

    func togglePlayPause() {
        if player.timeControlStatus == .playing {
            player.pause()
            comparePlayer.pause()
        } else {
            if duration > 0 && playhead >= max(0, duration - 0.05) {
                seek(to: 0, pause: false)
            }
            player.play()
            if abCompareEnabled {
                syncComparePlayerTimeOnly()
                comparePlayer.play()
            }
        }
    }

    func seek(to seconds: Double, pause: Bool = true) {
        let clamped = min(max(0, seconds.isFinite ? seconds : 0), max(duration, 0))
        if pause {
            player.pause()
            comparePlayer.pause()
        }
        playhead = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        if abCompareEnabled {
            syncComparePlayerTimeOnly()
        }
    }

    func stepFrame(by delta: Int) {
        let fps = max(1.0, nominalFPS.isFinite ? nominalFPS : 30.0)
        seek(to: playhead + (Double(delta) / fps), pause: true)
    }

    func stepSeconds(by delta: Double) {
        seek(to: playhead + delta, pause: true)
    }

    func updateStart(_ value: Double, scrubPlayer: Bool = true) {
        let maxBound = max(duration, 0)
        let clamped = min(max(0, value), maxBound)
        start = clamped
        if end < start {
            end = min(maxBound, max(start + 0.1, start))
        }
        if scrubPlayer {
            seek(to: start, pause: true)
        }
    }

    func updateEnd(_ value: Double, scrubPlayer: Bool = true) {
        let maxBound = max(duration, 0)
        let clamped = min(max(0, value), maxBound)
        end = clamped
        if start > end {
            start = max(0, min(end - 0.1, end))
        }
        if scrubPlayer {
            seek(to: end, pause: true)
        }
    }

    func setStartToPlayhead() {
        updateStart(playhead, scrubPlayer: false)
    }

    func setEndToPlayhead() {
        updateEnd(playhead, scrubPlayer: false)
    }

    // MARK: - Synchronized A/B Compare

    func toggleABCompare() {
        if !abCompareEnabled {
            // Default to comparing against Raw Take when viewing an edited version, or latest edited version when viewing Raw
            if hyperFrames.selectedVersion == .rawTake, let latest = hyperFrames.versions.last {
                compareSelection = .editedVersion(latest.version)
            } else {
                compareSelection = .rawTake
            }
            abCompareEnabled = true
        } else {
            abCompareEnabled = false
            comparePlayer.pause()
        }
    }

    func activateEvidenceComparison(
        beforeVersion: String,
        beforeTime: Double,
        afterVersion: String?,
        afterTime: Double
    ) {
        if let afterVersion, hyperFrames.versions.contains(where: { $0.version == afterVersion }) {
            hyperFrames.selectVersion(.editedVersion(afterVersion), rawFallback: rawTrackURL)
        }
        if beforeVersion == "raw" {
            compareSelection = .rawTake
        } else if hyperFrames.versions.contains(where: { $0.version == beforeVersion }) {
            compareSelection = .editedVersion(beforeVersion)
        } else {
            compareSelection = .rawTake
        }
        compareOffsetSeconds = beforeTime - afterTime
        abCompareEnabled = true
        seek(to: afterTime, pause: true)
    }

    private func syncComparePlayerSourceAndTime() {
        guard abCompareEnabled else {
            comparePlayer.pause()
            return
        }
        let targetURL = hyperFrames.playbackURL(for: compareSelection, rawFallback: rawTrackURL)
        if compareSourceURL?.standardizedFileURL != targetURL.standardizedFileURL {
            compareSourceURL = targetURL
            comparePlayer.replaceCurrentItem(with: AVPlayerItem(url: targetURL))
        }
        comparePlayer.isMuted = true
        syncComparePlayerTimeOnly()
        if player.timeControlStatus == .playing {
            comparePlayer.play()
        }
    }

    private func syncComparePlayerTimeOnly() {
        guard abCompareEnabled else { return }
        let targetSec = max(0, playhead + compareOffsetSeconds)
        let target = CMTime(seconds: targetSec, preferredTimescale: 600)
        comparePlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: - Inline Frame Comment Composer (`C`)

    var formattedComposerTime: String {
        let t = composerCapturedTime ?? playhead
        let fps = max(1.0, nominalFPS.isFinite ? nominalFPS : 30.0)
        let f = Int((max(0, t) * fps).rounded())
        return "\(HyperFramesFrameMarker.formatTimecode(t)) · f\(f)"
    }

    func openInlineCommentComposer() {
        player.pause()
        comparePlayer.pause()
        // Clean up any abandoned previous draft grab before capturing a fresh one
        if let oldGrab = composerFrameGrabPath {
            try? FileManager.default.removeItem(atPath: oldGrab)
            composerFrameGrabPath = nil
        }
        let currentURL = source
        let t = playhead
        let fps = nominalFPS
        let dur = max(duration, 0.1)
        let projectDir = hyperFrames.resolvedProjectDir
        let version = hyperFrames.activeVersionLabel
        let pin = RevisionLedgerStore.framePin(time: t, fps: fps, duration: dur)
        let grabURL = RevisionLedgerStore.frameGrabsDirURL(in: projectDir)
            .appendingPathComponent("pin-\(version)-f\(pin.frame)-\(UUID().uuidString.prefix(6)).png")

        composerCapturedTime = pin.t
        composerFrameGrabImage = nil
        isCommentComposerOpen = true

        Task.detached(priority: .userInitiated) {
            let captured = RevisionLedgerStore.captureFrameGrabPNG(
                from: currentURL,
                at: pin.t,
                destinationURL: grabURL
            )
            let img = captured ? NSImage(contentsOfFile: grabURL.path) : nil
            await MainActor.run { [weak self] in
                guard let self, self.isCommentComposerOpen else {
                    if captured { try? FileManager.default.removeItem(at: grabURL) }
                    return
                }
                self.composerFrameGrabPath = captured ? grabURL.path : nil
                self.composerFrameGrabImage = img
            }
        }
    }

    func closeInlineCommentComposer(preserveCapturedFile: Bool = false) {
        if !preserveCapturedFile, let grabPath = composerFrameGrabPath {
            try? FileManager.default.removeItem(atPath: grabPath)
        }
        isCommentComposerOpen = false
        composerCommentText = ""
        composerFrameGrabImage = nil
        composerCapturedTime = nil
        composerFrameGrabPath = nil
    }

    func submitInlineComment() {
        let trimmed = composerCommentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetTime = composerCapturedTime ?? playhead
        let preCapturedPath = composerFrameGrabPath
        _ = hyperFrames.addRevisionNote(
            text: trimmed,
            at: targetTime,
            fps: nominalFPS,
            duration: max(duration, 0.1),
            videoURL: source,
            existingFrameGrabPath: preCapturedPath
        )
        closeInlineCommentComposer(preserveCapturedFile: true)
    }

    private func replacePlaybackSource(with targetURL: URL, resetTrimmedCopy: Bool) {
        guard source.standardizedFileURL != targetURL.standardizedFileURL else { return }
        player.pause()
        comparePlayer.pause()
        transcriptionRequestID = UUID()
        transcribing = false
        source = targetURL
        if resetTrimmedCopy {
            editedCopy = nil
            shareEdited = false
        }
        player.replaceCurrentItem(with: AVPlayerItem(url: targetURL))
        loadSourceMetadata(for: targetURL)
        if abCompareEnabled {
            syncComparePlayerSourceAndTime()
        }
    }

    func transcribe() {
        guard !transcribing else { return }
        let targetURL = source
        let requestID = UUID()
        transcriptionRequestID = requestID
        transcribing = true
        captionStatus = "Transcribing on this Mac…"
        TakeCaptions.recognize(url: targetURL) { [weak self] result in
            DispatchQueue.main.async {
                guard let self,
                      self.source == targetURL,
                      self.transcriptionRequestID == requestID else { return }
                self.transcribing = false
                switch result {
                case .success(let cues):
                    self.captions = cues
                    self.captionStatus = cues.isEmpty ? "No speech was detected." : "Captions ready. Review the text and timing."
                    self.saveCaptions()
                case .failure(let error):
                    let nsError = error as NSError
                    if nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1110 {
                        self.captionStatus = "No speech was detected. Retry if the recording contains speech."
                    } else { self.captionStatus = "Transcription unavailable: \(error.localizedDescription)" }
                }
            }
        }
    }

    func saveCaptions() {
        do {
            try TakeCaptions.save(captions, for: source)
            TakeHandoffStore.updateCaptionsSidecarIfPresent(for: bundle.primaryVideoURL, cueCount: captions.count)
        } catch {
            captionStatus = "Could not save caption edits: \(error.localizedDescription)"
        }
    }

    func exportCaptions() {
        guard !captions.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + ".srt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.standardizedFileURL != source.standardizedFileURL else { captionStatus = "Choose a separate SRT file."; return }
        do { try TakeCaptions.srt(captions).write(to: url, atomically: true, encoding: .utf8); captionStatus = "Exported captions for the full recording: \(url.lastPathComponent)" }
        catch { captionStatus = "Caption export failed: \(error.localizedDescription)" }
    }

    func upload() {
        guard !uploadBusy else { return }
        uploadBusy = true; uploadProgress = 0; message = nil; driveLink = nil
        let uploadURL = resolvedDeliveryURL
        Task { @MainActor in
            do {
                let link = try await GoogleDrive.shared.upload(url: uploadURL, anyone: anyone) { self.uploadProgress = $0 }
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(link.absoluteString, forType: .string) else { driveLink = link; message = "Uploaded to Drive, but the link could not be copied. Open it in Drive."; uploadBusy = false; return }
                driveLink = link
                message = "Link copied for \(uploadURL.lastPathComponent). Drive may still be processing the video."
            } catch let error as DriveSharingError {
                driveLink = error.link; message = error.localizedDescription
            } catch { message = "Upload failed: \(error.localizedDescription). Retry to continue with the same Drive file." }
            uploadBusy = false
        }
    }

    deinit { if let timeObserver { player.removeTimeObserver(timeObserver) } }

    /// Stops playback and removes periodic observers when the hosting window closes.
    private(set) var isTornDown = false
    /// The workspace view's key-down monitor, removed on teardown in case `onDisappear` never fires.
    var keyMonitorToken: Any?
    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        if let keyMonitorToken {
            NSEvent.removeMonitor(keyMonitorToken)
            self.keyMonitorToken = nil
        }
        player.pause()
        comparePlayer.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        hyperFrames.onSelectPlaybackURL = nil
    }

    init(
        bundle: RecordedTakeBundle,
        hyperFramesController: HyperFramesEditController? = nil
    ) {
        self.bundle = bundle
        self.hyperFrames = hyperFramesController ?? HyperFramesEditController(bundle: bundle)
        let initialTrack: ReviewVideoTrack
        if bundle.compositePreviewURL != nil {
            initialTrack = .composite
        } else if bundle.screenVideoURL == nil && bundle.cameraVideoURL != nil {
            initialTrack = .camera
        } else {
            initialTrack = .screen
        }
        self.selectedTrack = initialTrack
        let initialURL: URL
        switch initialTrack {
        case .composite: initialURL = bundle.compositePreviewURL ?? bundle.primaryVideoURL
        case .screen: initialURL = bundle.screenVideoURL ?? bundle.primaryVideoURL
        case .camera: initialURL = bundle.cameraVideoURL ?? bundle.primaryVideoURL
        }
        self.rawTrackURL = initialURL
        self.source = initialURL
        self.player = AVPlayer(url: initialURL)
        self.comparePlayer = AVPlayer()
        self.comparePlayer.isMuted = true
        self.hyperFrames.onSelectPlaybackURL = { [weak self] nextURL in
            self?.switchToPlaybackURL(nextURL)
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                guard let self, seconds.isFinite else { return }
                self.playhead = max(0, seconds)
                if self.abCompareEnabled && self.player.timeControlStatus == .playing {
                    let expected = max(0, self.playhead + self.compareOffsetSeconds)
                    let current = self.comparePlayer.currentTime().seconds
                    if current.isFinite && abs(current - expected) > 0.18 {
                        self.comparePlayer.seek(to: CMTime(seconds: expected, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                }
            }
        }
        loadSourceMetadata(for: initialURL)
    }

    private func loadSourceMetadata(for url: URL) {
        playable = false
        duration = 0
        start = 0
        end = 0
        captions = []
        captionStatus = "Generate captions when you need them."
        let savedCaptions = TakeCaptions.load(for: url)
        if let savedCaptions {
            captions = savedCaptions
            captionStatus = savedCaptions.isEmpty ? "No speech was detected." : "Saved captions loaded."
        }
        Task {
            do {
                let asset = AVURLAsset(url: url)
                guard try await asset.load(.isPlayable) else { throw ReviewError.invalidDuration }
                let time = try await asset.load(.duration)
                let seconds = time.seconds
                guard seconds.isFinite, seconds > 0 else { throw ReviewError.invalidDuration }
                var detectedFPS: Double = 30.0
                var detectedRatio: Double = 16.0 / 9.0
                if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first {
                    if let rate = try? await videoTrack.load(.nominalFrameRate),
                       rate.isFinite, rate > 1 {
                        detectedFPS = Double(rate)
                    }
                    if let nat = try? await videoTrack.load(.naturalSize),
                       let tx = try? await videoTrack.load(.preferredTransform) {
                        let rect = CGRect(origin: .zero, size: nat).applying(tx)
                        let w = abs(rect.width)
                        let h = abs(rect.height)
                        if w > 0, h > 0 {
                            detectedRatio = Double(w / h)
                        }
                    }
                }
                await MainActor.run {
                    guard self.source == url else { return }
                    self.duration = seconds
                    self.nominalFPS = detectedFPS
                    self.videoAspectRatio = detectedRatio
                    self.end = seconds
                    self.playable = true
                    if savedCaptions == nil && SFSpeechRecognizer.authorizationStatus() == .authorized {
                        self.transcribe()
                    }
                }
            } catch {
                await MainActor.run {
                    guard self.source == url else { return }
                    self.message = "Could not open take: \(error.localizedDescription)"
                }
            }
        }
    }

    func exportCopy() {
        guard !busy, duration > 0, start >= 0, end <= duration, end > start else {
            message = "Choose an end time after the start time."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-trimmed.mp4"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        guard destination.standardizedFileURL != source.standardizedFileURL else {
            message = "Choose a new filename; the original take must be kept."
            return
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            message = "Choose a filename that does not already exist."
            return
        }
        busy = true
        let trimStart = start, trimEnd = end, captionSnapshot = captions
        TakeTrimmer.export(source: source, destination: destination, start: trimStart, end: trimEnd) { result in
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success:
                    self.editedCopy = destination
                    self.shareEdited = true
                    self.deliveryTarget = .trimmedCopy
                    do {
                        if !captionSnapshot.isEmpty {
                            try TakeCaptions.save(TakeCaptions.trimmed(captionSnapshot, start: trimStart, end: trimEnd), for: destination)
                        }
                        self.message = "Saved edited copy: \(destination.lastPathComponent)."
                    } catch { self.message = "Video saved, but captions could not be saved: \(error.localizedDescription)" }
                case .failure(let error):
                    self.message = "Export failed: \(error.localizedDescription). The original is unchanged."
                }
            }
        }
    }

    enum ReviewError: LocalizedError {
        case invalidDuration
        var errorDescription: String? { "The video has no usable duration." }
    }
}

enum TakeTrimmer {
    static func export(source: URL, destination: URL, start: Double, end: Double, completion: @escaping (Result<Void, Error>) -> Void) {
        guard source.standardizedFileURL != destination.standardizedFileURL,
              !FileManager.default.fileExists(atPath: destination.path),
              start.isFinite, end.isFinite, start >= 0, end > start,
              let export = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetHighestQuality) else {
            completion(.failure(TrimError.invalidRequest)); return
        }
        export.outputURL = destination
        export.outputFileType = .mp4
        export.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       end: CMTime(seconds: end, preferredTimescale: 600))
        export.exportAsynchronously {
            if export.status == .completed { completion(.success(())) }
            else {
                try? FileManager.default.removeItem(at: destination)
                completion(.failure(export.error ?? TrimError.failed))
            }
        }
    }
    enum TrimError: LocalizedError {
        case invalidRequest, failed
        var errorDescription: String? {
            switch self { case .invalidRequest: return "Choose a valid range and a new output file."; case .failed: return "The export did not complete." }
        }
    }
}

// MARK: - Studio Keyboard Shortcut Router (Testable & Text-Input Focus Safe)

public enum TakeReviewShortcutAction: Equatable, Sendable {
    case togglePlayPause
    case stepFrame(Int)
    case stepSeconds(Double)
    case setInPoint
    case setOutPoint
    case openCommentComposer
    case closeCommentComposer
    case openTimelineStudio
    case passThrough
}

public enum TakeReviewKeyboardRouter {
    /// Returns true when the active responder is a text input (TextField, TextEditor, NSTextField, NSTextView, NSSearchField, etc.).
    public static func isTextInputFocused(_ firstResponder: NSResponder?) -> Bool {
        guard let responder = firstResponder else { return false }
        if responder is NSText || responder is NSTextView || responder is NSTextField {
            return true
        }
        return false
    }

    public static func route(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags,
        firstResponder: NSResponder?,
        isCommentComposerOpen: Bool,
        isTargetWindowKey: Bool = true
    ) -> TakeReviewShortcutAction {
        guard isTargetWindowKey else { return .passThrough }

        // Suppress all playback/editing shortcuts while a text field / text view has focus.
        // Only Escape closes the inline comment composer.
        if isTextInputFocused(firstResponder) {
            if keyCode == 53 && isCommentComposerOpen {
                return .closeCommentComposer
            }
            return .passThrough
        }

        let mods = modifierFlags.intersection([.command, .option, .control, .shift])

        // ⌘E -> Open Timeline Studio
        if mods == .command, charactersIgnoringModifiers?.lowercased() == "e" {
            return .openTimelineStudio
        }

        // Ignore other Cmd/Opt/Ctrl combinations
        if !mods.isDisjoint(with: [.command, .option, .control]) {
            return .passThrough
        }

        switch keyCode {
        case 49: // Space
            return .togglePlayPause
        case 123: // Left Arrow
            return mods.contains(.shift) ? .stepSeconds(-1.0) : .stepFrame(-1)
        case 124: // Right Arrow
            return mods.contains(.shift) ? .stepSeconds(1.0) : .stepFrame(1)
        case 53: // Esc
            return isCommentComposerOpen ? .closeCommentComposer : .passThrough
        default:
            break
        }

        switch charactersIgnoringModifiers?.lowercased() {
        case "c":
            return .openCommentComposer
        case "i":
            return .setInPoint
        case "o":
            return .setOutPoint
        default:
            return .passThrough
        }
    }
}

// MARK: - 2-Column Native macOS Studio Workspace (`HSplitView` + Unified Toolbar + Keyboard Shortcuts)

private struct TakeReviewStudioWorkspaceView: View {
    @ObservedObject var model: TakeReviewModel
    @ObservedObject var controller: HyperFramesEditController
    weak var hostWindow: NSWindow?
    @State private var selectedTab: StudioInspectorTab = .create
    @State private var highlightedNoteID: String?
    @State private var keyMonitor: Any?

    init(model: TakeReviewModel, hostWindow: NSWindow? = nil) {
        self.model = model
        self.controller = model.hyperFrames
        self.hostWindow = hostWindow
    }

    var body: some View {
        HSplitView {
            CinemaStageView(
                model: model,
                controller: controller,
                onSelectNote: { note in
                    highlightedNoteID = note.id
                    selectedTab = .reviewQA
                }
            )
            .frame(minWidth: 520, idealWidth: 780, maxWidth: .infinity, maxHeight: .infinity)

            StudioInspectorView(
                model: model,
                controller: controller,
                selectedTab: $selectedTab,
                highlightedNoteID: highlightedNoteID,
                onOpenSettings: { SettingsWindowController.shared.show(tab: .recording) }
            )
            .frame(minWidth: 420, idealWidth: 480, maxWidth: 620, maxHeight: .infinity)
        }
        .frame(minWidth: 1120, minHeight: 740)
        .toolbar {
            // 1. Version Pill Switcher (`Raw` | `v1` | `v2` with QA status dots)
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 4) {
                    toolbarVersionPill(selection: .rawTake, title: "Raw", qaVerdict: controller.lastRawTakeQAResult?.verdict)
                    ForEach(controller.versions) { item in
                        toolbarVersionPill(
                            selection: .editedVersion(item.version),
                            title: item.version,
                            qaVerdict: item.qaVerdict
                        )
                    }
                    Button {
                        controller.reloadVersions()
                        controller.refreshStudioWorkspaceState()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh rendered versions & project checkpoints")
                }
            }

            // 2. Synchronized A/B Compare & 390pt Phone Width Preview
            ToolbarItemGroup(placement: .principal) {
                Button {
                    model.toggleABCompare()
                } label: {
                    Label("A/B Compare", systemImage: "rectangle.split.2x1")
                }
                .buttonStyle(.bordered)
                .tint(model.abCompareEnabled ? .accentColor : nil)
                .help("Side-by-side synchronized A/B version compare with offset")

                Toggle(isOn: $model.phonePreviewEnabled) {
                    Label("390pt Phone", systemImage: "iphone")
                }
                .toggleStyle(.button)
                .help("Preview at 390pt phone width to verify caption & card legibility")
                .disabled(model.abCompareEnabled)
            }

            // 3. Open Timeline Studio (`⌘E`) & Export / Share
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    controller.openHyperFramesStudio(
                        brandKitSlug: controller.selectedBrandKitSlug.isEmpty ? nil : controller.selectedBrandKitSlug
                    )
                } label: {
                    Label("Open Timeline Studio", systemImage: "sparkles.tv")
                }
                .keyboardShortcut("e", modifiers: .command)
                .help("Open full multi-track HyperFrames Timeline Studio (⌘E)")
                .disabled(controller.jobState.isRunning)

                Button {
                    selectedTab = .deliver
                } label: {
                    Label("Export / Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .onAppear { installKeyboardMonitor() }
        .onDisappear { removeKeyboardMonitor() }
    }

    private func toolbarVersionPill(
        selection: ReviewTakeVersionSelection,
        title: String,
        qaVerdict: String?
    ) -> some View {
        let isSelected = controller.selectedVersion == selection
        return Button {
            controller.selectVersion(selection, rawFallback: model.rawTrackURL)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(isSelected ? .bold : .medium))
                if let qaVerdict {
                    Circle()
                        .fill(qaDotColor(qaVerdict))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.14))
                    .overlay(Capsule().strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    private func qaDotColor(_ verdict: String) -> Color {
        switch verdict.uppercased() {
        case "PASS": return .green
        case "PASS_WITH_WARNINGS": return .orange
        default: return .red
        }
    }

    // MARK: - Studio Keyboard Shortcuts (Respecting Text Input Focus)

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        // Weak captures: NSEvent keeps local monitors alive until removed, and `onDisappear` is not
        // guaranteed when the window closes, so a strong capture would retain the whole Review Studio.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak model = self.model, weak controller = self.controller, weak hostWindow = self.hostWindow] event in
            guard let model, let controller else { return event }
            let isTargetKey: Bool
            if let host = hostWindow {
                isTargetKey = (NSApp.keyWindow === host && host.attachedSheet == nil)
            } else {
                isTargetKey = (NSApp.keyWindow?.attachedSheet == nil)
            }

            let action = TakeReviewKeyboardRouter.route(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifierFlags: event.modifierFlags,
                firstResponder: NSApp.keyWindow?.firstResponder,
                isCommentComposerOpen: model.isCommentComposerOpen,
                isTargetWindowKey: isTargetKey
            )

            switch action {
            case .passThrough:
                return event
            case .togglePlayPause:
                model.togglePlayPause()
                return nil
            case .stepFrame(let delta):
                model.stepFrame(by: delta)
                return nil
            case .stepSeconds(let delta):
                model.stepSeconds(by: delta)
                return nil
            case .setInPoint:
                model.setStartToPlayhead()
                return nil
            case .setOutPoint:
                model.setEndToPlayhead()
                return nil
            case .openCommentComposer:
                model.openInlineCommentComposer()
                return nil
            case .closeCommentComposer:
                model.closeInlineCommentComposer()
                return nil
            case .openTimelineStudio:
                controller.openHyperFramesStudio(
                    brandKitSlug: controller.selectedBrandKitSlug.isEmpty ? nil : controller.selectedBrandKitSlug
                )
                return nil
            }
        }
        keyMonitor = monitor
        model.keyMonitorToken = monitor
    }

    private func removeKeyboardMonitor() {
        // The model owns the token so a monitor is removed exactly once (teardown may have done it).
        keyMonitor = nil
        if let monitor = model.keyMonitorToken {
            NSEvent.removeMonitor(monitor)
            model.keyMonitorToken = nil
        }
    }
}
