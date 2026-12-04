import AppKit
import SwiftUI
import AVFoundation
import AVKit
import Speech
import UniformTypeIdentifiers

/// Reviews a finalized take without modifying its source file.
public final class TakeReviewWindowController {
    public static let shared = TakeReviewWindowController()
    private var windows: [NSWindow] = []

    public func show(url: URL) {
        let discovered = Self.discoverBundle(for: url)
        show(bundle: discovered)
    }

    public func show(bundle: RecordedTakeBundle) {
        DispatchQueue.main.async {
            let model = TakeReviewModel(bundle: bundle)
            let window = NSWindow(contentRect: NSRect(x: 160, y: 100, width: 920, height: 820),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.minSize = NSSize(width: 760, height: 640)
            window.title = "Review Take — \(bundle.primaryVideoURL.lastPathComponent)"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TakeReviewView(model: model))
            self.windows.removeAll { !$0.isVisible }
            self.windows.append(window)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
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
    @Published var duration: Double = 0
    @Published var nominalFPS: Double = 30.0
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

    func seek(to seconds: Double, pause: Bool = true) {
        let clamped = min(max(0, seconds.isFinite ? seconds : 0), max(duration, 0))
        if pause {
            player.pause()
        }
        playhead = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stepFrame(by delta: Int) {
        let fps = max(1.0, nominalFPS.isFinite ? nominalFPS : 30.0)
        seek(to: playhead + (Double(delta) / fps), pause: true)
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

    private func replacePlaybackSource(with targetURL: URL, resetTrimmedCopy: Bool) {
        guard source.standardizedFileURL != targetURL.standardizedFileURL else { return }
        player.pause()
        transcriptionRequestID = UUID()
        transcribing = false
        source = targetURL
        if resetTrimmedCopy {
            editedCopy = nil
            shareEdited = false
        }
        player.replaceCurrentItem(with: AVPlayerItem(url: targetURL))
        loadSourceMetadata(for: targetURL)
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
        self.hyperFrames.onSelectPlaybackURL = { [weak self] nextURL in
            self?.switchToPlaybackURL(nextURL)
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                if seconds.isFinite {
                    self?.playhead = max(0, seconds)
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
                if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first,
                   let rate = try? await videoTrack.load(.nominalFrameRate),
                   rate.isFinite, rate > 1 {
                    detectedFPS = Double(rate)
                }
                await MainActor.run {
                    guard self.source == url else { return }
                    self.duration = seconds
                    self.nominalFPS = detectedFPS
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
                        self.message = "Saved edited copy: \(destination.lastPathComponent). Open it in Review to check and export its captions."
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

private struct TakePlaybackView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

private struct TakeReviewView: View {
    @ObservedObject var model: TakeReviewModel
    @ObservedObject private var drive = GoogleDrive.shared
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(model.playable ? "Saved on this Mac — \(model.activeDisplayLabel)" : "Checking local recording…")
                        .font(.headline)
                    Spacer()
                    if model.hasBothVideoTracks && !model.isViewingEditedVersion {
                        Picker("Track", selection: Binding(
                            get: { model.selectedTrack },
                            set: { model.switchTrack(to: $0) }
                        )) {
                            ForEach(model.availableTracks, id: \.self) { track in
                                Text(track.rawValue).tag(track)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: model.availableTracks.count > 2 ? 320 : 240)
                    }
                }
                if model.bundle.hasMultipleAssets || model.bundle.cameraVideoURL != nil {
                    HStack(spacing: 6) {
                        ForEach(model.assetSummaryBadges, id: \.self) { badge in
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.secondary.opacity(0.16)))
                        }
                        Spacer()
                        if let folder = model.bundle.takeDirectoryURL {
                            Button("Show Take Folder in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting(model.bundle.allAssetURLs)
                                _ = folder
                            }
                            .controlSize(.small)
                        }
                    }
                }
                ZStack(alignment: .bottom) {
                    TakePlaybackView(player: model.player).frame(minHeight: 240)
                    if model.captionsEnabled && !model.activeCaption.isEmpty {
                        Text(model.activeCaption).padding(8).background(.black.opacity(0.8)).foregroundStyle(.white).cornerRadius(6).padding(.bottom, 38).allowsHitTesting(false)
                    }
                }

                // Linked Playhead & Frame Controls (directly synced to the video player above & Start/End sliders below)
                HStack(spacing: 8) {
                    Label(model.formattedPlayhead, systemImage: "film")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))

                    Button {
                        model.stepFrame(by: -1)
                    } label: {
                        Image(systemName: "backward.frame.fill")
                    }
                    .controlSize(.small)
                    .help("Step back 1 frame")
                    .disabled(model.duration <= 0)

                    Button {
                        model.stepFrame(by: 1)
                    } label: {
                        Image(systemName: "forward.frame.fill")
                    }
                    .controlSize(.small)
                    .help("Step forward 1 frame")
                    .disabled(model.duration <= 0)

                    Divider().frame(height: 14)

                    Button("Set Start (\(model.start, specifier: "%.1f")s)") {
                        model.setStartToPlayhead()
                    }
                    .controlSize(.small)
                    .help("Set Start point to the video's current playhead")
                    .disabled(model.duration <= 0)

                    Button("Set End (\(model.end, specifier: "%.1f")s)") {
                        model.setEndToPlayhead()
                    }
                    .controlSize(.small)
                    .help("Set End point to the video's current playhead")
                    .disabled(model.duration <= 0)

                    Spacer()

                    Text("Selected \(max(0, model.end - model.start), specifier: "%.1f")s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                // In-App HyperFrames AI Video Editing Panel (Runtime Banner, Version Switcher, Frame Actions, Presets, Agent Edit)
                HyperFramesReviewPanelView(
                    controller: model.hyperFrames,
                    rawFallbackURL: model.rawTrackURL,
                    currentPlayhead: model.playhead,
                    fps: model.nominalFPS,
                    trimStart: model.start,
                    trimEnd: model.end,
                    onSeekToTime: { seconds in
                        model.seek(to: seconds, pause: true)
                    },
                    onOpenSettings: { SettingsWindowController.shared.show(tab: .recording) }
                )

                HStack {
                    Toggle("CC", isOn: $model.captionsEnabled).toggleStyle(.button)
                    Text(model.captionStatus).font(.caption).textSelection(.enabled)
                    Spacer()
                    Button("Export Captions") { model.exportCaptions() }.disabled(model.captions.isEmpty || model.transcribing)
                    Button(model.captions.isEmpty ? "Generate Captions" : "Regenerate Captions") { model.transcribe() }
                        .disabled(model.transcribing || model.duration <= 0)
                }
                if !model.captions.isEmpty {
                    DisclosureGroup("Correct captions") {
                        ScrollView {
                            VStack {
                                ForEach($model.captions) { $cue in
                                    HStack {
                                        Text("\(cue.start, specifier: "%.1f")s").font(.caption.monospacedDigit()).frame(width: 55)
                                        TextField("Caption", text: $cue.text).onChange(of: cue.text) { _, _ in model.saveCaptions() }
                                        Button("Play") { model.player.seek(to: CMTime(seconds: cue.start, preferredTimescale: 600)); model.player.play() }
                                    }
                                }
                            }
                        }.frame(maxHeight: 130)
                    }
                }
                HStack(spacing: 8) {
                    Text("Start \(model.start, specifier: "%.1f")s")
                        .font(.caption.monospacedDigit())
                        .frame(width: 72, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { model.start },
                            set: { model.updateStart($0, scrubPlayer: true) }
                        ),
                        in: 0...max(model.duration, 0.001)
                    )
                    Button("Set Here") { model.setStartToPlayhead() }
                        .controlSize(.mini)
                        .disabled(model.duration <= 0)
                    Button("Show") { model.seek(to: model.start, pause: true) }
                        .controlSize(.mini)
                        .disabled(model.duration <= 0)
                }
                HStack(spacing: 8) {
                    Text("End \(model.end, specifier: "%.1f")s")
                        .font(.caption.monospacedDigit())
                        .frame(width: 72, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { model.end },
                            set: { model.updateEnd($0, scrubPlayer: true) }
                        ),
                        in: 0...max(model.duration, 0.001)
                    )
                    Button("Set Here") { model.setEndToPlayhead() }
                        .controlSize(.mini)
                        .disabled(model.duration <= 0)
                    Button("Show") { model.seek(to: model.end, pause: true) }
                        .controlSize(.mini)
                        .disabled(model.duration <= 0)
                }
                Text("Exports always create a new copy; the raw take is never overwritten.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Preview from Start") { model.player.seek(to: CMTime(seconds: model.start, preferredTimescale: 600)); model.player.play() }
                    Button("Export Trimmed Copy (\(model.activeDisplayLabel))") { model.exportCopy() }.disabled(model.busy || model.duration <= 0)
                    Button("Reveal \(model.activeDisplayLabel) in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.source]) }
                    if let copy = model.editedCopy { Button("Review Trimmed Copy") { TakeReviewWindowController.shared.show(url: copy) } }
                    if model.busy { ProgressView().controlSize(.small) }
                }
                Divider()
                Text("Share & Delivery").font(.headline)
                if model.availableDeliveryTargets.count > 1 {
                    Picker("Deliver", selection: $model.deliveryTarget) {
                        ForEach(model.availableDeliveryTargets) { target in
                            Text(model.deliveryLabel(for: target)).tag(target)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(model.uploadBusy)
                } else {
                    Text("Deliver: Raw Take").font(.caption)
                }
                Text("Account: \(drive.account ?? "Not connected")  •  File: \(model.resolvedDeliveryURL.lastPathComponent)").font(.caption).textSelection(.enabled)
                HStack {
                    Picker("Access", selection: $model.anyone) {
                        Text("Restricted").tag(false)
                        Text("Anyone with the link").tag(true)
                    }.frame(width: 270).disabled(model.uploadBusy)
                    Button("Upload and Copy Link") { model.upload() }.disabled(model.uploadBusy || drive.transferring || drive.account == nil || model.duration <= 0)
                    if model.uploadBusy { ProgressView(value: model.uploadProgress).frame(width: 100) }
                    if let link = model.driveLink { Button("Open in Drive") { NSWorkspace.shared.open(link) } }
                }
                if drive.account == nil { Button("Connect Google Drive in Settings") { SettingsWindowController.shared.show(tab: .recording) } }
                if let message = model.message { Text(message).font(.caption).textSelection(.enabled) }
                Text("In Drive, open the video → File information → Manage caption tracks → Add new caption tracks. Select the SRT for the video you uploaded.").font(.caption).foregroundStyle(.secondary)
            }
            .padding()
        }
    }
}
