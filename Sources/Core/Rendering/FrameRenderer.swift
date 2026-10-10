import SwiftUI
import CoreImage

class FrameRenderer {
    
    static func extractAverageColor(from nsImage: NSImage) -> Color {
        guard let tiffData = nsImage.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let ciImage = CIImage(bitmapImageRep: bitmap) else {
            return Color(NSColor.darkGray)
        }
        
        let extentVector = CIVector(x: ciImage.extent.origin.x,
                                    y: ciImage.extent.origin.y,
                                    z: ciImage.extent.size.width,
                                    w: ciImage.extent.size.height)
        
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ciImage, kCIInputExtentKey: extentVector]),
              let outputImage = filter.outputImage else {
            return Color(NSColor.darkGray)
        }
        
        var bitmapArray = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: kCFNull as Any])
        context.render(outputImage, toBitmap: &bitmapArray, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        
        let r = CGFloat(bitmapArray[0]) / 255.0 * 0.5 // Darken for background
        let g = CGFloat(bitmapArray[1]) / 255.0 * 0.5
        let b = CGFloat(bitmapArray[2]) / 255.0 * 0.5
        
        return Color(red: r, green: g, blue: b)
    }
    
    static func generateFrames(meta: AlbumMetadata, coverImage: NSImage?, resolution: String = "1080p") -> [String] {
        var framePaths: [String] = []
        let bgColor = coverImage != nil ? extractAverageColor(from: coverImage!) : Color(NSColor.windowBackgroundColor)
        
        let is4K = resolution == "4K"
        let is480p = resolution == "480p"
        
        let width: CGFloat = is4K ? 3840 : (is480p ? 854 : 1920)
        let height: CGFloat = is4K ? 2160 : (is480p ? 480 : 1080)
        let scale: CGFloat = is4K ? 2.0 : (is480p ? (480.0 / 1080.0) : 1.0)
        
        for (index, _) in meta.tracks.enumerated() {
            let view = FrameView(meta: meta, coverImage: coverImage, currentTrackIndex: index, bgColor: bgColor, scale: scale, config: FrameViewConfig())
                .frame(width: width, height: height)
            
            DispatchQueue.main.sync {
                autoreleasepool {
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 1.0
                    
                    if let nsImage = renderer.nsImage,
                       let tiffData = nsImage.tiffRepresentation,
                       let bitmap = NSBitmapImageRep(data: tiffData),
                       let pngData = bitmap.representation(using: .png, properties: [:]) {
                        
                        let filename = NSTemporaryDirectory().appending("frame_\(index).png")
                        try? pngData.write(to: URL(fileURLWithPath: filename))
                        framePaths.append(filename)
                    }
                }
            }
        }
        return framePaths
    }
}

struct FrameViewConfig: Equatable {
    var layoutMode: String
    var verticalAlignment: String
    var metadataPosition: String
    var isCompilation: Bool
    var trackNumberStyle: Int
    var coverScale: Double
    var fontFamily: String
    var customFontName: String
    var titleFontSize: Double
    var subtitleFontSize: Double
    var trackFontSize: Double
    var useCustomColors: Bool
    var bgR: Double
    var bgG: Double
    var bgB: Double
    var textR: Double
    var textG: Double
    var textB: Double
    var discLabelPosition: String
    
    init(layoutMode: String, verticalAlignment: String, metadataPosition: String, isCompilation: Bool, trackNumberStyle: Int, coverScale: Double, fontFamily: String, customFontName: String, titleFontSize: Double, subtitleFontSize: Double, trackFontSize: Double, useCustomColors: Bool, bgR: Double, bgG: Double, bgB: Double, textR: Double, textG: Double, textB: Double, discLabelPosition: String) {
        self.layoutMode = layoutMode
        self.verticalAlignment = verticalAlignment
        self.metadataPosition = metadataPosition
        self.isCompilation = isCompilation
        self.trackNumberStyle = trackNumberStyle
        self.coverScale = coverScale
        self.fontFamily = fontFamily
        self.customFontName = customFontName
        self.titleFontSize = titleFontSize
        self.subtitleFontSize = subtitleFontSize
        self.trackFontSize = trackFontSize
        self.useCustomColors = useCustomColors
        self.bgR = bgR
        self.bgG = bgG
        self.bgB = bgB
        self.textR = textR
        self.textG = textG
        self.textB = textB
        self.discLabelPosition = discLabelPosition
    }
    
    init(defaults: UserDefaults = .standard) {
        layoutMode = defaults.string(forKey: "layoutMode") ?? "Left"
        verticalAlignment = defaults.string(forKey: "verticalAlignment") ?? "Center"
        metadataPosition = defaults.string(forKey: "metadataPosition") ?? "Top"
        isCompilation = defaults.bool(forKey: "isCompilation")
        trackNumberStyle = defaults.integer(forKey: "trackNumberStyle")
        coverScale = defaults.object(forKey: "coverScale") != nil ? defaults.double(forKey: "coverScale") : 1.0
        fontFamily = defaults.string(forKey: "fontFamily") ?? "Lexend"
        customFontName = defaults.string(forKey: "customFontName") ?? ""
        titleFontSize = defaults.object(forKey: "titleFontSize") != nil ? defaults.double(forKey: "titleFontSize") : 64.0
        subtitleFontSize = defaults.object(forKey: "subtitleFontSize") != nil ? defaults.double(forKey: "subtitleFontSize") : 20.0
        trackFontSize = defaults.object(forKey: "trackFontSize") != nil ? defaults.double(forKey: "trackFontSize") : 24.0
        useCustomColors = defaults.bool(forKey: "useCustomColors")
        bgR = defaults.object(forKey: "customBgColorR") != nil ? defaults.double(forKey: "customBgColorR") : 0.2
        bgG = defaults.object(forKey: "customBgColorG") != nil ? defaults.double(forKey: "customBgColorG") : 0.2
        bgB = defaults.object(forKey: "customBgColorB") != nil ? defaults.double(forKey: "customBgColorB") : 0.2
        textR = defaults.object(forKey: "customTextColorR") != nil ? defaults.double(forKey: "customTextColorR") : 1.0
        textG = defaults.object(forKey: "customTextColorG") != nil ? defaults.double(forKey: "customTextColorG") : 1.0
        textB = defaults.object(forKey: "customTextColorB") != nil ? defaults.double(forKey: "customTextColorB") : 1.0
        discLabelPosition = defaults.string(forKey: "discLabelPosition") ?? "Right of Title"
    }
}


// All measurements use a 1920×1080 design space. The renderer draws these exact
// lines, so fallback fonts, wrapping, pagination and overflow checks agree.
struct FrameTextBlock {
    struct Line {
        let text: String
        let regular: CTLine
        let bold: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let height: CGFloat
    }
    let lines: [Line]
    let width: CGFloat
    var height: CGFloat { lines.reduce(0) { $0 + $1.height } }
    var overflows: Bool { lines.contains { $0.width > width + 0.5 } }

    init(_ text: String, width: CGFloat, regular: NSFont, bold: NSFont? = nil, language: String? = nil, credits: Bool = false, weight: Double = 400) {
        self.width = max(1, width)
        let boldWeight = bold == nil ? weight : 700
        let bold = bold ?? regular
        let normalText = RenderTypography.attributed(text, font: regular, weight: weight, language: language)
        let boldText = RenderTypography.attributed(text, font: bold, weight: boldWeight, language: language)
        let availableWidth = self.width
        let source = text as NSString
        let normalTypesetter = CTTypesetterCreateWithAttributedString(normalText)
        let boldTypesetter = CTTypesetterCreateWithAttributedString(boldText)
        // Break between credited people, never preferentially inside a CV bracket.
        var creditBreaks = [Int]()
        var offset = 0
        var depth = 0
        for character in text {
            offset += String(character).utf16.count
            if character == "(" || character == "（" { depth += 1 }
            if character == ")" || character == "）" { depth = max(0, depth - 1) }
            if depth == 0 && "、,，;；".contains(character) { creditBreaks.append(offset) }
        }
        var result = [Line]()
        var start = 0
        while start < source.length {
            let normalCount = CTTypesetterSuggestLineBreak(normalTypesetter, start, Double(availableWidth))
            let boldCount = CTTypesetterSuggestLineBreak(boldTypesetter, start, Double(availableWidth))
            var count = max(1, min(normalCount, boldCount))
            count = min(count, source.length - start)
            // Never split UTF-16 surrogate pairs or a composed character.
            let boundary = start + count
            if boundary < source.length {
                let cluster = source.rangeOfComposedCharacterSequence(at: boundary)
                if cluster.location < boundary {
                    count = cluster.location > start ? cluster.location - start : NSMaxRange(cluster) - start
                }
            }
            let hardBreak = source.range(of: "\n", range: NSRange(location: start, length: count))
            if hardBreak.location != NSNotFound {
                count = NSMaxRange(hardBreak) - start
            } else if credits && start + count < source.length,
                      let preferred = creditBreaks.last(where: { $0 > start && $0 <= start + count }) {
                count = preferred - start
            }
            let value = source.substring(with: NSRange(location: start, length: count))
                .trimmingCharacters(in: .newlines)
            let normalLine = CTTypesetterCreateLine(normalTypesetter, CFRange(location: start, length: count))
            let boldLine = CTTypesetterCreateLine(boldTypesetter, CFRange(location: start, length: count))
            var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
            let w1 = CGFloat(CTLineGetTypographicBounds(normalLine, &a, &d, &l))
            var ba: CGFloat = 0, bd: CGFloat = 0, bl: CGFloat = 0
            let w2 = CGFloat(CTLineGetTypographicBounds(boldLine, &ba, &bd, &bl))
            let ascent = max(a, ba, regular.ascender, bold.ascender)
            let descent = max(d, bd, -regular.descender, -bold.descender)
            result.append(Line(text: value, regular: normalLine, bold: boldLine, width: max(w1, w2),
                               ascent: ascent, height: ceil(ascent + descent + max(l, bl, 2))))
            start += count
        }
        self.lines = result
    }
}

struct FrameTextLayout {
    struct Metadata {
        let title: FrameTextBlock
        let subtitle: FrameTextBlock
        let details: FrameTextBlock?
        var height: CGFloat { title.height + subtitle.height + (title.height > 0 && subtitle.height > 0 ? 10 : 0) + (details.map { $0.height + 8 } ?? 0) }
    }
    struct Row {
        let title: FrameTextBlock
        let artist: FrameTextBlock
        let inline: Bool
        var height: CGFloat { inline ? max(title.height, artist.height) : title.height + (artist.height > 0 ? artist.height + 4 : 0) }
    }
    struct Page {
        var left: [Int]
        var right: [Int]
        var indices: [Int] { left + right }
    }
    struct SectionHeading {
        let title: FrameTextBlock
        let subtitle: FrameTextBlock
        let inline: Bool
        var baseline: CGFloat { max(title.lines.first?.ascent ?? 0, subtitle.lines.first?.ascent ?? 0) }
        var height: CGFloat {
            if inline {
                // Shared baseline: reserve both fonts' ascent and below-baseline
                // space, not just the larger of their independent line heights.
                return baseline + max(title.height - (title.lines.first?.ascent ?? 0),
                                      subtitle.height - (subtitle.lines.first?.ascent ?? 0))
            }
            return title.height + subtitle.height + (title.height > 0 && subtitle.height > 0 ? 4 : 0)
        }
    }
    let config: FrameViewConfig
    let language: String?
    let trackWidth: CGFloat
    let metadataWidth: CGFloat
    let rows: [Row]
    let metadata: [Int: Metadata]
    let discHeadings: [Int: SectionHeading]
    let chapterHeadings: [UUID: SectionHeading]
    let pages: [Page]
    let titleOverflow: Bool
    let subtitleOverflow: Bool
    let trackOverflow: Bool
    let trackAreaHeight: CGFloat
    var metadataHeight: CGFloat { metadata.values.map(\.height).max() ?? 0 }

    static func font(config: FrameViewConfig, size: CGFloat, weight: Double) -> NSFont {
        let family = config.fontFamily == "Custom" ? config.customFontName : config.fontFamily
        return RenderTypography.font(family: family, size: size, weight: weight)
    }

    init(meta: AlbumMetadata, config: FrameViewConfig) {
        self.config = config
        let language = ["SC": "zh-Hans", "TC": "zh-Hant", "JP": "ja", "KR": "ko"][meta.cjkVariant]
        self.language = language
        let center = config.layoutMode == "Center"
        let metadataWidth = center ? 600 * max(1, config.coverScale) : 1680 - 800 * config.coverScale
        let width = center ? (1720 - metadataWidth) / 2 : metadataWidth
        self.trackWidth = max(1, width)
        self.metadataWidth = max(1, metadataWidth)
        func block(_ text: String, _ size: Double, _ weight: Double, _ width: CGFloat, animated: Bool = false, credits: Bool = false) -> FrameTextBlock {
            FrameTextBlock(text, width: width, regular: Self.font(config: config, size: size, weight: weight),
                           bold: animated ? Self.font(config: config, size: size, weight: 700) : nil,
                           language: language, credits: credits, weight: weight)
        }
        func joined(_ values: [String]) -> String { values.filter { !$0.isEmpty }.joined(separator: " • ") }
        let discs = Set(meta.tracks.map { $0.discNumber ?? 1 })
        let labelPosition = meta.overrideDiscLabelPosition ?? config.discLabelPosition
        func sectionHeading(_ name: String, note: String, separator: String) -> SectionHeading {
            let title = block(name, config.trackFontSize, 700, width)
            let subtitle = note.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = block(subtitle.isEmpty ? "" : separator + subtitle, config.trackFontSize * 0.8, 400, width)
            let inline = !name.contains("\n") && !subtitle.contains("\n") &&
                title.lines.count == 1 && suffix.lines.count == 1 &&
                (title.lines.first?.width ?? 0) + (suffix.lines.first?.width ?? 0) <= width
            return SectionHeading(title: title,
                subtitle: inline ? suffix : block(subtitle, config.trackFontSize * 0.8, 400, width, credits: true),
                inline: inline)
        }
        var discHeadings = [Int: SectionHeading]()
        if labelPosition == "Above Tracks" {
            for disc in discs {
                if let heading = meta.discHeading(for: disc) {
                    discHeadings[disc] = sectionHeading(heading.title, note: heading.note, separator: "   ")
                }
            }
        }
        self.discHeadings = discHeadings
        var chapterHeadings = [UUID: SectionHeading]()
        for chapter in meta.chapters {
            chapterHeadings[chapter.id] = sectionHeading(chapter.title, note: chapter.subtitle ?? "", separator: " - ")
        }
        self.chapterHeadings = chapterHeadings
        var metadata = [Int: Metadata]()
        for disc in discs.union([1]) {
            let discText = meta.discLabel(for: disc)
            let label = labelPosition == "Hidden" ? "" : discText
            var title = meta.title
            if !label.isEmpty && labelPosition == "Right of Title" { title += " (\(label))" }
            if !label.isEmpty && labelPosition == "Left of Title" { title = "(\(label)) " + title }
            let artist = config.isCompilation ? "Various Artists" : meta.artist
            let detail = joined([labelPosition == "Subtitle" ? label : "", meta.year, meta.genre])
            let combined = block(joined([labelPosition == "Subtitle" ? label : "", artist, meta.year, meta.genre]), config.subtitleFontSize, 500, metadataWidth)
            let separate = combined.lines.count > 1
            metadata[disc] = Metadata(title: block(title, config.titleFontSize, 700, metadataWidth),
                subtitle: separate ? block(artist, config.subtitleFontSize, 500, metadataWidth, credits: true) : combined,
                details: separate && !detail.isEmpty ? block(detail, config.subtitleFontSize, 500, metadataWidth) : nil)
        }
        self.metadata = metadata
        let metadataHeight = metadata.values.map(\.height).max() ?? 0
        var rows = [Row]()
        var counters = [Int: Int]()
        for track in meta.tracks {
            let disc = track.discNumber ?? 1
            if !track.isCoverOnly { counters[disc, default: 0] += 1 }
            let number = counters[disc, default: 0]
            let prefix: String
            switch config.trackNumberStyle {
            case 1: prefix = String(format: "%02d. ", number)
            case 2: prefix = "\(number). "
            case 3:
                var remaining = number
                var roman = ""
                for (value, symbol) in [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),(50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")] {
                    while remaining >= value { roman += symbol; remaining -= value }
                }
                prefix = roman + " "
            default: prefix = ""
            }
            let artist = meta.visibleTrackArtist(for: track, compilation: config.isCompilation)
            let title = block(prefix + track.title, config.trackFontSize * PlaybackEmphasisStyle.standard.activeScale, 400, width, animated: true)
            let suffix = block(artist.isEmpty ? "" : " - " + artist, config.trackFontSize * 0.8, 400, width, animated: true)
            let inline = title.lines.count <= 1 && suffix.lines.count <= 1 &&
                (title.lines.first?.width ?? 0) + (suffix.lines.first?.width ?? 0) <= width
            rows.append(Row(title: title, artist: inline ? suffix : block(artist, config.trackFontSize * 0.8, 400, width, animated: true, credits: true), inline: inline))
        }
        self.rows = rows
        var pages = [Page]()
        var trackOverflow = width <= 0
        var titleOverflow = false
        var subtitleOverflow = false
        for item in metadata.values {
            let available = center ? 960 - 600 * config.coverScale - 40 : 920
            titleOverflow = titleOverflow || item.title.overflows || item.height > available
            subtitleOverflow = subtitleOverflow || item.subtitle.overflows || (item.details?.overflows ?? false) || item.height > available
        }
        for indices in meta.visualSections {
            guard let first = indices.first else { continue }
            let disc = meta.tracks[first].discNumber ?? 1
            let hidden = meta.isHiddenTrack(at: first)
            let chapterHeading = meta.chapter(at: first).flatMap { chapterHeadings[$0.id] }
            let heading = (discHeadings[disc].map { $0.height + (center ? 5 : 15) } ?? 0)
                + (chapterHeading.map { $0.height + (center ? 5 : 15) } ?? 0)
            trackOverflow = trackOverflow || (chapterHeading?.title.overflows ?? false) || (chapterHeading?.subtitle.overflows ?? false)
                || (discHeadings[disc]?.title.overflows ?? false) || (discHeadings[disc]?.subtitle.overflows ?? false)
            let hiddenHeading = hidden ? block("[Hidden Tracks]", config.trackFontSize * 0.8, 400, width).height + 15 : 0
            let available = (center ? 960 : 920 - metadataHeight - 30) - heading - hiddenHeading
            func columnHeight(_ indices: [Int]) -> CGFloat {
                indices.reduce(0) { $0 + rows[$1].height } + CGFloat(max(0, indices.count - 1)) * 15
            }
            // Prefer the existing balanced split; move the boundary only when
            // unequal row heights need it. Track order stays left-to-right.
            func page(_ values: [Int]) -> Page? {
                guard values.count <= (center ? 24 : 12) else { return nil }
                if !center { return columnHeight(values) <= available ? Page(left: values, right: []) : nil }
                let preferred = (values.count + 1) / 2
                let splits = (0...values.count).sorted { abs($0 - preferred) < abs($1 - preferred) }
                for split in splits where split <= 12 && values.count - split <= 12 {
                    let left = Array(values.prefix(split)), right = Array(values.dropFirst(split))
                    if columnHeight(left) <= available && columnHeight(right) <= available { return Page(left: left, right: right) }
                }
                return nil
            }
            var pending = [Int]()
            for index in indices {
                trackOverflow = trackOverflow || rows[index].title.overflows || rows[index].artist.overflows || rows[index].height > available
                if !pending.isEmpty && page(pending + [index]) == nil {
                    pages.append(page(pending) ?? Page(left: pending, right: []))
                    pending = []
                }
                pending.append(index)
            }
            if !pending.isEmpty { pages.append(page(pending) ?? Page(left: pending, right: [])) }
        }
        self.pages = pages
        self.trackAreaHeight = pages.map { page in
            [page.left, page.right].map { indices -> CGFloat in
                guard let first = indices.first else { return 0 }
                let heading = meta.isHiddenTrack(at: first) ? block("[Hidden Tracks]", config.trackFontSize * 0.8, 400, width).height + 15 : 0
                let discHeading = discHeadings[meta.tracks[first].discNumber ?? 1].map { $0.height + (center ? 5 : 15) } ?? 0
                let chapterHeading = meta.chapter(at: first).flatMap { chapterHeadings[$0.id] }.map { $0.height + (center ? 5 : 15) } ?? 0
                return indices.reduce(heading + discHeading + chapterHeading) { $0 + rows[$1].height } + CGFloat(max(0, indices.count - 1)) * 15
            }.max() ?? 0
        }.max() ?? 0
        self.titleOverflow = titleOverflow
        self.subtitleOverflow = subtitleOverflow
        self.trackOverflow = trackOverflow
    }

    func page(containing index: Int) -> Page { pages.first { $0.indices.contains(index) } ?? Page(left: [], right: []) }
}

// Draw the measured Core Text lines directly, including font fallback and shaped
// glyphs. Crossfading font weights cannot change line breaks or the row's height.
struct PlannedFrameText: View {
    let block: FrameTextBlock
    let color: Color
    let scale: CGFloat
    var centered = false
    var progress: Double = 0
    var emphasisScale: Double = 1

    var body: some View {
        Canvas { context, size in
            context.withCGContext { cg in
                cg.scaleBy(x: scale, y: scale)
                cg.translateBy(x: 0, y: block.height / 2)
                cg.scaleBy(x: emphasisScale, y: emphasisScale)
                cg.translateBy(x: 0, y: -block.height / 2)
                cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                cg.setFillColor(NSColor(color).cgColor)
                var y: CGFloat = 0
                for line in block.lines {
                    let x = centered ? max(0, (block.width - line.width) / 2) : 0
                    cg.textPosition = CGPoint(x: x, y: y + line.ascent)
                    cg.setAlpha(1 - progress)
                    CTLineDraw(line.regular, cg)
                    cg.textPosition = CGPoint(x: x, y: y + line.ascent)
                    cg.setAlpha(progress)
                    CTLineDraw(line.bold, cg)
                    y += line.height
                }
            }
        }
        .frame(width: block.width * scale, height: block.height * scale)
        .accessibilityLabel(block.lines.map(\.text).joined(separator: " "))
    }
}

// Keep inline credits in the same coordinate system as the title. Reserving a
// bold, enlarged SwiftUI Text frame for each fragment leaves phantom whitespace
// when only its drawing shrinks, and scales the two baselines independently.
struct PlannedInlineTrackText: View {
    let row: FrameTextLayout.Row
    let titleColor: Color
    let artistColor: Color
    let scale: CGFloat
    let progress: Double
    let emphasisScale: Double

    var body: some View {
        Canvas { context, _ in
            guard let title = row.title.lines.first else { return }
            let artist = row.artist.lines.first
            let baseline = max(title.ascent, artist?.ascent ?? 0)
            context.withCGContext { cg in
                cg.scaleBy(x: scale, y: scale)
                cg.translateBy(x: 0, y: row.height / 2)
                cg.scaleBy(x: emphasisScale, y: emphasisScale)
                cg.translateBy(x: 0, y: -row.height / 2)
                cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                let regularWidth = CGFloat(CTLineGetTypographicBounds(title.regular, nil, nil, nil))
                let boldWidth = CGFloat(CTLineGetTypographicBounds(title.bold, nil, nil, nil))
                let titleAdvance = regularWidth * (1 - progress) + boldWidth * progress
                // Match both title layers to the interpolated advance. The
                // artist follows that shared edge, without overlapping the
                // wider layer during a weight crossfade. Shaping stays intact.
                for (bold, alpha) in [(false, 1 - progress), (true, progress)] {
                    let titleLine = bold ? title.bold : title.regular
                    let width = bold ? boldWidth : regularWidth
                    cg.setAlpha(alpha)
                    cg.setFillColor(NSColor(titleColor).cgColor)
                    cg.saveGState()
                    cg.scaleBy(x: width > 0 ? titleAdvance / width : 1, y: 1)
                    cg.textPosition = CGPoint(x: 0, y: baseline)
                    CTLineDraw(titleLine, cg)
                    cg.restoreGState()
                    if let artist {
                        cg.setFillColor(NSColor(artistColor).cgColor)
                        cg.textPosition = CGPoint(x: titleAdvance, y: baseline)
                        CTLineDraw(bold ? artist.bold : artist.regular, cg)
                    }
                }
            }
        }
        .frame(width: row.title.width * scale, height: row.height * scale)
        .accessibilityLabel((row.title.lines + row.artist.lines).map(\.text).joined())
    }
}

// Use the same measured heading layout for pagination and drawing. Inline
// credits share the title's baseline and start at its actual advance; the
// full-column measurement frame must never become a gap between the two.
struct PlannedSectionHeading: View {
    let heading: FrameTextLayout.SectionHeading
    let titleColor: Color
    let subtitleColor: Color
    let scale: CGFloat

    var body: some View {
        if heading.inline {
            Canvas { context, _ in
                guard let title = heading.title.lines.first, let subtitle = heading.subtitle.lines.first else { return }
                context.withCGContext { cg in
                    cg.scaleBy(x: scale, y: scale)
                    cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                    cg.setFillColor(NSColor(titleColor).cgColor)
                    cg.textPosition = CGPoint(x: 0, y: heading.baseline)
                    CTLineDraw(title.regular, cg)
                    cg.setFillColor(NSColor(subtitleColor).cgColor)
                    cg.textPosition = CGPoint(x: title.width, y: heading.baseline)
                    CTLineDraw(subtitle.regular, cg)
                }
            }
            .frame(width: heading.title.width * scale, height: heading.height * scale)
            .accessibilityLabel((heading.title.lines + heading.subtitle.lines).map(\.text).joined())
        } else {
            VStack(alignment: .leading, spacing: 4 * scale) {
                if !heading.title.lines.isEmpty {
                    PlannedFrameText(block: heading.title, color: titleColor, scale: scale)
                }
                if !heading.subtitle.lines.isEmpty {
                    PlannedFrameText(block: heading.subtitle, color: subtitleColor, scale: scale)
                }
            }
        }
    }
}

// The SwiftUI View that represents a single frame of the video
struct FrameView: View {
    var meta: AlbumMetadata
    var coverImage: NSImage?
    var currentTrackIndex: Int
    var nextTrackIndex: Int? = nil
    var transitionProgress: Double = 0.0
    var isDiscTransition: Bool = false
    var revealFrame: TrackRevealFrame?
    var bgColor: Color
    var scale: CGFloat
    var config: FrameViewConfig
    
    let textLayout: FrameTextLayout

    let automaticScheme: ColorExtractor.Scheme

    init(meta: AlbumMetadata, coverImage: NSImage?, currentTrackIndex: Int, nextTrackIndex: Int? = nil,
         transitionProgress: Double = 0, isDiscTransition: Bool = false, bgColor: Color, scale: CGFloat, config: FrameViewConfig, textLayout: FrameTextLayout? = nil, revealFrame: TrackRevealFrame? = nil) {
        let reveal = revealFrame ?? meta.blankRevealFrame(at: currentTrackIndex, next: nextTrackIndex, progress: transitionProgress)
        self.revealFrame = reveal
        self.meta = meta; self.coverImage = coverImage; self.currentTrackIndex = reveal?.displayIndex ?? currentTrackIndex
        self.nextTrackIndex = reveal == nil ? nextTrackIndex : nil
        self.transitionProgress = reveal == nil ? transitionProgress : 0
        self.isDiscTransition = isDiscTransition; self.bgColor = bgColor; self.scale = scale; self.config = config
        self.textLayout = textLayout ?? FrameTextLayout(meta: meta, config: config)
        self.automaticScheme = config.useCustomColors ? ColorExtractor.fallback : (ColorExtractor.recommendedSchemes(from: coverImage).first ?? ColorExtractor.fallback)
    }

    func colorForDisc(_ disc: Int?) -> Color {
        guard let disc = disc else { return config.useCustomColors ? Color(red: config.bgR, green: config.bgG, blue: config.bgB) : Color(cgColor: automaticScheme.background.cgColor) }
        let dKey = String(disc)
        if config.useCustomColors, !meta.hasChapterGrouping, Set(meta.tracks.map { $0.discNumber ?? 1 }).count > 1,
           let overrideBg = AlbumMetadata.validColor(meta.discBgColors?[dKey]) {
            return Color(red: overrideBg[0], green: overrideBg[1], blue: overrideBg[2])
        }
        return config.useCustomColors ? Color(red: config.bgR, green: config.bgG, blue: config.bgB) : Color(cgColor: automaticScheme.background.cgColor)
    }
    
    var effectiveBgColor: Color {
        blendedTrackColor(text: false)
    }

    func colorForTrack(_ index: Int, text: Bool) -> Color {
        let chapter = meta.chapter(at: index)
        if config.useCustomColors, meta.separateChapterColors,
           let rgb = AlbumMetadata.validColor(text ? chapter?.textColor : chapter?.backgroundColor) {
            return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
        }
        if config.useCustomColors, let rgb = AlbumMetadata.validColor(text ? meta.overrideTextColor : meta.overrideBgColor) {
            return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
        }
        let disc = meta.tracks.indices.contains(index) ? (meta.tracks[index].discNumber ?? 1) : 1
        return text ? colorForTextDisc(disc) : colorForDisc(disc)
    }

    private func blendedTrackColor(text: Bool) -> Color {
        if let reveal = revealFrame {
            return blendColors(colorForTrack(reveal.outgoing, text: text),
                               colorForTrack(reveal.incoming, text: text), progress: reveal.colorProgress)
        }
        let color = colorForTrack(currentTrackIndex, text: text)
        guard let next = nextTrackIndex, meta.tracks.indices.contains(next), transitionProgress > 0 else { return color }
        return blendColors(color, colorForTrack(next, text: text), progress: min(1, max(0, transitionProgress)))
    }
    
    private func colorForTextDisc(_ disc: Int?) -> Color {
        guard let disc = disc else { return config.useCustomColors ? Color(red: config.textR, green: config.textG, blue: config.textB) : Color(cgColor: automaticScheme.text.cgColor) }
        let dKey = String(disc)
        if config.useCustomColors, !meta.hasChapterGrouping, Set(meta.tracks.map { $0.discNumber ?? 1 }).count > 1,
           let overrideText = AlbumMetadata.validColor(meta.discTextColors?[dKey]) {
            return Color(red: overrideText[0], green: overrideText[1], blue: overrideText[2])
        }
        return config.useCustomColors ? Color(red: config.textR, green: config.textG, blue: config.textB) : Color(cgColor: automaticScheme.text.cgColor)
    }
    
    private func blendColors(_ c1: Color, _ c2: Color, progress: Double) -> Color {
        let ns1 = NSColor(c1)
        let ns2 = NSColor(c2)
        let r = ns1.redComponent * (1 - progress) + ns2.redComponent * progress
        let g = ns1.greenComponent * (1 - progress) + ns2.greenComponent * progress
        let b = ns1.blueComponent * (1 - progress) + ns2.blueComponent * progress
        let a = ns1.alphaComponent * (1 - progress) + ns2.alphaComponent * progress
        return Color(red: r, green: g, blue: b, opacity: a)
    }
    
    private var effectiveTextColor: Color {
        blendedTrackColor(text: true)
    }
    
    var contentOpacity: Double {
        if let revealFrame { return revealFrame.opacity }
        let blank = meta.tracks.indices.contains(currentTrackIndex) && meta.tracks[currentTrackIndex].isCoverOnly
        guard let next = nextTrackIndex, meta.tracks.indices.contains(next) else { return blank ? 0 : 1 }
        let nextBlank = meta.tracks[next].isCoverOnly
        let t = transitionProgress * transitionProgress * (3 - 2 * transitionProgress)
        return (blank ? 0 : 1) * (1 - t) + (nextBlank ? 0 : 1) * t
    }

    private var contentTrackIndex: Int {
        if meta.tracks.indices.contains(currentTrackIndex), meta.tracks[currentTrackIndex].isCoverOnly,
           let next = nextTrackIndex, meta.tracks.indices.contains(next), !meta.tracks[next].isCoverOnly {
            return next
        }
        return currentTrackIndex
    }

    private var transitionOpacity: Double {
        if !isDiscTransition { return 1.0 }
        if transitionProgress < 0.33 {
            return 1.0 - (transitionProgress * 3.0)
        } else if transitionProgress > 0.66 {
            return (transitionProgress - 0.66) * 3.0
        } else {
            return 0.0
        }
    }
    
    private var effectiveDiscStr: String? {
        let index = (isDiscTransition && transitionProgress > 0.5 ? nextTrackIndex : nil) ?? currentTrackIndex
        guard meta.tracks.indices.contains(index) else { return nil }
        let label = meta.discLabel(for: meta.tracks[index].discNumber ?? 1)
        return label.isEmpty ? nil : label
    }
    
    private func intToRoman(_ number: Int) -> String {
        let romanValues = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var num = number
        var result = ""
        for (value, numeral) in romanValues {
            while num >= value {
                result += numeral
                num -= value
            }
        }
        return result
    }
    
    private func formattedTitle(for track: Track, index: Int) -> String {
        let baseTitle = track.title
        let trackIndex = meta.tracks.prefix(index + 1).filter {
            ($0.discNumber ?? 1) == (track.discNumber ?? 1) && !$0.isCoverOnly
        }.count
        var safeTitle = ""
        switch config.trackNumberStyle {
        case 1: safeTitle = String(format: "%02d. %@", trackIndex, baseTitle)
        case 2: safeTitle = "\(trackIndex). \(baseTitle)"
        case 3: safeTitle = "\(intToRoman(trackIndex)) \(baseTitle)"
        default: safeTitle = baseTitle
        }
        
        return safeTitle
    }
    
    private func formattedArtistSuffix(for track: Track) -> String {
        let artist = meta.visibleTrackArtist(for: track, compilation: config.isCompilation)
        return artist.isEmpty ? "" : " - " + artist
    }
    
    private func effectiveFontFamilyName() -> String {
        config.fontFamily == "Custom" ? (config.customFontName.isEmpty ? "System" : config.customFontName) : config.fontFamily
    }
    
    private var cjkLanguageCode: String? {
        switch meta.cjkVariant {
        case "SC": return "zh-Hans"
        case "TC": return "zh-Hant"
        case "JP": return "ja"
        case "KR": return "ko"
        default: return nil
        }
    }
    
    private func dynamicNSFont(size: CGFloat, weight: Double) -> NSFont {
        RenderTypography.font(family: effectiveFontFamilyName(), size: size, weight: weight)
    }
    
    private func dynamicFont(size: CGFloat, weight: Double) -> Font {
        return Font(dynamicNSFont(size: size, weight: weight))
    }
    
    private func readableTextOpacity(_ preferred: Double) -> Double {
        guard let text = ColorExtractor.RGB(NSColor(effectiveTextColor).cgColor),
              let background = ColorExtractor.RGB(NSColor(effectiveBgColor).cgColor) else { return preferred }
        return ColorExtractor.readableOpacity(text: text, background: background, preferred: preferred)
    }

    func trackStyle(for index: Int) -> PlaybackEmphasisStyle.State {
        let style = PlaybackEmphasisStyle.standard
        let validNext = nextTrackIndex.flatMap { meta.tracks.indices.contains($0) ? $0 : nil }
        return style.state(isCurrent: index == currentTrackIndex, isNext: index == validNext,
            transitionProgress: validNext == nil ? 0 : transitionProgress,
            readableIdleOpacity: readableTextOpacity(style.idleOpacity))
    }
    
    var alignment: VerticalAlignment {
        switch config.verticalAlignment {
        case "Top": return .top
        case "Bottom": return .bottom
        case "Center", "Split": return .center
        default: return .center
        }
    }
    
    var body: some View {
        let isCenter = config.layoutMode == "Center"
        ZStack {
            effectiveBgColor.edgesIgnoringSafeArea(.all)
            
            // Text opacity: Always 1.0, elements crossfade their opacities natively
            let textOpacity = 1.0
            Group {
                if isCenter {
                    VStack(spacing: 0) {
                        if config.verticalAlignment == "Bottom" || config.verticalAlignment == "Center" { Spacer() }
                        
                        HStack(alignment: .center, spacing: 40 * scale) {
                            
                            VStack(alignment: .leading, spacing: 20 * scale) {
                                trackListBlock(startIndex: 0, endIndex: -1, isCenter: true, forceLeft: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxWidth: .infinity, alignment: .leading).opacity(contentOpacity)
                            
                            VStack(spacing: 40 * scale) {
                                if config.metadataPosition == "Top" {
                                    metadataBlock
                                }
                                
                                if let cover = coverImage {
                                    Image(nsImage: cover)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: 600 * scale * config.coverScale, height: 600 * scale * config.coverScale)
                                        .shadow(color: .black.opacity(0.6), radius: 15 * scale, x: 0, y: 15 * scale)
                                } else {
                                    Rectangle()
                                        .fill(Color.gray)
                                        .frame(width: 600 * scale * config.coverScale, height: 600 * scale * config.coverScale)
                                        .shadow(color: .black.opacity(0.6), radius: 15 * scale, x: 0, y: 15 * scale)
                                }
                                
                                if config.metadataPosition != "Top" {
                                    metadataBlock
                                }
                            }
                            .frame(width: 600 * scale * max(1.0, config.coverScale))
                            
                            VStack(alignment: .leading, spacing: 20 * scale) {
                                trackListBlock(startIndex: 0, endIndex: -1, isCenter: true, forceRight: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxWidth: .infinity, alignment: .leading).opacity(contentOpacity)
                        }
                        .padding(.horizontal, 60 * scale)
                        
                        if config.verticalAlignment == "Top" || config.verticalAlignment == "Center" { Spacer() }
                    }
                    .padding(.vertical, 60 * scale)
                } else {
                    HStack(alignment: alignment, spacing: 40 * scale) {
                        if config.layoutMode == "Right" {
                            textContent.frame(maxWidth: .infinity, alignment: .leading)
                            coverContent
                        } else {
                            coverContent
                            textContent.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 100 * scale)
                    .padding(.vertical, 80 * scale)
                }
            }
            .opacity(textOpacity)
        }
        .frame(maxHeight: .infinity)
        .environment(\.locale, cjkLanguageCode != nil ? Locale(identifier: cjkLanguageCode!) : Locale.current)
    }
    
    @ViewBuilder
    var metadataBlock: some View {
        let isCenter = config.layoutMode == "Center"
        ZStack(alignment: isCenter ? .center : .leading) {
            metadataBlockForTrack(currentTrackIndex)
                .opacity(isDiscTransition ? 1.0 - transitionProgress : 1.0)
            
            if isDiscTransition {
                metadataBlockForTrack(nextTrackIndex ?? currentTrackIndex)
                    .opacity(transitionProgress)
            }
        }
        .frame(height: textLayout.metadataHeight * scale, alignment: .top)
    }
    
    @ViewBuilder
    func metadataBlockForTrack(_ trackIndex: Int) -> some View {
        let isCenter = config.layoutMode == "Center"
        let disc = meta.tracks.indices.contains(trackIndex) ? (meta.tracks[trackIndex].discNumber ?? 1) : 1
        if let item = textLayout.metadata[disc] {
            VStack(alignment: isCenter ? .center : .leading, spacing: 0) {
                PlannedFrameText(block: item.title, color: effectiveTextColor, scale: scale, centered: isCenter)
                if item.title.height > 0 && item.subtitle.height > 0 { Spacer().frame(height: 10 * scale) }
                PlannedFrameText(block: item.subtitle, color: effectiveTextColor.opacity(readableTextOpacity(0.7)), scale: scale, centered: isCenter)
                if let details = item.details {
                    Spacer().frame(height: 8 * scale)
                    PlannedFrameText(block: details, color: effectiveTextColor.opacity(readableTextOpacity(0.7)), scale: scale, centered: isCenter)
                }
            }
        }
    }
    
    @ViewBuilder
    var coverContent: some View {
        if let cover = coverImage {
            Image(nsImage: cover)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 800 * scale * config.coverScale, height: 800 * scale * config.coverScale)
                .clipShape(RoundedRectangle(cornerRadius: 16 * scale))
                .overlay(
                    RoundedRectangle(cornerRadius: 16 * scale)
                        .stroke(Color.white.opacity(0.2), lineWidth: 1 * scale)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16 * scale)
                        .stroke(Color.black.opacity(0.1), lineWidth: 1 * scale)
                        .blendMode(.overlay)
                )
                .shadow(color: .black.opacity(0.3), radius: 3 * scale, x: 0, y: 2 * scale)
                .shadow(color: .black.opacity(0.15), radius: 12 * scale, x: 0, y: 8 * scale)
                .shadow(color: .black.opacity(0.1), radius: 40 * scale, x: 0, y: 25 * scale)
        } else {
            Rectangle()
                .fill(Color.gray)
                .frame(width: 800 * scale * config.coverScale, height: 800 * scale * config.coverScale)
                .clipShape(RoundedRectangle(cornerRadius: 16 * scale))
                .shadow(color: .black.opacity(0.3), radius: 3 * scale, x: 0, y: 2 * scale)
                .shadow(color: .black.opacity(0.1), radius: 40 * scale, x: 0, y: 25 * scale)
        }
    }
    
    @ViewBuilder
    var textContent: some View {
        let split = config.verticalAlignment == "Split"
        VStack(alignment: .leading, spacing: (split ? 15 : 30) * scale) {
            if config.metadataPosition == "Top" {
                metadataBlock
                if split { Spacer(minLength: 0) }
                sideTrackColumn
            } else {
                sideTrackColumn
                if split { Spacer(minLength: 0) }
                metadataBlock
            }
        }
    }

    private var sideTrackColumn: some View {
        trackListBlock(startIndex: 0, endIndex: -1, isCenter: false)
            .opacity(contentOpacity)
    }

    @ViewBuilder
    private func trackListBlock(startIndex: Int, endIndex: Int, isCenter: Bool, forceLeft: Bool = false, forceRight: Bool = false) -> some View {
        let pageAlignment: Alignment = {
            switch config.verticalAlignment {
            case "Top": return .topLeading
            case "Bottom": return .bottomLeading
            case "Split": return config.metadataPosition == "Top" ? .bottomLeading : .topLeading
            default: return .leading
            }
        }()
        ZStack(alignment: pageAlignment) {
            let displayIndex = (isDiscTransition && transitionProgress > 0.5) ? (nextTrackIndex ?? currentTrackIndex) : contentTrackIndex
            let currentPage = textLayout.page(containing: displayIndex)
            let nextPage = textLayout.page(containing: nextTrackIndex ?? displayIndex)
            let touchesBlank = meta.tracks.indices.contains(currentTrackIndex) && meta.tracks[currentTrackIndex].isCoverOnly || nextTrackIndex.map { meta.tracks.indices.contains($0) && meta.tracks[$0].isCoverOnly } == true
            let isPageTurn = !touchesBlank && !isDiscTransition && !nextPage.indices.isEmpty && currentPage.indices != nextPage.indices
            renderTrackGroup(page: currentPage, isCenter: isCenter, forceLeft: forceLeft, forceRight: forceRight)
                .opacity(isDiscTransition ? transitionOpacity : (isPageTurn ? 1 - transitionProgress : 1))
            if isPageTurn {
                renderTrackGroup(page: nextPage, isCenter: isCenter, forceLeft: forceLeft, forceRight: forceRight)
                    .opacity(transitionProgress)
            }
        }
        .frame(height: textLayout.trackAreaHeight * scale, alignment: pageAlignment)
    }

    @ViewBuilder
    private func renderTrackGroup(page: FrameTextLayout.Page, isCenter: Bool, forceLeft: Bool, forceRight: Bool) -> some View {
        let indices = isCenter ? (forceRight ? page.right : page.left) : page.indices
        VStack(alignment: .leading, spacing: (isCenter ? 5 : 15) * scale) {
            // A heading belongs to this page, not to the fixed-height paging
            // container. It must follow short pages and crossfade with them.
            if let first = indices.first,
               let heading = textLayout.discHeadings[meta.tracks[first].discNumber ?? 1] {
                PlannedSectionHeading(heading: heading, titleColor: effectiveTextColor,
                    subtitleColor: effectiveTextColor.opacity(readableTextOpacity(0.7)), scale: scale)
            }
            if let first = indices.first, let chapter = meta.chapter(at: first),
               let heading = textLayout.chapterHeadings[chapter.id] {
                PlannedSectionHeading(heading: heading, titleColor: effectiveTextColor,
                    subtitleColor: effectiveTextColor.opacity(readableTextOpacity(0.7)), scale: scale)
            }
            VStack(alignment: .leading, spacing: 15 * scale) {
                hiddenSectionHeading(indices: indices)
                ForEach(indices, id: \.self) { i in
                    singleTrackRow(index: i, isCenter: isCenter)
                }
            }
        }
        .frame(width: textLayout.trackWidth * scale, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
    
    @ViewBuilder
    private func hiddenSectionHeading(indices: [Int]) -> some View {
        if let first = indices.first, meta.isHiddenTrack(at: first) {
            Text("[Hidden Tracks]")
                .font(dynamicFont(size: CGFloat(config.trackFontSize * 0.8) * scale, weight: 400))
                .foregroundColor(effectiveTextColor.opacity(readableTextOpacity(0.65)))
        }
    }

    @ViewBuilder
    private func singleTrackRow(index i: Int, isCenter: Bool) -> some View {
        let row = textLayout.rows[i]
        let style = trackStyle(for: i)
        let progress = style.emphasis
        Group {
            if row.inline {
                PlannedInlineTrackText(row: row,
                    titleColor: effectiveTextColor.opacity(style.opacity),
                    artistColor: effectiveTextColor.opacity(style.opacity * PlaybackEmphasisStyle.standard.artistOpacityMultiplier),
                    scale: scale, progress: progress, emphasisScale: style.scale / PlaybackEmphasisStyle.standard.activeScale)
            } else {
                VStack(alignment: .leading, spacing: 4 * scale) {
                    PlannedFrameText(block: row.title, color: effectiveTextColor.opacity(style.opacity), scale: scale,
                        progress: progress, emphasisScale: style.scale / PlaybackEmphasisStyle.standard.activeScale)
                    if !row.artist.lines.isEmpty {
                        PlannedFrameText(block: row.artist, color: effectiveTextColor.opacity(style.opacity * PlaybackEmphasisStyle.standard.artistOpacityMultiplier), scale: scale,
                            progress: progress, emphasisScale: style.scale / PlaybackEmphasisStyle.standard.activeScale)
                    }
                }
            }
        }
        .frame(width: textLayout.trackWidth * scale, height: row.height * scale, alignment: .leading)
        .drawingGroup()
    }

}

// MARK: - Keynote "Magic Move" Text Component
struct KeynoteTransitionText: View {
    let text: String
    let transitionProgress: Double
    let regularFont: NSFont
    let boldFont: NSFont
    let color: Color
    var scaleFactor: CGFloat = 1.0
    
    struct CharLayout {
        let id: Int
        let char: String
        let regX: CGFloat
        let boldX: CGFloat
    }
    
    var layouts: [CharLayout] {
        let regPos = calculatePositions(text: text, font: regularFont)
        let boldPos = calculatePositions(text: text, font: boldFont)
        
        var result: [CharLayout] = []
        let count = min(regPos.count, boldPos.count)
        for i in 0..<count {
            result.append(CharLayout(id: i, char: regPos[i].char, regX: regPos[i].xOffset, boldX: boldPos[i].xOffset))
        }
        return result
    }
    
    var body: some View {
        let items = layouts
        let nsColor = NSColor(color)
        let baseAlpha = nsColor.alphaComponent
        let regAlpha = baseAlpha * (1.0 - transitionProgress)
        let boldAlpha = baseAlpha * transitionProgress
        
        Text(text)
            .font(Font(boldFont))
            .opacity(0.0)
            .overlay(
                Canvas { context, size in
                    context.withCGContext { cgContext in
                        cgContext.setAllowsFontSubpixelPositioning(true)
                        cgContext.setShouldSubpixelPositionFonts(true)
                        cgContext.setAllowsFontSubpixelQuantization(false)
                        cgContext.setShouldSubpixelQuantizeFonts(false)
                        
                        cgContext.translateBy(x: 0, y: size.height)
                        cgContext.scaleBy(x: 1.0, y: -1.0)
                        
                        cgContext.translateBy(x: 0, y: size.height / 2)
                        cgContext.scaleBy(x: scaleFactor, y: scaleFactor)
                        cgContext.translateBy(x: 0, y: -size.height / 2)

                        let baselineY = -boldFont.descender
                        
                        for item in items {
                            let currentX = item.regX * (1.0 - transitionProgress) + item.boldX * transitionProgress
                            
                            let regAttrs: [NSAttributedString.Key: Any] = [
                                .font: regularFont,
                                .foregroundColor: nsColor.withAlphaComponent(regAlpha)
                            ]
                            let regAttrString = NSAttributedString(string: item.char, attributes: regAttrs)
                            let charRegLine = CTLineCreateWithAttributedString(regAttrString)
                            cgContext.textPosition = CGPoint(x: currentX, y: baselineY)
                            CTLineDraw(charRegLine, cgContext)
                            
                            let boldAttrs: [NSAttributedString.Key: Any] = [
                                .font: boldFont,
                                .foregroundColor: nsColor.withAlphaComponent(boldAlpha)
                            ]
                            let boldAttrString = NSAttributedString(string: item.char, attributes: boldAttrs)
                            let charBoldLine = CTLineCreateWithAttributedString(boldAttrString)
                            cgContext.textPosition = CGPoint(x: currentX, y: baselineY)
                            CTLineDraw(charBoldLine, cgContext)
                        }
                    }
                }
            )
    }
    
    private func calculatePositions(text: String, font: NSFont) -> [(char: String, xOffset: CGFloat)] {
        let attrString = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attrString)
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        
        var result: [(char: String, xOffset: CGFloat)] = []
        let nsString = text as NSString
        
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetPositions(run, CFRangeMake(0, count), &positions)
            
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetStringIndices(run, CFRangeMake(0, count), &indices)
            
            for i in 0..<count {
                let index = indices[i]
                if i > 0 && indices[i] == indices[i-1] { continue }
                if index >= nsString.length { continue }
                
                let charRange = nsString.rangeOfComposedCharacterSequence(at: index)
                let character = nsString.substring(with: charRange)
                result.append((char: character, xOffset: positions[i].x))
            }
        }
        return result
    }
}

struct LiveFrameView: View {
    var meta: AlbumMetadata
    var coverImage: NSImage?
    var currentTrackIndex: Int
    var nextTrackIndex: Int? = nil
    var transitionProgress: Double = 0.0
    var isDiscTransition: Bool = false
    var bgColor: Color
    var scale: CGFloat
    
    @AppStorage("layoutMode") private var layoutMode = "Left"
    @AppStorage("verticalAlignment") private var verticalAlignment = "Center"
    @AppStorage("metadataPosition") private var metadataPosition = "Top"
    @AppStorage("isCompilation") private var isCompilation = false
    @AppStorage("trackNumberStyle") private var trackNumberStyle = 0
    @AppStorage("coverScale") private var coverScale: Double = 1.0
    @AppStorage("fontFamily") private var fontFamily = "Lexend"
    @AppStorage("customFontName") private var customFontName = ""
    @AppStorage("titleFontSize") private var titleFontSize: Double = 64.0
    @AppStorage("subtitleFontSize") private var subtitleFontSize: Double = 20.0
    @AppStorage("trackFontSize") private var trackFontSize: Double = 24.0
    @AppStorage("useCustomColors") private var useCustomColors = false
    @AppStorage("customBgColorR") private var customBgColorR = 0.2
    @AppStorage("customBgColorG") private var customBgColorG = 0.2
    @AppStorage("customBgColorB") private var customBgColorB = 0.2
    @AppStorage("customTextColorR") private var customTextColorR = 1.0
    @AppStorage("customTextColorG") private var customTextColorG = 1.0
    @AppStorage("customTextColorB") private var customTextColorB = 1.0
    @AppStorage("discLabelPosition") private var discLabelPosition = "Right of Title"
    
    var body: some View {
        let config = FrameViewConfig(
            layoutMode: layoutMode,
            verticalAlignment: verticalAlignment,
            metadataPosition: metadataPosition,
            isCompilation: isCompilation,
            trackNumberStyle: trackNumberStyle,
            coverScale: coverScale,
            fontFamily: fontFamily,
            customFontName: customFontName,
            titleFontSize: titleFontSize,
            subtitleFontSize: subtitleFontSize,
            trackFontSize: trackFontSize,
            useCustomColors: useCustomColors,
            bgR: customBgColorR, bgG: customBgColorG, bgB: customBgColorB,
            textR: customTextColorR, textG: customTextColorG, textB: customTextColorB,
            discLabelPosition: discLabelPosition
        )
        
        FrameView(
            meta: meta,
            coverImage: coverImage,
            currentTrackIndex: currentTrackIndex,
            nextTrackIndex: nextTrackIndex,
            transitionProgress: transitionProgress,
            isDiscTransition: isDiscTransition,
            bgColor: bgColor,
            scale: scale,
            config: config
        )
    }
}
