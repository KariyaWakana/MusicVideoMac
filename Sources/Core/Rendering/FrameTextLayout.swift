import AppKit
import CoreText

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

/// CoreText objects stay on the rendering/UI actor. Background encoders retain
/// this immutable plan, and use it only through the MainActor frame renderer.
@MainActor
final class FrameTextLayout {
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
        let discs = meta.discs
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
        for disc in Set(discs).union([1]).sorted() {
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
