import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit

// MARK: - Brand Folder Auto-Import Models

public struct BrandDetectedFont: Codable, Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let path: String
    public let fileName: String
    public let familyName: String
    public let weightHint: String

    public init(path: String, fileName: String, familyName: String, weightHint: String) {
        self.path = path
        self.fileName = fileName
        self.familyName = familyName
        self.weightHint = weightHint
    }
}

public struct BrandDetectedAsset: Codable, Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let path: String
    public let fileName: String
    public let category: String
    public let score: Int
    public let durationSeconds: Double?
    public let width: Int?
    public let height: Int?

    public init(
        path: String,
        fileName: String,
        category: String,
        score: Int,
        durationSeconds: Double? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.path = path
        self.fileName = fileName
        self.category = category
        self.score = score
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
    }
}

public struct BrandFolderScanResult: Codable, Equatable, Sendable {
    public let folderPath: String
    public let suggestedName: String
    public let fonts: [BrandDetectedFont]
    public let logoCandidates: [BrandDetectedAsset]
    public let introCandidates: [BrandDetectedAsset]
    public let outroCandidates: [BrandDetectedAsset]
    public let musicBedCandidates: [BrandDetectedAsset]
    public let sfxFiles: [BrandDetectedAsset]
    public let sfxLibraryDir: String?
    public let extractedHexColors: [String]
    public let brandGuideFiles: [String]
    public let summaryNotes: [String]
    public let suggestedKit: BrandKit

    public func jsonDictionary() -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }
}

// MARK: - Local Brand Folder Scanner & Kit Builder

public enum BrandFolderImporter {
    private static let fontExtensions: Set<String> = ["ttf", "otf", "woff", "woff2"]
    private static let imageExtensions: Set<String> = ["svg", "png", "webp", "jpg", "jpeg"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm"]
    private static let audioExtensions: Set<String> = ["wav", "mp3", "m4a", "aiff", "aif", "aac"]
    private static let textGuideExtensions: Set<String> = ["md", "txt", "css", "json", "html", "svg"]
    private static let ignoredDirectories: Set<String> = [".git", "node_modules", "__MACOSX", ".Spotlight-V100", ".Trashes"]

    /// Scans a local folder of brand assets (fonts, logos, brand guide PDFs/docs, intro/outro stings,
    /// music beds, and SFX) completely offline and builds a ready-to-review `BrandKit`.
    public static func scanFolder(
        at folderURL: URL,
        preferredName: String? = nil,
        preferredSlug: String? = nil
    ) throws -> BrandFolderScanResult {
        let validatedDir = try ExternalMediaImporter.validateSafeFileURL(folderURL.path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: validatedDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw BrandKitError.notFound("Brand folder does not exist or is not a directory: \(validatedDir.lastPathComponent)")
        }

        let files = collectFiles(in: validatedDir, maxDepth: 5, maxFiles: 400)
        let folderDisplayName = preferredName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            ?? cleanBrandName(fromFolderName: validatedDir.lastPathComponent)

        var fonts: [BrandDetectedFont] = []
        var logos: [BrandDetectedAsset] = []
        var intros: [BrandDetectedAsset] = []
        var outros: [BrandDetectedAsset] = []
        var musicBeds: [BrandDetectedAsset] = []
        var sfxFiles: [BrandDetectedAsset] = []
        var guideFiles: [String] = []
        var hexCounts: [String: Int] = [:]

        for fileURL in files {
            let ext = fileURL.pathExtension.lowercased()
            let relLower = relativeLowerPath(of: fileURL, under: validatedDir)
            let stemLower = fileURL.deletingPathExtension().lastPathComponent.lowercased()

            // 1. Fonts
            if fontExtensions.contains(ext) {
                let family = extractFontFamilyName(from: fileURL)
                let weight = inferWeightHint(from: stemLower)
                fonts.append(BrandDetectedFont(
                    path: fileURL.path,
                    fileName: fileURL.lastPathComponent,
                    familyName: family,
                    weightHint: weight
                ))
                continue
            }

            // 2. Text & PDF Brand Guides (extract #HEX colors)
            if textGuideExtensions.contains(ext) {
                if ext != "svg" {
                    guideFiles.append(fileURL.path)
                }
                if let size = fileSize(at: fileURL), size <= 512_000,
                   let content = try? String(contentsOf: fileURL, encoding: .utf8) {
                    let boost = (stemLower.contains("brand") || stemLower.contains("color") || stemLower.contains("palette") || stemLower.contains("style")) ? 3 : 1
                    for hex in extractHexCodes(from: content) {
                        hexCounts[hex, default: 0] += boost
                    }
                }
            } else if ext == "pdf" {
                guideFiles.append(fileURL.path)
                if let size = fileSize(at: fileURL), size <= 15_000_000,
                   let pdf = PDFDocument(url: fileURL),
                   let fullText = pdf.string {
                    for hex in extractHexCodes(from: fullText) {
                        hexCounts[hex, default: 0] += 3
                    }
                }
            }

            // 3. Logos / Brand Marks
            if imageExtensions.contains(ext) {
                let score = scoreLogoCandidate(relLower: relLower, stemLower: stemLower, ext: ext)
                if score > 0 {
                    let dims = probeImageDimensions(at: fileURL)
                    logos.append(BrandDetectedAsset(
                        path: fileURL.path,
                        fileName: fileURL.lastPathComponent,
                        category: "logo",
                        score: score,
                        width: dims?.width,
                        height: dims?.height
                    ))
                }
                continue
            }

            // 4. Video Stings / Intros / Outros
            if videoExtensions.contains(ext) {
                let isOutroName = containsAny(relLower, ["outro", "endcard", "end_card", "end-card", "closer", "ending", "subscribe"])
                let isIntroName = containsAny(relLower, ["intro", "opener", "opening", "sting", "bumper", "ident", "logo_anim", "logo-anim"])
                let size = fileSize(at: fileURL) ?? 0
                if isOutroName || isIntroName || size <= 120_000_000 {
                    let dur = probeDurationSeconds(at: fileURL)
                    if let dur, dur >= 0.25, dur <= 25.0 {
                        if isOutroName {
                            outros.append(BrandDetectedAsset(
                                path: fileURL.path,
                                fileName: fileURL.lastPathComponent,
                                category: "outro",
                                score: 90,
                                durationSeconds: dur
                            ))
                        } else if isIntroName {
                            intros.append(BrandDetectedAsset(
                                path: fileURL.path,
                                fileName: fileURL.lastPathComponent,
                                category: "intro",
                                score: 90,
                                durationSeconds: dur
                            ))
                        } else if dur <= 10.0 {
                            // Unlabeled short video sting — offer in intro list with lower confidence
                            intros.append(BrandDetectedAsset(
                                path: fileURL.path,
                                fileName: fileURL.lastPathComponent,
                                category: "intro",
                                score: 40,
                                durationSeconds: dur
                            ))
                        }
                    }
                }
                continue
            }

            // 5. Audio Music Beds & SFX
            if audioExtensions.contains(ext) {
                let dur = probeDurationSeconds(at: fileURL)
                let isSfxName = containsAny(relLower, [
                    "sfx", "sound effect", "sound_effect", "sound-effect", "/sounds/",
                    "whoosh", "pop", "riser", "click", "chime", "ding", "swipe", "hit", "impact", "swoosh", "transition", "stinger"
                ])
                let isMusicName = containsAny(relLower, [
                    "music", "bed", "theme", "bgm", "soundtrack", "loop", "beat", "backing", "instrumental", "track"
                ])

                if isSfxName || (!isMusicName && (dur ?? 0) > 0 && (dur ?? 0) < 12.0) {
                    sfxFiles.append(BrandDetectedAsset(
                        path: fileURL.path,
                        fileName: fileURL.lastPathComponent,
                        category: "sfx",
                        score: isSfxName ? 90 : 60,
                        durationSeconds: dur
                    ))
                } else if isMusicName || (dur ?? 0) >= 12.0 {
                    musicBeds.append(BrandDetectedAsset(
                        path: fileURL.path,
                        fileName: fileURL.lastPathComponent,
                        category: "music_bed",
                        score: isMusicName ? 90 : 60,
                        durationSeconds: dur
                    ))
                }
            }
        }

        // Sort candidates deterministically by score then name
        logos.sort { $0.score != $1.score ? $0.score > $1.score : $0.fileName < $1.fileName }
        intros.sort { $0.score != $1.score ? $0.score > $1.score : $0.fileName < $1.fileName }
        outros.sort { $0.score != $1.score ? $0.score > $1.score : $0.fileName < $1.fileName }
        musicBeds.sort { $0.score != $1.score ? $0.score > $1.score : $0.fileName < $1.fileName }
        sfxFiles.sort { $0.fileName < $1.fileName }
        fonts.sort { $0.fileName < $1.fileName }

        // Extract dominant pixel colors from top raster logo candidates to enrich palette
        for candidate in logos.prefix(3) {
            let ext = URL(fileURLWithPath: candidate.path).pathExtension.lowercased()
            if ext == "png" || ext == "jpg" || ext == "jpeg" || ext == "webp" {
                for hex in extractDominantImageHexColors(at: URL(fileURLWithPath: candidate.path), limit: 4) {
                    hexCounts[hex, default: 0] += 2
                }
            }
        }

        let rankedColors = rankExtractedPalette(from: hexCounts)
        let palette = chooseBrandPalette(from: rankedColors)

        // Choose primary font family
        let primaryFontFamily = choosePrimaryFontFamily(from: fonts)
        let cssFontStack = primaryFontFamily.map { "'\($0)', Inter, -apple-system, BlinkMacSystemFont, sans-serif" }
            ?? "Inter, -apple-system, BlinkMacSystemFont, sans-serif"

        // Resolve SFX directory
        let sfxDir = resolveSFXDirectory(from: sfxFiles, rootDir: validatedDir)

        var summaryNotes: [String] = []
        if let fam = primaryFontFamily {
            summaryNotes.append("Detected font '\(fam)' (\(fonts.count) font file(s), auto-loaded via @font-face).")
        } else {
            summaryNotes.append("No custom font files found — using system Inter fallback.")
        }
        if let topLogo = logos.first {
            summaryNotes.append("Detected primary logo: \(topLogo.fileName) (\(logos.count) candidate(s)).")
        }
        if !rankedColors.isEmpty {
            summaryNotes.append("Extracted \(rankedColors.count) brand color(s) (Primary \(palette.primary), Accent \(palette.accent)).")
        }
        if let topIntro = intros.first {
            summaryNotes.append("Detected intro sting: \(topIntro.fileName).")
        }
        if let topOutro = outros.first {
            summaryNotes.append("Detected outro sting: \(topOutro.fileName).")
        }
        if let topMusic = musicBeds.first {
            summaryNotes.append("Detected music bed: \(topMusic.fileName) (ducked -18 dB under speech).")
        }
        if !sfxFiles.isEmpty {
            summaryNotes.append("Detected \(sfxFiles.count) SFX audio file(s).")
        }

        let resolvedSlug = BrandKit.slugify(preferredSlug?.nilIfBlank ?? folderDisplayName)
        let suggestedKit = BrandKit(
            id: resolvedSlug,
            slug: resolvedSlug,
            name: folderDisplayName,
            primaryColor: palette.primary,
            secondaryColor: palette.secondary,
            accentColor: palette.accent,
            textColor: "#F8FAFC",
            background: CatchBackgroundStyle(
                type: "gradient",
                value: palette.secondary,
                gradient: [palette.secondary, palette.gradientEnd]
            ),
            fontFamily: cssFontStack,
            captionConfig: CatchCaptionConfig(
                enabled: true,
                style: "karaoke",
                position: "bottom",
                fontFamily: cssFontStack,
                fontSize: 54,
                highlightColor: palette.accent,
                maxWordsPerLine: 4
            ),
            hookHeadlineFontSize: 60,
            defaultAspectRatio: "9:16",
            cropMode: "zoom_to_speaker",
            padding: 0,
            cornerRadius: 24,
            shadow: true,
            safeZones: BrandSafeZone.defaults,
            sourceFolderPath: validatedDir.path,
            fontFilePaths: fonts.map(\.path),
            logoPath: logos.first?.path,
            logoPosition: "top_right",
            introPath: intros.first?.path,
            outroPath: outros.first?.path,
            musicBedPath: musicBeds.first?.path,
            musicGainDB: -18.0,
            sfxLibraryDir: sfxDir,
            datedRules: [
                BrandKitRule(
                    date: BrandKitRule.todayISOString(),
                    rule: "Auto-imported from brand asset folder '\(validatedDir.lastPathComponent)' (\(logos.count) logo(s), \(fonts.count) font(s), \(musicBeds.count) music bed(s), \(sfxFiles.count) SFX).",
                    source: "folder_import"
                )
            ]
        )

        return BrandFolderScanResult(
            folderPath: validatedDir.path,
            suggestedName: folderDisplayName,
            fonts: fonts,
            logoCandidates: logos,
            introCandidates: intros,
            outroCandidates: outros,
            musicBedCandidates: musicBeds,
            sfxFiles: sfxFiles,
            sfxLibraryDir: sfxDir,
            extractedHexColors: rankedColors,
            brandGuideFiles: guideFiles,
            summaryNotes: summaryNotes,
            suggestedKit: suggestedKit
        )
    }

    // MARK: - Font Metadata Extraction (CoreText)

    public static func extractFontFamilyName(from url: URL) -> String {
        if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
           let first = descriptors.first,
           let family = CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String,
           !family.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return family.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Fallback: strip common weight/style suffixes from filename
        var stem = url.deletingPathExtension().lastPathComponent
        let suffixes = [
            "-Regular", "-Bold", "-SemiBold", "-ExtraBold", "-Medium", "-Light", "-Thin", "-Black", "-Italic", "-BoldItalic",
            "_Regular", "_Bold", "_SemiBold", "_Medium", "_Light", "_Italic",
            " Regular", " Bold", " SemiBold", " Medium", " Light", " Italic"
        ]
        for suffix in suffixes {
            if stem.lowercased().hasSuffix(suffix.lowercased()) {
                stem = String(stem.dropLast(suffix.count))
                break
            }
        }
        return stem.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func choosePrimaryFontFamily(from fonts: [BrandDetectedFont]) -> String? {
        guard !fonts.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for f in fonts {
            counts[f.familyName, default: 0] += 1
        }
        return counts.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }?.key
    }

    private static func inferWeightHint(from stemLower: String) -> String {
        if stemLower.contains("black") || stemLower.contains("heavy") { return "900" }
        if stemLower.contains("extrabold") || stemLower.contains("ultrabold") { return "800" }
        if stemLower.contains("semibold") || stemLower.contains("demibold") { return "600" }
        if stemLower.contains("bold") { return "700" }
        if stemLower.contains("medium") { return "500" }
        if stemLower.contains("light") { return "300" }
        return "400"
    }

    // MARK: - Color Extraction (Hex Scanner + Dominant Raster Logo Colors)

    public static func extractHexCodes(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9])#([0-9A-Fa-f]{6})(?![0-9A-Fa-f])"#) else {
            return []
        }
        let ns = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: ns).compactMap { match in
            guard let r = Range(match.range(at: 1), in: text) else { return nil }
            return "#" + text[r].uppercased()
        }
    }

    public static func extractDominantImageHexColors(at url: URL, limit: Int = 4) -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return []
        }
        let side = 32
        let bytesPerRow = side * 4
        var pixels = [UInt8](repeating: 0, count: side * bytesPerRow)
        guard let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return []
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        // Quantize into 16-step RGB buckets to cluster similar tones cleanly
        var buckets: [Int: (rSum: Int, gSum: Int, bSum: Int, count: Int)] = [:]
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = pixels[i + 3]
            guard alpha >= 160 else { continue }
            let r = Int(pixels[i])
            let g = Int(pixels[i + 1])
            let b = Int(pixels[i + 2])
            // Skip near-pure white & near-pure black for logo foreground/background noise
            if (r > 242 && g > 242 && b > 242) || (r < 12 && g < 12 && b < 12) { continue }
            let key = ((r / 24) << 10) | ((g / 24) << 5) | (b / 24)
            var entry = buckets[key] ?? (0, 0, 0, 0)
            entry.rSum += r
            entry.gSum += g
            entry.bSum += b
            entry.count += 1
            buckets[key] = entry
        }

        let sorted = buckets.values.sorted { $0.count > $1.count }
        var hexes: [String] = []
        for b in sorted.prefix(limit * 2) {
            let r = b.rSum / max(1, b.count)
            let g = b.gSum / max(1, b.count)
            let bl = b.bSum / max(1, b.count)
            let hex = String(format: "#%02X%02X%02X", r, g, bl)
            if !hexes.contains(hex) {
                hexes.append(hex)
            }
            if hexes.count >= limit { break }
        }
        return hexes
    }

    private static func rankExtractedPalette(from counts: [String: Int]) -> [String] {
        let sorted = counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        var unique: [String] = []
        for (hex, _) in sorted {
            if hex == "#000000" || hex == "#FFFFFF" { continue }
            if !unique.contains(where: { colorDistance($0, hex) < 28.0 }) {
                unique.append(hex)
            }
            if unique.count >= 10 { break }
        }
        return unique
    }

    private static func chooseBrandPalette(from colors: [String]) -> (primary: String, secondary: String, accent: String, gradientEnd: String) {
        let defaultPrimary = "#0D44E8"
        let defaultSecondary = "#0B1020"
        let defaultAccent = "#FACC15"
        guard !colors.isEmpty else {
            return (defaultPrimary, defaultSecondary, defaultAccent, "#172554")
        }

        // Separate vibrant/brand colors from dark neutral background colors
        let vibrant = colors.filter { saturation(of: $0) >= 0.22 && luminance(of: $0) >= 0.08 && luminance(of: $0) <= 0.88 }
        let darks = colors.filter { luminance(of: $0) < 0.22 }

        let primary = vibrant.first ?? colors.first ?? defaultPrimary
        let accent = vibrant.dropFirst().first(where: { colorDistance($0, primary) >= 65.0 })
            ?? colors.first(where: { $0 != primary && luminance(of: $0) >= 0.35 && colorDistance($0, primary) >= 55.0 })
            ?? defaultAccent
        let secondary = darks.first(where: { $0 != primary }) ?? defaultSecondary
        let gradientEnd = darken(primary, factor: 0.42)
        return (primary, secondary, accent, gradientEnd)
    }

    // MARK: - Classification & File Helpers

    private static func scoreLogoCandidate(relLower: String, stemLower: String, ext: String) -> Int {
        var score = 0
        if containsAny(relLower, ["logo", "wordmark", "logotype"]) { score += 45 }
        else if containsAny(relLower, ["mark", "brand", "icon", "emblem", "badge", "monogram"]) { score += 28 }
        if containsAny(stemLower, ["white", "light", "transparent", "alpha", "invert", "dark-bg", "dark_bg"]) { score += 12 }
        if ext == "svg" || ext == "png" { score += 10 }
        if containsAny(relLower, ["screenshot", "thumbnail", "wallpaper", "photo", "headshot", "portrait", "mockup", "preview"]) {
            score -= 40
        }
        return score
    }

    private static func resolveSFXDirectory(from sfxFiles: [BrandDetectedAsset], rootDir: URL) -> String? {
        guard !sfxFiles.isEmpty else { return nil }
        // Prefer an explicit subfolder containing "sfx" or "sound"
        for file in sfxFiles {
            let parent = URL(fileURLWithPath: file.path).deletingLastPathComponent()
            let name = parent.lastPathComponent.lowercased()
            if name.contains("sfx") || name.contains("sound") || name.contains("fx") {
                return parent.path
            }
        }
        return URL(fileURLWithPath: sfxFiles[0].path).deletingLastPathComponent().path
    }

    private static func collectFiles(in root: URL, maxDepth: Int, maxFiles: Int) -> [URL] {
        var collected: [URL] = []
        let fm = FileManager.default
        let rootComps = root.standardizedFileURL.pathComponents.count

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        for case let url as URL in enumerator {
            let std = url.standardizedFileURL
            let depth = std.pathComponents.count - rootComps
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            let name = std.lastPathComponent
            if ignoredDirectories.contains(name) || name.hasSuffix(".catch-edit") {
                enumerator.skipDescendants()
                continue
            }
            if let values = try? std.resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true {
                collected.append(std)
                if collected.count >= maxFiles { break }
            }
        }
        return collected
    }

    private static func probeDurationSeconds(at url: URL) -> Double? {
        let asset = AVURLAsset(url: url)
        let sec = CMTimeGetSeconds(asset.duration)
        return (sec.isFinite && sec > 0) ? ((sec * 100).rounded() / 100) : nil
    }

    private static func probeImageDimensions(at url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return nil
        }
        return (w, h)
    }

    private static func fileSize(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    private static func relativeLowerPath(of fileURL: URL, under root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        if filePath.hasPrefix(rootPath) {
            return String(filePath.dropFirst(rootPath.count)).lowercased()
        }
        return fileURL.lastPathComponent.lowercased()
    }

    private static func containsAny(_ haystack: String, _ needles: [String]) -> Bool {
        needles.contains { haystack.contains($0) }
    }

    private static func cleanBrandName(fromFolderName folderName: String) -> String {
        var cleaned = folderName
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for noise in [" brand kit", " brand assets", " branding", " assets", " kit"] {
            if cleaned.lowercased().hasSuffix(noise), cleaned.count > noise.count + 2 {
                cleaned = String(cleaned.dropLast(noise.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return cleaned.isEmpty ? "Custom Brand" : cleaned
    }

    // MARK: - Color Math Helpers

    private static func rgbComponents(of hex: String) -> (r: Double, g: Double, b: Double) {
        let stripped = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard stripped.count == 6, let val = UInt32(stripped, radix: 16) else { return (0, 0, 0) }
        return (
            Double((val >> 16) & 0xFF),
            Double((val >> 8) & 0xFF),
            Double(val & 0xFF)
        )
    }

    private static func luminance(of hex: String) -> Double {
        let c = rgbComponents(of: hex)
        return (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) / 255.0
    }

    private static func saturation(of hex: String) -> Double {
        let c = rgbComponents(of: hex)
        let r = c.r / 255.0, g = c.g / 255.0, b = c.b / 255.0
        let hi = max(r, max(g, b))
        let lo = min(r, min(g, b))
        guard hi > 0.001 else { return 0 }
        return (hi - lo) / hi
    }

    private static func colorDistance(_ a: String, _ b: String) -> Double {
        let ca = rgbComponents(of: a)
        let cb = rgbComponents(of: b)
        let dr = ca.r - cb.r, dg = ca.g - cb.g, db = ca.b - cb.b
        return sqrt(dr * dr + dg * dg + db * db)
    }

    private static func darken(_ hex: String, factor: Double) -> String {
        let c = rgbComponents(of: hex)
        let r = max(0, min(255, Int((c.r * factor).rounded())))
        let g = max(0, min(255, Int((c.g * factor).rounded())))
        let b = max(0, min(255, Int((c.b * factor).rounded())))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

private extension String {
    var nilIfBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
