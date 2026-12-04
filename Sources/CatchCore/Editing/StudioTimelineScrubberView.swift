import SwiftUI

// MARK: - Interactive Frame.io-Style Timeline Scrubber (Beats, EDL Cuts, In/Out Range & Comment Pins)

public struct StudioTimelineScrubberView: View {
    public let duration: Double
    public let playhead: Double
    public let start: Double
    public let end: Double
    public let fps: Double
    public let beats: [StudioBeatItem]
    public let edlCuts: [CatchEDLCut]
    public let notes: [RevisionLedgerNote]
    public let onSeek: (Double) -> Void
    public let onUpdateStart: (Double) -> Void
    public let onUpdateEnd: (Double) -> Void
    public let onSelectNote: (RevisionLedgerNote) -> Void

    @State private var hoveredNoteID: String?
    @State private var isDraggingPlayhead = false

    public init(
        duration: Double,
        playhead: Double,
        start: Double,
        end: Double,
        fps: Double,
        beats: [StudioBeatItem],
        edlCuts: [CatchEDLCut],
        notes: [RevisionLedgerNote],
        onSeek: @escaping (Double) -> Void,
        onUpdateStart: @escaping (Double) -> Void,
        onUpdateEnd: @escaping (Double) -> Void,
        onSelectNote: @escaping (RevisionLedgerNote) -> Void
    ) {
        self.duration = duration
        self.playhead = playhead
        self.start = start
        self.end = end
        self.fps = fps
        self.beats = beats
        self.edlCuts = edlCuts
        self.notes = notes
        self.onSeek = onSeek
        self.onUpdateStart = onUpdateStart
        self.onUpdateEnd = onUpdateEnd
        self.onSelectNote = onSelectNote
    }

    private var safeDuration: Double { max(0.001, duration.isFinite ? duration : 0.001) }

    public var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let trackY: CGFloat = 32

                ZStack(alignment: .topLeading) {
                    // 1. Base Track
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: width, height: 8)
                        .position(x: width / 2, y: trackY)

                    // 2. Active In/Out Range Highlight
                    let startX = xPosition(for: start, in: width)
                    let endX = xPosition(for: end, in: width)
                    let rangeW = max(2, endX - startX)
                    Capsule()
                        .fill(Color.accentColor.opacity(0.28))
                        .frame(width: rangeW, height: 8)
                        .position(x: startX + rangeW / 2, y: trackY)

                    // 3. EDL Cut Markers (red removed segments)
                    ForEach(Array(edlCuts.enumerated()), id: \.offset) { _, cut in
                        let cStart = xPosition(for: cut.start, in: width)
                        let cEnd = xPosition(for: cut.end, in: width)
                        let cWidth = max(3, cEnd - cStart)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.red.opacity(0.72))
                            .frame(width: cWidth, height: 8)
                            .position(x: cStart + cWidth / 2, y: trackY)
                            .help("EDL Cut: \(HyperFramesFrameMarker.formatTimecode(cut.start))–\(HyperFramesFrameMarker.formatTimecode(cut.end)) (\(cut.origin))")
                    }

                    // 4. Played Gradient Fill
                    let playedX = xPosition(for: playhead, in: width)
                    Capsule()
                        .fill(LinearGradient(
                            colors: [Color(catchHex: "#3B82F6"), Color(catchHex: "#8B5CF6"), Color(catchHex: "#EC4899")],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                        .frame(width: max(0, playedX), height: 8)
                        .position(x: playedX / 2, y: trackY)

                    // 5. Colored Storyboard Beat Ticks
                    ForEach(beats) { beat in
                        let bx = xPosition(for: beat.start, in: width)
                        RoundedRectangle(cornerRadius: 1)
                            .fill(toneColor(beat.tone))
                            .frame(width: 3, height: 14)
                            .position(x: bx, y: trackY)
                            .onTapGesture {
                                onSeek(beat.start)
                            }
                            .help("\(beat.title) @ \(HyperFramesFrameMarker.formatTimecode(beat.start))")
                    }

                    // 6. Draggable In / Out Range Handles
                    rangeHandle(isStart: true, x: startX, trackY: trackY, width: width)
                    rangeHandle(isStart: false, x: endX, trackY: trackY, width: width)

                    // 7. Playhead Needle
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.white)
                        .frame(width: 3, height: 24)
                        .shadow(color: .white.opacity(0.55), radius: 5)
                        .position(x: playedX, y: trackY)
                        .allowsHitTesting(false)

                    // 8. Numbered Comment Pins (matching video-review-canvas)
                    ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                        let px = xPosition(for: note.t, in: width)
                        let isHovered = hoveredNoteID == note.id
                        Button {
                            onSelectNote(note)
                        } label: {
                            Text("\(index + 1)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(note.status == .resolved ? Color.black : Color.white)
                                .frame(width: 20, height: 20)
                                .background(
                                    Circle()
                                        .fill(isHovered ? Color.yellow : (note.status == .resolved ? Color.green : Color.accentColor))
                                        .overlay(Circle().strokeBorder(Color(catchHex: "#090B10"), lineWidth: 1.5))
                                )
                        }
                        .buttonStyle(.plain)
                        .position(x: min(max(10, px), width - 10), y: 11)
                        .onHover { hovering in
                            hoveredNoteID = hovering ? note.id : nil
                        }
                        .help("#\(index + 1) [\(HyperFramesFrameMarker.formatTimecode(note.t))] \(note.text)")
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isDraggingPlayhead = true
                            let ratio = min(max(0, value.location.x / width), 1)
                            onSeek(ratio * safeDuration)
                        }
                        .onEnded { _ in
                            isDraggingPlayhead = false
                        }
                )
            }
            .frame(height: 50)

            // Bottom timecode & range bar
            HStack(spacing: 10) {
                let currentFrame = Int((max(0, playhead) * max(1, fps)).rounded())
                Text("\(HyperFramesFrameMarker.formatTimecode(playhead)) · f\(currentFrame)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                Text("/ \(HyperFramesFrameMarker.formatTimecode(duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))

                Spacer()

                Text("In \(HyperFramesFrameMarker.formatTimecode(start))  →  Out \(HyperFramesFrameMarker.formatTimecode(end))  (\(String(format: "%.1fs", max(0, end - start))))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                )
        )
    }

    private func rangeHandle(isStart: Bool, x: CGFloat, trackY: CGFloat, width: CGFloat) -> some View {
        let clampedX = min(max(4, x), width - 4)
        return RoundedRectangle(cornerRadius: 2)
            .fill(isStart ? Color.cyan : Color.orange)
            .frame(width: 6, height: 18)
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.black.opacity(0.6), lineWidth: 0.75))
            .position(x: clampedX, y: trackY + 12)
            .help(isStart ? "Drag In point (or press I)" : "Drag Out point (or press O)")
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let ratio = min(max(0, value.location.x / width), 1)
                        let sec = ratio * safeDuration
                        if isStart {
                            onUpdateStart(sec)
                        } else {
                            onUpdateEnd(sec)
                        }
                    }
            )
    }

    private func xPosition(for seconds: Double, in width: CGFloat) -> CGFloat {
        guard duration > 0, seconds.isFinite else { return 0 }
        let ratio = min(max(0, seconds / safeDuration), 1)
        return CGFloat(ratio) * width
    }

    private func toneColor(_ tone: StudioTone) -> Color {
        switch tone {
        case .green: return .green
        case .amber: return .yellow
        case .red: return .red
        case .mute: return .gray
        case .accent: return .cyan
        }
    }
}
