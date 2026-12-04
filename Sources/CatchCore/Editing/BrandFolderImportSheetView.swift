import AppKit
import SwiftUI

public struct BrandFolderImportSheetView: View {
    public let scan: BrandFolderScanResult
    public let brandKitStore: BrandKitStore
    public let onSaved: (BrandKit) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var brandName: String
    @State private var primaryHex: String
    @State private var accentHex: String
    @State private var secondaryHex: String
    @State private var cropMode: String
    @State private var selectedLogoPath: String
    @State private var logoPosition: String
    @State private var selectedIntroPath: String
    @State private var selectedOutroPath: String
    @State private var selectedMusicPath: String
    @State private var musicGainDB: Double
    @State private var errorMessage: String?

    public init(
        scan: BrandFolderScanResult,
        brandKitStore: BrandKitStore = .shared,
        onSaved: @escaping (BrandKit) -> Void
    ) {
        self.scan = scan
        self.brandKitStore = brandKitStore
        self.onSaved = onSaved

        let kit = scan.suggestedKit
        _brandName = State(initialValue: kit.name)
        _primaryHex = State(initialValue: kit.primaryColor)
        _accentHex = State(initialValue: kit.accentColor)
        _secondaryHex = State(initialValue: kit.secondaryColor)
        _cropMode = State(initialValue: kit.cropMode)
        _selectedLogoPath = State(initialValue: kit.logoPath ?? "")
        _logoPosition = State(initialValue: kit.logoPosition)
        _selectedIntroPath = State(initialValue: kit.introPath ?? "")
        _selectedOutroPath = State(initialValue: kit.outroPath ?? "")
        _selectedMusicPath = State(initialValue: kit.musicBedPath ?? "")
        _musicGainDB = State(initialValue: kit.musicGainDB)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Detected Brand Kit from Folder", systemImage: "folder.badge.gearshape")
                        .font(.title3.weight(.semibold))
                    Text(scan.folderPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // 1. Summary notes
                    VStack(alignment: .leading, spacing: 4) {
                        Text("What Catch Found Automatically")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(scan.summaryNotes, id: \.self) { note in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.caption)
                                Text(note)
                                    .font(.caption)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))

                    // 2. Identity & Colors
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Brand Name & Colors")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("Brand Name", text: $brandName)
                                .textFieldStyle(.roundedBorder)
                            TextField("Primary", text: $primaryHex)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 96)
                            TextField("Accent", text: $accentHex)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 96)
                            TextField("Background", text: $secondaryHex)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 96)
                        }
                        if !scan.extractedHexColors.isEmpty {
                            HStack(spacing: 6) {
                                Text("Extracted palette (click to assign):")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                ForEach(scan.extractedHexColors.prefix(8), id: \.self) { hex in
                                    Menu {
                                        Button("Use as Primary (\(hex))") { primaryHex = hex }
                                        Button("Use as Accent / Captions (\(hex))") { accentHex = hex }
                                        Button("Use as Secondary / Background (\(hex))") { secondaryHex = hex }
                                    } label: {
                                        HStack(spacing: 4) {
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(colorFromHex(hex))
                                                .frame(width: 14, height: 14)
                                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                                            Text(hex)
                                                .font(.caption2.monospaced())
                                        }
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.12)))
                                    }
                                    .menuStyle(.borderlessButton)
                                }
                            }
                        }
                    }

                    // 3. Logo & Fonts
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Logo Watermark (\(scan.logoCandidates.count) found)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                if !selectedLogoPath.isEmpty, let nsImg = NSImage(contentsOfFile: selectedLogoPath) {
                                    Image(nsImage: nsImg)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 44, height: 44)
                                        .padding(4)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.75)))
                                }
                                Picker("Logo", selection: $selectedLogoPath) {
                                    Text("None").tag("")
                                    ForEach(scan.logoCandidates) { item in
                                        Text(item.fileName).tag(item.path)
                                    }
                                }
                                .labelsHidden()
                                Picker("Corner", selection: $logoPosition) {
                                    Text("Top Right").tag("top_right")
                                    Text("Top Left").tag("top_left")
                                    Text("Bottom Right").tag("bottom_right")
                                    Text("Bottom Left").tag("bottom_left")
                                }
                                .labelsHidden()
                                .frame(width: 115)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Custom Fonts (\(scan.fonts.count) file(s))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(scan.suggestedKit.fontFamily)
                                .font(.caption)
                                .lineLimit(2)
                            if !scan.fonts.isEmpty {
                                Text("Auto-loaded via @font-face (no Font Book install needed).")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    // 4. Stings, Music Bed & SFX
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Video Stings, Music Bed & Sound Effects")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Intro Sting (\(scan.introCandidates.count))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Picker("Intro", selection: $selectedIntroPath) {
                                    Text("None").tag("")
                                    ForEach(scan.introCandidates) { item in
                                        Text(assetLabel(item)).tag(item.path)
                                    }
                                }
                                .labelsHidden()
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Outro Sting (\(scan.outroCandidates.count))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Picker("Outro", selection: $selectedOutroPath) {
                                    Text("None").tag("")
                                    ForEach(scan.outroCandidates) { item in
                                        Text(assetLabel(item)).tag(item.path)
                                    }
                                }
                                .labelsHidden()
                            }
                        }

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Music Bed (\(scan.musicBedCandidates.count))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Picker("Music Bed", selection: $selectedMusicPath) {
                                    Text("Off (voice only)").tag("")
                                    ForEach(scan.musicBedCandidates) { item in
                                        Text(assetLabel(item)).tag(item.path)
                                    }
                                }
                                .labelsHidden()
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Music Ducking: \(Int(musicGainDB)) dB")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Slider(value: $musicGainDB, in: -30 ... -8, step: 1)
                                    .frame(width: 140)
                                    .disabled(selectedMusicPath.isEmpty)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("SFX Folder")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(scan.sfxFiles.isEmpty ? "None detected" : "\(scan.sfxFiles.count) SFX file(s)")
                                    .font(.caption)
                            }
                        }
                    }

                    // 5. Default 9:16 Framing
                    HStack(spacing: 12) {
                        Text("Default 9:16 Framing")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Picker("Crop Mode", selection: $cropMode) {
                            Text("Zoom to Speaker").tag("zoom_to_speaker")
                            Text("Blur-Pad").tag("blur_pad")
                            Text("Center Fill").tag("center_fill")
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 320)
                    }
                }
                .padding(.vertical, 2)
            }

            if let err = errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Save Brand Kit & Open Preview") {
                    saveAndOpenPreview()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(minWidth: 720, minHeight: 540)
    }

    private func assetLabel(_ item: BrandDetectedAsset) -> String {
        if let dur = item.durationSeconds {
            return "\(item.fileName) (\(String(format: "%.1fs", dur)))"
        }
        return item.fileName
    }

    private func saveAndOpenPreview() {
        var kit = scan.suggestedKit
        let trimmed = brandName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Brand name cannot be empty."
            return
        }
        kit.name = trimmed
        kit.slug = BrandKit.slugify(trimmed)
        kit.id = kit.slug
        kit.primaryColor = primaryHex
        kit.accentColor = accentHex
        kit.secondaryColor = secondaryHex
        kit.background = CatchBackgroundStyle(type: "gradient", value: secondaryHex, gradient: [secondaryHex, primaryHex])
        kit.captionConfig.highlightColor = accentHex
        kit.cropMode = cropMode
        kit.logoPath = selectedLogoPath.isEmpty ? nil : selectedLogoPath
        kit.logoPosition = logoPosition
        kit.introPath = selectedIntroPath.isEmpty ? nil : selectedIntroPath
        kit.outroPath = selectedOutroPath.isEmpty ? nil : selectedOutroPath
        kit.musicBedPath = selectedMusicPath.isEmpty ? nil : selectedMusicPath
        kit.musicGainDB = musicGainDB

        do {
            let saved = try brandKitStore.saveKit(kit)
            NSWorkspace.shared.open(saved.previewHTMLURL)
            onSaved(saved.kit)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func colorFromHex(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let val = UInt32(cleaned, radix: 16) else { return .accentColor }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
