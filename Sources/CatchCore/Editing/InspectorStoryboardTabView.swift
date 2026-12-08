import SwiftUI

// MARK: - Storyboard & Transcript Tab (Editor's Summary, Beat Map & Unified Interactive Word Transcript)

struct InspectorStoryboardTabView: View {
    @ObservedObject var model: TakeReviewModel
    @ObservedObject var controller: HyperFramesEditController

    @State private var selectionAnchorIndex: Int?
    @State private var selectionEndIndex: Int?
    @State private var overlayTextInput: String = ""
    @State private var showInlineCaptionEditor: Bool = false

    private var selectedIndexRange: ClosedRange<Int>? {
        guard let a = selectionAnchorIndex else { return nil }
        let b = selectionEndIndex ?? a
        let words = activeWordList
        guard !words.isEmpty else { return nil }
        let lo = max(0, min(a, b))
        let hi = min(words.count - 1, max(a, b))
        guard lo <= hi else { return nil }
        return lo...hi
    }

    private var activeWordList: [TranscriptWord] {
        controller.sourceWords
    }

    private var selectedSpanText: String {
        guard let range = selectedIndexRange else { return "" }
        return activeWordList[range].map(\.text).joined(separator: " ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                editorSummarySection
                beatMapSection
                unifiedWordTranscriptSection
            }
            .padding(14)
        }
    }

    // MARK: - Editor's Summary Card (matching video-review-canvas `notes`)

    private var editorSummarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Editor's Summary", systemImage: "list.bullet.rectangle.portrait")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if controller.editorSummaryNotes.isEmpty {
                Text("Initialize a project or apply an edit to see cut counts, runtime delta, and items needing approval.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            } else {
                VStack(spacing: 6) {
                    ForEach(controller.editorSummaryNotes) { note in
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(toneColor(note.tone))
                                .frame(width: 3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(note.headline)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                Text(note.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(9)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(toneColor(note.tone).opacity(0.08))
                        )
                    }
                }
            }
        }
    }

    // MARK: - Clickable Beat Map (`storyboard.json` + Declarative Overlays)

    private var beatMapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Beat Map", systemImage: "rectangle.3.group")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(controller.storyboardBeats.count) beat\(controller.storyboardBeats.count == 1 ? "" : "s")")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if controller.storyboardBeats.isEmpty {
                Text("No storyboard beats yet. Select words below to add a callout, zoom, or title card — or run a Skill Edit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            } else {
                VStack(spacing: 6) {
                    ForEach(controller.storyboardBeats) { beat in
                        let isActive = model.playhead >= beat.start && model.playhead <= (beat.end ?? (beat.start + 2.0))
                        Button {
                            model.seek(to: beat.start, pause: true)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(toneColor(beat.tone))
                                    .frame(width: 3)

                                Text(HyperFramesFrameMarker.formatTimecode(beat.start))
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .foregroundStyle(toneColor(beat.tone))
                                    .frame(width: 44, alignment: .leading)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(beat.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(beat.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isActive ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isActive ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Unified Interactive Word Transcript (Replaces Duplicate Captions + Legacy Sliders)

    private var unifiedWordTranscriptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Interactive Word Transcript", systemImage: "text.word.spacing")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(activeWordList.isEmpty ? "Transcribe" : "Re-Transcribe") {
                    controller.transcribeForStudio()
                    if model.captions.isEmpty {
                        model.transcribe()
                    }
                }
                .controlSize(.mini)
                .disabled(controller.jobState.isRunning || model.duration <= 0)

                if !model.captions.isEmpty || !activeWordList.isEmpty {
                    Button("SRT") {
                        if !activeWordList.isEmpty {
                            controller.exportRemappedSubtitles(format: "srt")
                        } else {
                            model.exportCaptions()
                        }
                    }
                    .controlSize(.mini)
                    .help("Export remapped SRT subtitles")
                }
            }

            if activeWordList.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No word-level transcript yet.")
                        .font(.caption.weight(.medium))
                    Text("Click Transcribe to unlock click-to-seek, text-based EDL cutting, and word-anchored callouts, zooms & cards.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            } else {
                Text("Click any word to seek. Drag across words (or Shift-click) to select a span to cut (cumulative EDL) or attach a card/callout/zoom.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if let range = selectedIndexRange {
                    selectionActionBar(range: range)
                }

                // Flow-wrapped interactive word chips with click-to-seek + drag-select + Shift-click
                WordTranscriptFlowView(
                    words: activeWordList,
                    playhead: model.playhead,
                    selectedRange: selectedIndexRange,
                    edlCuts: controller.edl?.cuts ?? [],
                    onTapWord: { index, isShiftPressed in
                        let word = activeWordList[index]
                        model.seek(to: word.start, pause: true)
                        if isShiftPressed, selectionAnchorIndex != nil {
                            selectionEndIndex = index
                        } else {
                            selectionAnchorIndex = index
                            selectionEndIndex = index
                        }
                    },
                    onDragSelect: { anchorIdx, currentIdx in
                        selectionAnchorIndex = anchorIdx
                        selectionEndIndex = currentIdx
                        if anchorIdx >= 0, anchorIdx < activeWordList.count {
                            model.seek(to: activeWordList[anchorIdx].start, pause: true)
                        }
                    }
                )
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
                )
            }

            // Inline caption cue correction (compact disclosure)
            if !model.captions.isEmpty {
                DisclosureGroup("Edit Captions Inline (\(model.captions.count) cues)", isExpanded: $showInlineCaptionEditor) {
                    VStack(spacing: 6) {
                        ForEach($model.captions) { $cue in
                            HStack(spacing: 6) {
                                Button(HyperFramesFrameMarker.formatTimecode(cue.start)) {
                                    model.seek(to: cue.start, pause: false)
                                    model.player.play()
                                }
                                .buttonStyle(.borderless)
                                .font(.caption2.monospacedDigit())
                                .frame(width: 48, alignment: .leading)

                                TextField("Caption text", text: $cue.text)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                    .onChange(of: cue.text) { _, _ in
                                        model.saveCaptions()
                                    }
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.caption)
            }
        }
    }

    private func selectionActionBar(range: ClosedRange<Int>) -> some View {
        let startSec = activeWordList[range.lowerBound].start
        let endSec = activeWordList[range.upperBound].end
        let count = range.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Selected \(count) word\(count == 1 ? "" : "s") (\(HyperFramesFrameMarker.formatTimecode(startSec))–\(HyperFramesFrameMarker.formatTimecode(endSec)))")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Button("Clear") {
                    selectionAnchorIndex = nil
                    selectionEndIndex = nil
                }
                .controlSize(.mini)
            }

            HStack(spacing: 6) {
                Button(role: .destructive) {
                    let indices = Array(range)
                    Task {
                        let ok = await controller.cutTranscriptWordIndices(indices)
                        if ok {
                            selectionAnchorIndex = nil
                            selectionEndIndex = nil
                        }
                    }
                } label: {
                    Label("Cut Selection", systemImage: "scissors")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.red)

                Button {
                    let label = overlayTextInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    controller.addOverlayForWordSpan(kind: "callout", start: startSec, end: endSec, text: label.isEmpty ? selectedSpanText : label)
                    overlayTextInput = ""
                } label: {
                    Label("Callout", systemImage: "tag")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                Button {
                    controller.addOverlayForWordSpan(kind: "zoom", start: startSec, end: endSec, text: "1.35× Zoom")
                } label: {
                    Label("Zoom", systemImage: "plus.magnifyingglass")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                Button {
                    let label = overlayTextInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    controller.addOverlayForWordSpan(kind: "card", start: startSec, end: endSec, text: label.isEmpty ? selectedSpanText : label)
                    overlayTextInput = ""
                } label: {
                    Label("Card", systemImage: "rectangle.on.rectangle")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            TextField("Optional custom callout / card headline (defaults to selected words)…", text: $overlayTextInput)
                .textFieldStyle(.roundedBorder)
                .font(.caption2)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(0.09))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1))
        )
    }

    private func toneColor(_ tone: StudioTone) -> Color {
        switch tone {
        case .green: return .green
        case .amber: return .orange
        case .red: return .red
        case .mute: return .secondary
        case .accent: return .accentColor
        }
    }
}

// MARK: - Wrapping Word Transcript Flow Layout (Click-to-Seek + Drag-Select + Shift-Click)

public enum WordTranscriptHitTester {
    public static func wordIndex(at point: CGPoint, frames: [Int: CGRect]) -> Int? {
        if let exact = frames.first(where: { $0.value.insetBy(dx: -3, dy: -3).contains(point) }) {
            return exact.key
        }
        // Fallback: closest word on the same line, or globally closest center
        var bestIdx: Int?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (idx, rect) in frames {
            let dx = max(0, max(rect.minX - point.x, point.x - rect.maxX))
            let dy = max(0, max(rect.minY - point.y, point.y - rect.maxY))
            // Weight vertical distance heavier so dragging stays on the intended line
            let dist = dx + dy * 4.0
            if dist < bestDist {
                bestDist = dist
                bestIdx = idx
            }
        }
        return bestIdx
    }
}

private struct WordChipFramesPreferenceKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct WordTranscriptFlowView: View {
    let words: [TranscriptWord]
    let playhead: Double
    let selectedRange: ClosedRange<Int>?
    let edlCuts: [CatchEDLCut]
    let onTapWord: (Int, Bool) -> Void
    let onDragSelect: (Int, Int) -> Void

    @State private var wordFrames: [Int: CGRect] = [:]
    @State private var dragStartIndex: Int?

    var body: some View {
        FlowWrapLayout(horizontalSpacing: 4, verticalSpacing: 5) {
            ForEach(Array(words.enumerated()), id: \.offset) { idx, word in
                let isCurrent = playhead >= word.start && playhead <= word.end
                let isSelected = selectedRange?.contains(idx) ?? false
                let isCut = edlCuts.contains { word.start >= $0.start - 0.02 && word.end <= $0.end + 0.02 }

                Button {
                    let shift = NSEvent.modifierFlags.contains(.shift)
                    onTapWord(idx, shift)
                } label: {
                    Text(word.text)
                        .font(.caption.weight(isCurrent ? .bold : .regular))
                        .strikethrough(isCut, color: .red)
                        .foregroundStyle(isCut ? .secondary : (isCurrent ? Color.white : Color.primary))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(wordBackground(isCurrent: isCurrent, isSelected: isSelected, isCut: isCut))
                        )
                }
                .buttonStyle(.plain)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: WordChipFramesPreferenceKey.self,
                            value: [idx: proxy.frame(in: .named("wordTranscriptFlow"))]
                        )
                    }
                )
                .help("\(HyperFramesFrameMarker.formatTimecode(word.start)) – \(HyperFramesFrameMarker.formatTimecode(word.end)) (Drag or Shift-click to select range)")
            }
        }
        .coordinateSpace(name: "wordTranscriptFlow")
        .onPreferenceChange(WordChipFramesPreferenceKey.self) { frames in
            wordFrames = frames
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("wordTranscriptFlow"))
                .onChanged { value in
                    if dragStartIndex == nil {
                        dragStartIndex = WordTranscriptHitTester.wordIndex(at: value.startLocation, frames: wordFrames)
                    }
                    if let anchor = dragStartIndex,
                       let current = WordTranscriptHitTester.wordIndex(at: value.location, frames: wordFrames) {
                        onDragSelect(anchor, current)
                    }
                }
                .onEnded { _ in
                    dragStartIndex = nil
                }
        )
    }

    private func wordBackground(isCurrent: Bool, isSelected: Bool, isCut: Bool) -> Color {
        if isCurrent { return Color.accentColor }
        if isSelected { return Color.accentColor.opacity(0.24) }
        if isCut { return Color.red.opacity(0.10) }
        return Color.primary.opacity(0.04)
    }
}

private struct FlowWrapLayout: Layout {
    var horizontalSpacing: CGFloat = 4
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 360
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}
