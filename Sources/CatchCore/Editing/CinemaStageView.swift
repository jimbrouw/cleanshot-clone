import AppKit
import AVFoundation
import AVKit
import SwiftUI

// MARK: - AVPlayerView Wrapper (Adaptive Dark Stage)

struct CinemaAVPlayerView: NSViewRepresentable {
    let player: AVPlayer
    var showsControls: Bool = false

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = showsControls ? .inline : .none
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
        let desiredStyle: AVPlayerViewControlsStyle = showsControls ? .inline : .none
        if view.controlsStyle != desiredStyle {
            view.controlsStyle = desiredStyle
        }
    }
}

// MARK: - Left Column: Dark Cinema Stage, A/B Compare, Phone Width & Frame Comment Composer

struct CinemaStageView: View {
    @ObservedObject var model: TakeReviewModel
    @ObservedObject var controller: HyperFramesEditController
    let onSelectNote: (RevisionLedgerNote) -> Void

    @State private var isPlaying = false
    @FocusState private var commentFieldFocused: Bool

    var body: some View {
        VStack(spacing: 10) {
            stageTopStrip
            videoViewport
            StudioTimelineScrubberView(
                duration: model.duration,
                playhead: model.playhead,
                start: model.start,
                end: model.end,
                fps: model.nominalFPS,
                beats: controller.storyboardBeats,
                edlCuts: controller.edl?.cuts ?? [],
                notes: controller.revisionLedger.notes,
                onSeek: { sec in model.seek(to: sec, pause: true) },
                onUpdateStart: { sec in model.updateStart(sec, scrubPlayer: true) },
                onUpdateEnd: { sec in model.updateEnd(sec, scrubPlayer: true) },
                onSelectNote: { note in
                    model.seek(to: note.t, pause: true)
                    onSelectNote(note)
                }
            )
            transportBar
            if model.isCommentComposerOpen {
                inlineCommentComposer
            }
            shortcutHintFooter
        }
        .padding(14)
        .background(Color(catchHex: "#090B10"))
        .onReceive(model.player.publisher(for: \.timeControlStatus)) { status in
            isPlaying = (status == .playing)
        }
        .onChange(of: model.isCommentComposerOpen) { _, isOpen in
            if isOpen {
                DispatchQueue.main.async {
                    commentFieldFocused = true
                }
            }
        }
    }

    // MARK: - Top Track & Status Strip

    private var stageTopStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.isViewingEditedVersion ? Color.accentColor : Color.green)
                    .frame(width: 7, height: 7)
                Text(model.activeDisplayLabel)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(0.10)))

            if model.videoAspectRatio > 0 {
                let ratioText = VideoThumbnailMetadata.computeAspectRatioLabel(
                    width: Int((model.videoAspectRatio * 1000).rounded()),
                    height: 1000
                )
                Text(ratioText)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
            }

            if model.phonePreviewEnabled {
                Label("390pt Phone Legibility", systemImage: "iphone")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.yellow.opacity(0.16)))
            }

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
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: model.availableTracks.count > 2 ? 290 : 210)
            }

            if model.abCompareEnabled {
                HStack(spacing: 6) {
                    Text("Compare:")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                    Picker("Compare Target", selection: $model.compareSelection) {
                        Text("Raw Take").tag(ReviewTakeVersionSelection.rawTake)
                        ForEach(controller.versions) { ver in
                            Text(ver.version).tag(ReviewTakeVersionSelection.editedVersion(ver.version))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 110)

                    Text("Offset")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                    TextField("0.0", value: $model.compareOffsetSeconds, format: .number.precision(.fractionLength(0...2)))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption2.monospacedDigit())
                        .frame(width: 54)
                        .help("Seconds offset applied to comparison player for cut-length differences")
                }
            }
        }
    }

    // MARK: - Adaptive Video Viewport (9:16 + 16:9 + A/B Compare + 390pt Phone Frame)

    private var videoViewport: some View {
        GeometryReader { geo in
            let availW = max(240, geo.size.width)
            let availH = max(220, geo.size.height)

            ZStack {
                if model.abCompareEnabled {
                    HStack(spacing: 12) {
                        labeledPlayerTile(
                            title: model.activeDisplayLabel,
                            player: model.player,
                            showCaptions: model.captionsEnabled,
                            maxWidth: (availW - 12) / 2,
                            maxHeight: availH
                        )
                        labeledPlayerTile(
                            title: "\(model.compareSelection.label) (Muted · \(String(format: "%+.2fs", model.compareOffsetSeconds)))",
                            player: model.comparePlayer,
                            showCaptions: false,
                            maxWidth: (availW - 12) / 2,
                            maxHeight: availH
                        )
                    }
                } else if model.phonePreviewEnabled {
                    // 390pt phone width preview to inspect mobile caption & card legibility
                    let phoneW: CGFloat = min(390, availW - 24)
                    let phoneH: CGFloat = min(availH - 12, phoneW * (16.0 / 9.0))
                    VStack(spacing: 0) {
                        ZStack(alignment: .bottom) {
                            CinemaAVPlayerView(player: model.player, showsControls: false)
                                .frame(width: phoneW, height: phoneH)
                                .background(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 3)
                                )
                                .shadow(color: .black.opacity(0.7), radius: 24)
                                .onTapGesture { model.togglePlayPause() }

                            if model.captionsEnabled && !model.activeCaption.isEmpty {
                                captionPillOverlay(model.activeCaption)
                                    .padding(.bottom, 26)
                            }
                        }
                    }
                } else {
                    let ratio = model.videoAspectRatio > 0 ? model.videoAspectRatio : (16.0 / 9.0)
                    let fitted = fittedSize(aspectRatio: ratio, in: CGSize(width: availW, height: availH))
                    ZStack(alignment: .bottom) {
                        CinemaAVPlayerView(player: model.player, showsControls: false)
                            .frame(width: fitted.width, height: fitted.height)
                            .background(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.65), radius: 20)
                            .onTapGesture { model.togglePlayPause() }

                        if model.captionsEnabled && !model.activeCaption.isEmpty {
                            captionPillOverlay(model.activeCaption)
                                .padding(.bottom, 18)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minHeight: 300)
    }

    private func labeledPlayerTile(
        title: String,
        player: AVPlayer,
        showCaptions: Bool,
        maxWidth: CGFloat,
        maxHeight: CGFloat
    ) -> some View {
        let ratio = model.videoAspectRatio > 0 ? model.videoAspectRatio : (16.0 / 9.0)
        let fitted = fittedSize(aspectRatio: ratio, in: CGSize(width: maxWidth, height: max(180, maxHeight - 26)))
        return VStack(spacing: 6) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
            ZStack(alignment: .bottom) {
                CinemaAVPlayerView(player: player, showsControls: false)
                    .frame(width: fitted.width, height: fitted.height)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .onTapGesture { model.togglePlayPause() }

                if showCaptions && !model.activeCaption.isEmpty {
                    captionPillOverlay(model.activeCaption)
                        .padding(.bottom, 14)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func captionPillOverlay(_ text: String) -> some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.82)))
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
    }

    private func fittedSize(aspectRatio: Double, in bounds: CGSize) -> CGSize {
        let safeRatio = max(0.25, min(4.0, aspectRatio))
        let maxW = max(120, bounds.width)
        let maxH = max(120, bounds.height)
        if maxW / maxH > safeRatio {
            return CGSize(width: maxH * safeRatio, height: maxH)
        } else {
            return CGSize(width: maxW, height: maxW / safeRatio)
        }
    }

    // MARK: - Transport & Frame Action Controls

    private var transportBar: some View {
        HStack(spacing: 8) {
            Button {
                model.stepFrame(by: -1)
            } label: {
                Image(systemName: "backward.frame.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Step back 1 frame (←)")
            .disabled(model.duration <= 0)

            Button {
                model.togglePlayPause()
            } label: {
                Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill")
                    .frame(minWidth: 66)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help("Play / Pause (Space)")
            .disabled(model.duration <= 0)

            Button {
                model.stepFrame(by: 1)
            } label: {
                Image(systemName: "forward.frame.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Step forward 1 frame (→)")
            .disabled(model.duration <= 0)

            Divider()
                .frame(height: 16)
                .overlay(Color.white.opacity(0.18))

            Button("In [I]") {
                model.setStartToPlayhead()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Set In point at playhead (I)")
            .disabled(model.duration <= 0)

            Button("Out [O]") {
                model.setEndToPlayhead()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Set Out point at playhead (O)")
            .disabled(model.duration <= 0)

            Toggle(isOn: $model.captionsEnabled) {
                Text("CC")
                    .font(.caption.weight(.bold))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Toggle preview caption overlay")

            Spacer()

            Button {
                model.openInlineCommentComposer()
                commentFieldFocused = true
            } label: {
                Label("Comment at Frame", systemImage: "pin.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .help("Pin a revision note at this exact frame with automatic PNG grab (C)")
            .disabled(model.duration <= 0)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Inline Frame-Comment Composer (`C`)

    private var inlineCommentComposer: some View {
        HStack(alignment: .top, spacing: 10) {
            if let grab = model.composerFrameGrabImage {
                Image(nsImage: grab)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.65), lineWidth: 1)
                    )
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 72, height: 72)
                    .overlay {
                        Image(systemName: "camera.viewfinder")
                            .foregroundStyle(.white.opacity(0.6))
                    }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Label("Pin at \(model.formattedComposerTime)", systemImage: "mappin.and.ellipse")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(.orange)
                    Text("· PNG frame grab captured")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Button("Cancel") {
                        model.closeInlineCommentComposer()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }

                HStack(spacing: 8) {
                    TextField("What should change at this frame?", text: $model.composerCommentText)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .focused($commentFieldFocused)
                        .onSubmit {
                            model.submitInlineComment()
                        }

                    Button("Post Note") {
                        model.submitInlineComment()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.composerCommentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
                )
        )
        .preferredColorScheme(.dark)
    }

    private var shortcutHintFooter: some View {
        HStack(spacing: 12) {
            hintChip("Space", "Play/Pause")
            hintChip("←/→", "±1 frame")
            hintChip("⇧←/→", "±1s")
            hintChip("I/O", "In/Out")
            hintChip("C", "Comment")
            hintChip("⌘E", "Timeline Studio")
            Spacer()
        }
        .padding(.top, 2)
    }

    private func hintChip(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.12)))
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
        }
    }
}
