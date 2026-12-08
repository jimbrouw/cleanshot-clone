import SwiftUI

// MARK: - Reusable Cut Brief Form (Pre-Filled Defaults + Save & Score / Skip)

public struct CutBriefFormView: View {
    public let suggestedBrief: CutBrief
    public let topicOptions: [String]
    public let primaryActionTitle: String
    public let showSkipButton: Bool
    public let onSave: (CutBrief) -> Void
    public let onSkip: (() -> Void)?

    @State private var platform: CutBriefPlatform
    @State private var targetClipCount: Int
    @State private var minDuration: Double
    @State private var maxDuration: Double
    @State private var tone: CutBriefTone
    @State private var mustIncludeText: String
    @State private var excludeText: String
    @State private var callToAction: String
    @State private var validationError: String?

    public init(
        suggestedBrief: CutBrief,
        topicOptions: [String] = [],
        primaryActionTitle: String = "Save & Score",
        showSkipButton: Bool = true,
        onSave: @escaping (CutBrief) -> Void,
        onSkip: (() -> Void)? = nil
    ) {
        self.suggestedBrief = suggestedBrief
        self.topicOptions = topicOptions
        self.primaryActionTitle = primaryActionTitle
        self.showSkipButton = showSkipButton
        self.onSave = onSave
        self.onSkip = onSkip

        _platform = State(initialValue: suggestedBrief.platform)
        _targetClipCount = State(initialValue: suggestedBrief.targetClipCount)
        _minDuration = State(initialValue: suggestedBrief.minDuration)
        _maxDuration = State(initialValue: suggestedBrief.maxDuration)
        _tone = State(initialValue: suggestedBrief.tone)
        _mustIncludeText = State(initialValue: suggestedBrief.mustInclude.joined(separator: ", "))
        _excludeText = State(initialValue: suggestedBrief.exclude.joined(separator: ", "))
        _callToAction = State(initialValue: suggestedBrief.callToAction ?? "")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Cut Brief", systemImage: "checklist")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Text("Defaults pre-filled · steers scoring & agent edits")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Platform")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("Platform", selection: $platform) {
                        ForEach(CutBriefPlatform.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .onChange(of: platform) { _, newPlatform in
                        let range = newPlatform.defaultDurationRange
                        minDuration = range.min
                        maxDuration = range.max
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Tone")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("Tone", selection: $tone) {
                        ForEach(CutBriefTone.allCases) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Clips: \(targetClipCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Stepper("", value: $targetClipCount, in: 1...20)
                        .labelsHidden()
                        .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Text("Duration (s):")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TextField("Min", value: $minDuration, format: .number.precision(.fractionLength(0)))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospacedDigit())
                    .frame(width: 54)
                Text("–")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TextField("Max", value: $maxDuration, format: .number.precision(.fractionLength(0)))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospacedDigit())
                    .frame(width: 54)
                Spacer()
                TextField("Optional CTA…", text: $callToAction)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .frame(maxWidth: 200)
            }

            VStack(alignment: .leading, spacing: 4) {
                TextField("Must include (comma-separated topics/phrases)…", text: $mustIncludeText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)

                if !topicOptions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(topicOptions, id: \.self) { topic in
                                let active = parsedTerms(from: mustIncludeText).contains { $0.caseInsensitiveCompare(topic) == .orderedSame }
                                Button {
                                    toggleTopic(topic)
                                } label: {
                                    Text(active ? "✓ \(topic)" : "+ \(topic)")
                                        .font(.caption2.weight(active ? .semibold : .regular))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(
                                            Capsule().fill(active ? Color.accentColor.opacity(0.20) : Color.secondary.opacity(0.12))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                TextField("Exclude (comma-separated words/topics to drop)…", text: $excludeText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }

            if let validationError {
                Text(validationError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 8) {
                Button {
                    saveBrief()
                } label: {
                    Label(primaryActionTitle, systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if showSkipButton, let onSkip {
                    Button("Skip", action: onSkip)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Spacer()
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1)
                )
        )
    }

    private func parsedTerms(from raw: String) -> [String] {
        CutBrief.normalizeTerms(raw.split(separator: ",").map(String.init))
    }

    private func toggleTopic(_ topic: String) {
        var terms = parsedTerms(from: mustIncludeText)
        if let idx = terms.firstIndex(where: { $0.caseInsensitiveCompare(topic) == .orderedSame }) {
            terms.remove(at: idx)
        } else {
            terms.append(topic)
        }
        mustIncludeText = terms.joined(separator: ", ")
    }

    private func saveBrief() {
        let candidate = CutBrief(
            platform: platform,
            targetClipCount: targetClipCount,
            minDuration: minDuration,
            maxDuration: maxDuration,
            tone: tone,
            mustInclude: parsedTerms(from: mustIncludeText),
            exclude: parsedTerms(from: excludeText),
            callToAction: callToAction
        )
        do {
            try candidate.validate()
            validationError = nil
            onSave(candidate)
        } catch {
            validationError = error.localizedDescription
        }
    }
}
