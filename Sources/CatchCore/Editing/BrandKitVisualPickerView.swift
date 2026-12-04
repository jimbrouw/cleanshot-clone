import AppKit
import SwiftUI

// MARK: - Hex Color Parsing Helper

public extension Color {
    init(catchHex hex: String, fallback: Color = .accentColor) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&int) else {
            self = fallback
            return
        }
        let r, g, b: Double
        switch cleaned.count {
        case 3:
            r = Double((int >> 8) & 0xF) / 15.0
            g = Double((int >> 4) & 0xF) / 15.0
            b = Double(int & 0xF) / 15.0
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        case 8:
            r = Double((int >> 24) & 0xFF) / 255.0
            g = Double((int >> 16) & 0xFF) / 255.0
            b = Double((int >> 8) & 0xFF) / 255.0
        default:
            self = fallback
            return
        }
        self.init(red: r, green: g, blue: b)
    }
}

public extension BrandKit {
    var primaryFontDisplayName: String {
        fontFamily
            .split(separator: ",")
            .first
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
            ?? fontFamily
    }

    var cropModeDisplayLabel: String {
        switch cropMode {
        case "zoom_to_speaker": return "Zoom to Speaker"
        case "blur_pad": return "Blur-Pad"
        case "center_fill": return "Center Fill"
        default: return cropMode
        }
    }
}

// MARK: - Visual Brand Kit Picker Card Grid / Strip

public struct BrandKitVisualPickerView: View {
    public let brandKits: [BrandKit]
    @Binding public var selectedSlug: String
    public let compact: Bool
    public let onPreviewKit: (BrandKit) -> Void
    public let onImportBrandFolder: () -> Void

    public init(
        brandKits: [BrandKit],
        selectedSlug: Binding<String>,
        compact: Bool = false,
        onPreviewKit: @escaping (BrandKit) -> Void,
        onImportBrandFolder: @escaping () -> Void
    ) {
        self.brandKits = brandKits
        self._selectedSlug = selectedSlug
        self.compact = compact
        self.onPreviewKit = onPreviewKit
        self.onImportBrandFolder = onImportBrandFolder
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Brand Kit", systemImage: "paintpalette.fill")
                    .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Import Brand Folder…", systemImage: "folder.badge.plus", action: onImportBrandFolder)
                    .controlSize(.small)
                    .help("Scan a local folder of logos, fonts, stings, music & SFX to build a Brand Kit")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(brandKits) { kit in
                        BrandKitSwatchCard(
                            kit: kit,
                            isSelected: kit.slug == selectedSlug,
                            compact: compact,
                            onSelect: { selectedSlug = kit.slug },
                            onPreview: { onPreviewKit(kit) }
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct BrandKitSwatchCard: View {
    let kit: BrandKit
    let isSelected: Bool
    let compact: Bool
    let onSelect: () -> Void
    let onPreview: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Color swatch bar
            HStack(spacing: 4) {
                swatchCircle(kit.primaryColor, label: "Primary")
                swatchCircle(kit.secondaryColor, label: "Secondary")
                swatchCircle(kit.accentColor, label: "Accent")
                swatchCircle(kit.textColor, label: "Text")
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }

            Text(kit.name)
                .font(.caption.weight(.bold))
                .lineLimit(1)

            HStack(spacing: 5) {
                Text(kit.primaryFontDisplayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(kit.cropModeDisplayLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
            }

            if !compact {
                HStack(spacing: 6) {
                    Text(kit.defaultAspectRatio)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if !kit.datedRules.isEmpty {
                        Text("· \(kit.datedRules.count) rule\(kit.datedRules.count == 1 ? "" : "s")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Preview") {
                        onPreview()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            } else if isHovered || isSelected {
                HStack {
                    Spacer()
                    Button("Preview") {
                        onPreview()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(compact ? 8 : 10)
        .frame(width: compact ? 186 : 216, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.11) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.24) : Color.primary.opacity(0.10)),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Select Brand Kit", action: onSelect)
            Button("Open One-Page Preview", action: onPreview)
        }
    }

    private func swatchCircle(_ hex: String, label: String) -> some View {
        Circle()
            .fill(Color(catchHex: hex))
            .frame(width: 14, height: 14)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75))
            .help("\(label): \(hex)")
    }
}
