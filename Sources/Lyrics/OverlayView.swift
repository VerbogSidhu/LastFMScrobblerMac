import AppKit
import SwiftUI

/// The floating lyrics card: the current line in bold, right-aligned, on a glass card
/// pinned to the top-right. The card is exactly as wide as the text it shows.
///
/// SwiftUI can't do that on its own: `.frame(maxWidth:)` grows to the full maximum,
/// and a `Text` that wraps reports the full width it was offered, not the width of its
/// longest line. Both left a big empty area on the left of the card. So the card
/// measures its lines itself (`TextFit`) and sets its width to the result.
struct OverlayView: View {
    @EnvironmentObject private var lyrics: LyricsController
    @EnvironmentObject private var settings: OverlaySettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let spacing: CGFloat = 4
    /// A long line wraps instead of being cut off; four lines is the most a card holds.
    static let maxLinesPerRow = 4
    /// The upcoming line is drawn at full size and scaled down, so when it becomes the
    /// current line it grows smoothly into place (like Apple Music's lyrics view)
    /// instead of swapping fonts.
    static let nextScale: CGFloat = 0.78

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if shouldShow {
                card
                    .transition(reduceMotion ? .opacity : Self.cardTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(OverlayMetrics.margin)
        .animation(shouldShow ? Motion.appear : Motion.disappear, value: shouldShow)
    }

    /// With "Hide when there are no lyrics" on, it also stays hidden for a song with no
    /// lyrics and comes back as soon as one with lyrics plays.
    /// With auto-hide on, the card blurs away a moment after Music pauses, stops or
    /// quits, and comes back the moment it plays. Until the first song after launch
    /// it shows "Waiting for Apple Music" so you can see the app is running.
    private var shouldShow: Bool {
        guard settings.isVisible else { return false }
        // A Cider API problem or missing permission stays on screen so you know why
        // nothing shows.
        if lyrics.activeSourceID == "cider" {
            if lyrics.ciderError != nil { return true }
        } else if lyrics.needsPermission {
            return true
        }
        // No lyrics for this song: get out of the way until one with lyrics plays.
        if settings.hideWhenNoLyrics, lyrics.track != nil, lyrics.status.hidesCardWithoutLyrics {
            return false
        }
        // Unsynced lyrics with guessed line timing: don't show a guess.
        if settings.hideWhenApproximateTiming, lyrics.track != nil, lyrics.status.hasApproximateTiming {
            return false
        }
        if !settings.autoHideWhenPaused { return true }
        if !lyrics.hasSeenTrack { return true }
        return !lyrics.isIdle
    }

    private static let cardTransition = AnyTransition.modifier(
        active: LineEffect(opacity: 0, blur: 12, offsetY: -6, scale: 0.92, anchor: .topTrailing),
        identity: LineEffect(opacity: 1, blur: 0, offsetY: 0, scale: 1, anchor: .topTrailing)
    )

    // MARK: Card

    private var card: some View {
        Group {
            if lyrics.lines.isEmpty {
                statusContent
            } else {
                lyricsContent
            }
        }
        .modifier(CardChrome(style: settings.style, colorScheme: colorScheme))
        .animation(Motion.card, value: settings.textSize)
        .animation(Motion.card, value: settings.showNextLine)
        .animation(Motion.card, value: settings.style)
    }

    private var lineTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        // The old line drifts up, blurs and fades; the new one rises in from below,
        // coming into focus. Both ride the same spring as the card's resize.
        return .asymmetric(
            insertion: .modifier(
                active: LineEffect(opacity: 0, blur: 10, offsetY: 14, scale: 0.96, anchor: .trailing),
                identity: LineEffect(opacity: 1, blur: 0, offsetY: 0, scale: 1, anchor: .trailing)
            ),
            removal: .modifier(
                active: LineEffect(opacity: 0, blur: 10, offsetY: -16, scale: 0.94, anchor: .trailing),
                identity: LineEffect(opacity: 1, blur: 0, offsetY: 0, scale: 1, anchor: .trailing)
            )
        )
    }

    // MARK: Lyrics

    private struct Row: Identifiable {
        let id: String
        /// nil means a gap: before the first line, or an empty line in an instrumental break.
        let text: String?
        let isCurrent: Bool
    }

    private var rows: [Row] {
        let key = lyrics.track?.key ?? ""
        let current = lyrics.currentIndex ?? -1
        func text(at index: Int) -> String? {
            guard index >= 0, index < lyrics.lines.count else { return nil }
            let value = lyrics.lines[index].text
            return value.isEmpty ? nil : value
        }
        var result = [Row(id: "\(key)#\(current)", text: text(at: current), isCurrent: true)]
        let next = current + 1
        if settings.showNextLine, next < lyrics.lines.count, let nextText = text(at: next) {
            result.append(Row(id: "\(key)#\(next)", text: nextText, isCurrent: false))
        }
        return result
    }

    private var lyricsContent: some View {
        let font = NSFont.systemFont(ofSize: settings.textSize.current, weight: .bold)
        let rows = rows
        let maxWidth = OverlayMetrics.maxTextWidth
        let dotsWidth = BreathingDots.width(for: font.pointSize)
        let widths = rows.map { row -> CGFloat in
            guard let text = row.text else { return dotsWidth }
            let scale = row.isCurrent ? 1 : Self.nextScale
            return TextFit.fittedWidth(text, font: font, maxWidth: maxWidth / scale, maxLines: Self.maxLinesPerRow) * scale
        }
        var footnoteWidth: CGFloat = 0
        let footnoteFont = NSFont.systemFont(ofSize: 10, weight: .medium)
        if let note = lyrics.footnote {
            footnoteWidth = TextFit.fittedWidth(note, font: footnoteFont, maxWidth: maxWidth, maxLines: 1)
        }
        let width = min(maxWidth, ceil(max(widths.max() ?? 0, footnoteWidth)) + 2)

        return VStack(alignment: .trailing, spacing: Self.spacing) {
            ForEach(rows) { row in
                rowView(row, font: font, width: width)
                    .transition(lineTransition)
            }
            if let note = lyrics.footnote {
                Text(note)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .frame(width: width, alignment: .trailing)
                    .transition(.opacity)
            }
        }
        .frame(width: width, alignment: .trailing)
    }

    private func rowView(_ row: Row, font: NSFont, width: CGFloat) -> some View {
        let scale = row.isCurrent ? 1 : Self.nextScale
        // Laid out at full size in a wider box, then scaled down, so its line breaks
        // stay the same when it grows into the current line.
        let layoutWidth = width / scale
        let height: CGFloat = {
            guard let text = row.text else { return TextFit.lineHeight(font) }
            return TextFit.height(text, font: font, width: layoutWidth, maxLines: Self.maxLinesPerRow)
        }()

        return Group {
            if let text = row.text {
                Text(text)
                    .font(.system(size: font.pointSize, weight: .bold))
                    .multilineTextAlignment(.trailing)
                    .lineLimit(Self.maxLinesPerRow)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                BreathingDots(size: font.pointSize)
            }
        }
        .foregroundStyle(.primary)
        .frame(width: layoutWidth, height: height, alignment: .trailing)
        .scaleEffect(scale, anchor: .topTrailing)
        .frame(width: width, height: height * scale, alignment: .topTrailing)
        .opacity(row.isCurrent ? 1 : 0.42)
        .blur(radius: row.isCurrent || reduceMotion ? 0 : 0.4)
        .modifier(GeometryGroupIfAvailable())
    }

    // MARK: Status messages

    private var statusContent: some View {
        let size = settings.textSize
        let message = lyrics.placeholder
        let detail = message.detail.flatMap { $0.isEmpty ? nil : $0 }
        let titleFont = NSFont.systemFont(ofSize: size.current, weight: .semibold)
        let detailFont = NSFont.systemFont(ofSize: size.next, weight: .regular)
        var pieces: [(String, NSFont, Int)] = [(message.title, titleFont, 2)]
        if let detail { pieces.append((detail, detailFont, 2)) }
        let width = TextFit.cardWidth(for: pieces, maxWidth: OverlayMetrics.maxTextWidth)

        return ZStack(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(message.title)
                    .font(.system(size: size.current, weight: .semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
                    .frame(width: width, alignment: .trailing)
                if let detail {
                    Text(detail)
                        .font(.system(size: size.next))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .frame(width: width, alignment: .trailing)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .id("status-\(message.title)-\(detail ?? "")")
            .transition(lineTransition)
        }
        .frame(width: width, alignment: .trailing)
    }
}

/// The springs the whole overlay moves on. Springs (not ease-in-out curves) are what
/// make Apple's UI feel physical: they start fast, settle gently, and pick up mid-flight
/// if a new change arrives instead of restarting.
enum Motion {
    /// Next lyric line: a soft, unhurried glide with no visible bounce.
    static let line = Animation.spring(response: 0.62, dampingFraction: 0.9)
    /// Seeking several lines at once.
    static let jump = Animation.smooth(duration: 0.32)
    /// Card resizing for settings changes.
    static let card = Animation.spring(response: 0.5, dampingFraction: 0.86)
    /// Card appearing when music plays: a touch of life.
    static let appear = Animation.spring(response: 0.45, dampingFraction: 0.78)
    /// Card leaving on pause: quick and quiet.
    static let disappear = Animation.smooth(duration: 0.35)
}

/// Opacity + blur + lift + scale in one modifier, so a transition can animate all four.
struct LineEffect: ViewModifier {
    let opacity: Double
    let blur: CGFloat
    let offsetY: CGFloat
    let scale: CGFloat
    let anchor: UnitPoint

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: anchor)
            .offset(y: offsetY)
            .blur(radius: blur)
            .opacity(opacity)
    }
}

/// Three softly pulsing dots for gaps in the lyrics (intros, instrumental breaks).
struct BreathingDots: View {
    let size: CGFloat

    static func width(for size: CGFloat) -> CGFloat {
        size * (3 * 0.34 + 2 * 0.3)
    }

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: size * 0.3) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = (sin(t * 2.6 - Double(i) * 0.7) + 1) / 2
                    Circle()
                        .frame(width: size * 0.34, height: size * 0.34)
                        .scaleEffect(0.72 + 0.32 * phase)
                        .opacity(0.3 + 0.7 * phase)
                }
            }
        }
        .frame(width: Self.width(for: size), alignment: .trailing)
        .accessibilityLabel("Instrumental")
    }
}

/// Padding, background and text colour shared by every state of the card.
private struct CardChrome: ViewModifier {
    let style: OverlaySettings.Style
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, OverlayMetrics.horizontalPadding)
            .padding(.vertical, OverlayMetrics.verticalPadding)
            // While the card shrinks, a longer outgoing line can't spill past its edge.
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .modifier(CardBackground(style: style))
            // Text Only has no card behind it, so use light text on any wallpaper.
            .environment(\.colorScheme, style == .clear ? .dark : colorScheme)
    }
}

/// Sizes shared by the card and its panel.
enum OverlayMetrics {
    /// Longest a line gets before it wraps onto more lines.
    static let maxTextWidth: CGFloat = 380
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 10
    /// Room around the card inside the panel.
    static let margin: CGFloat = 8
}

/// Measures text the way the card draws it (same system font, same wrapping),
/// so the card can be exactly as wide as its longest line.
enum TextFit {
    /// The card's text width: the widest of its pieces, each at its narrowest neat fit.
    static func cardWidth(for pieces: [(String, NSFont, Int)], maxWidth: CGFloat) -> CGFloat {
        let widest = pieces.map { fittedWidth($0.0, font: $0.1, maxWidth: maxWidth, maxLines: $0.2) }.max() ?? 0
        // A couple of points of slack so SwiftUI never wraps a word that TextKit fit.
        return min(maxWidth, ceil(widest) + 2)
    }

    /// One line: its own width, up to `maxWidth`.
    /// Wrapped: the narrowest width that keeps the same number of lines, so a long
    /// lyric splits into even lines instead of one long line and a short leftover.
    /// Measurements are cached: the card asks for the same lines many times while it
    /// animates, and TextKit measuring on every redraw is what made frames drop.
    private static var widthCache: [String: CGFloat] = [:]
    private static var heightCache: [String: CGFloat] = [:]

    private static func cacheKey(_ text: String, _ font: NSFont, _ width: CGFloat, _ maxLines: Int) -> String {
        "\(font.fontName)|\(font.pointSize)|\(width)|\(maxLines)|\(text)"
    }

    static func fittedWidth(_ text: String, font: NSFont, maxWidth: CGFloat, maxLines: Int) -> CGFloat {
        let key = cacheKey(text, font, maxWidth, maxLines)
        if let cached = widthCache[key] { return cached }
        let value = measureFittedWidth(text, font: font, maxWidth: maxWidth, maxLines: maxLines)
        if widthCache.count > 500 { widthCache.removeAll() }
        widthCache[key] = value
        return value
    }

    private static func measureFittedWidth(_ text: String, font: NSFont, maxWidth: CGFloat, maxLines: Int) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let natural = size(text, font: font, width: .greatestFiniteMagnitude).width
        if natural <= maxWidth { return natural }
        if maxLines <= 1 { return maxWidth }

        let linesAtMax = lineCount(text, font: font, width: maxWidth)
        // Too long for the lines allowed: it's cut off with "…" at the full width anyway.
        guard linesAtMax <= maxLines else { return maxWidth }

        var low = max(natural / CGFloat(linesAtMax) - 1, 1)
        var high = maxWidth
        for _ in 0..<14 {
            let mid = (low + high) / 2
            if lineCount(text, font: font, width: mid) <= linesAtMax {
                high = mid
            } else {
                low = mid
            }
        }
        // The width the wrapped lines actually use at that point.
        return min(maxWidth, size(text, font: font, width: high).width)
    }

    /// Height of the text at `width`, up to `maxLines` lines.
    static func height(_ text: String, font: NSFont, width: CGFloat, maxLines: Int) -> CGFloat {
        let key = cacheKey(text, font, width, maxLines)
        if let cached = heightCache[key] { return cached }
        let lines = min(lineCount(text, font: font, width: width), maxLines)
        let value = ceil(CGFloat(lines) * lineHeight(font))
        if heightCache.count > 500 { heightCache.removeAll() }
        heightCache[key] = value
        return value
    }

    static func lineCount(_ text: String, font: NSFont, width: CGFloat) -> Int {
        let height = size(text, font: font, width: width).height
        return max(1, Int((height / lineHeight(font)).rounded()))
    }

    static func lineHeight(_ font: NSFont) -> CGFloat {
        font.ascender - font.descender + font.leading
    }

    static func size(_ text: String, font: NSFont, width: CGFloat) -> CGSize {
        let string = NSAttributedString(string: text, attributes: [.font: font])
        let rect = string.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }
}

private extension Font.Weight {
    init(_ weight: NSFont.Weight) {
        switch weight {
        case .semibold: self = .semibold
        case .medium: self = .medium
        case .bold: self = .bold
        default: self = .regular
        }
    }
}

/// The original card's look: Liquid Glass on macOS 26 Tahoe, frosted material on
/// older systems, or bare text with a soft shadow.
private struct CardBackground: ViewModifier {
    let style: OverlaySettings.Style

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    func body(content: Content) -> some View {
        switch style {
        case .glass:
            glass(content)
        case .frosted:
            content.background(.ultraThinMaterial, in: shape)
        case .clear:
            content.shadow(color: .black.opacity(0.6), radius: 3, x: 0, y: 1)
        }
    }

    @ViewBuilder
    private func glass(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
        #else
        content.background(.ultraThinMaterial, in: shape)
        #endif
    }
}

/// `geometryGroup()` keeps each line's scale and blur moving as one unit. It's macOS 14+,
/// and the app still supports macOS 13, where lines simply animate without it.
private struct GeometryGroupIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.geometryGroup()
        } else {
            content
        }
    }
}
