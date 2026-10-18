import SwiftUI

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
        if config.useCustomColors, !meta.hasChapterGrouping, meta.discs.count > 1,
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
        if config.useCustomColors, !meta.hasChapterGrouping, meta.discs.count > 1,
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
