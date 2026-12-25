import SwiftUI
import WidgetKit

/// A stop's departures as they are drawn at one moment: the widget's entry, and what Siri shows.
nonisolated struct BoardShown: Hashable, Sendable {
    var name: String
    var rows: [OutsideDeparture]
    /// "As of 09:41".
    var status: String
    /// In place of the rows.
    var empty: String?
    var words: OutsideWords
    /// What a tap opens; nil: the app as it is.
    var link: OutsideLink?
    /// The stop is the one opened last, not one chosen to be shown: its name is hidden while the iPhone is locked.
    var isPrivate = false
    /// More rows than any picture has room for are not carried along.
    static let mostRows = 11

    init(stop: OutsideStop?, board: KeptBoard?, words: OutsideWords, now: Date, isPrivate: Bool = false) {
        self.words = words
        self.isPrivate = isPrivate && stop != nil
        link = stop?.link
        name = stop?.name ?? words.departures
        rows = Array((board?.upcoming(now) ?? []).prefix(Self.mostRows))
        status = board?.status(words) ?? ""
        empty = !rows.isEmpty ? nil : stop == nil ? words.noStop : board.map { $0.empty(words) } ?? ""
    }
}

/// A line's badge, as `LineBadge` in the app. Where iOS draws the widget in one colour (tinted, clear, the Lock Screen, StandBy at night) a
/// filled badge would hide its own number: it is an outline there.
struct BoardBadge: View {
    let line: ShownLine
    var font = Font.caption.weight(.bold)
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = LineColors.color(for: line), shape = RoundedRectangle(cornerRadius: 5, style: .continuous), isFull = mode == .fullColor
        let edge = scheme == .dark ? c.darkEdge : c.edge
        Text(verbatim: line.label.isEmpty ? "?" : line.label)
            .font(font)
            .foregroundStyle(isFull ? AnyShapeStyle(Color(hex: c.fg)) : AnyShapeStyle(.primary))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background { if isFull { shape.fill(Color(hex: c.bg)) } }
            .overlay { if !isFull { shape.strokeBorder(.primary.opacity(0.55), lineWidth: 1) } else if let edge { shape.strokeBorder(Color(hex: edge), lineWidth: 1) } }
    }
}

/// "+3", "Cancelled": in red where there is colour, and always in words.
private struct BoardNews: View {
    let departure: OutsideDeparture
    let words: OutsideWords
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.layoutDirection) private var direction
    var body: some View {
        if departure.cancelled { Text(verbatim: words.cancelled).foregroundStyle(mode.alert) }
        else if departure.late > 0 { Text(verbatim: SignedNumber.text(departure.late, isRightToLeft: direction == .rightToLeft)).monospacedDigit().foregroundStyle(mode.alert) }
    }
}

private extension WidgetRenderingMode {
    /// Red, where the widget has colours.
    var alert: AnyShapeStyle { self == .fullColor ? AnyShapeStyle(Palette.alert) : AnyShapeStyle(.primary) }
}

/// The platform in a grey field; one that has changed in red with a sign.
private struct BoardPlatform: View {
    let departure: OutsideDeparture
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        if let p = departure.platform {
            let isNew = departure.planned != nil, isFull = mode == .fullColor
            HStack(spacing: 2) {
                if isNew { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small) }
                Text(verbatim: p).monospacedDigit().lineLimit(1)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(isNew ? mode.alert : AnyShapeStyle(.primary))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(isNew && isFull ? AnyShapeStyle(Palette.alert.opacity(0.12)) : AnyShapeStyle(.primary.opacity(isFull ? 0.08 : 0.16)), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
        }
    }
}

/// "12:04  S7  Rapperswil  +3  [7]"
struct BoardRow: View {
    let departure: OutsideDeparture
    let words: OutsideWords
    /// ("IC 61" fits, so that the destinations stand below each other)
    @ScaledMetric(relativeTo: .caption) private var badge = 42.0

    var body: some View {
        let d = departure
        HStack(spacing: 8) {
            Text(verbatim: d.time).font(.subheadline.weight(.semibold).monospacedDigit()).strikethrough(d.cancelled)
            BoardBadge(line: d.line).frame(minWidth: badge, alignment: .leading)
            Text(verbatim: d.to).font(.subheadline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            BoardNews(departure: d, words: words).font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
            BoardPlatform(departure: d)
        }
        .foregroundStyle(d.cancelled ? .secondary : .primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: d.spoken(words)))
    }
}

/// The same in two lines, for the small widget.
private struct BoardShortRow: View {
    let departure: OutsideDeparture
    let words: OutsideWords
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let d = departure
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                BoardBadge(line: d.line, font: .caption2.weight(.bold))
                Spacer(minLength: 0)
                if !d.cancelled { BoardNews(departure: d, words: words).font(.caption2.weight(.semibold)) }
                Text(verbatim: d.time).font(.subheadline.weight(.semibold).monospacedDigit()).strikethrough(d.cancelled)
            }
            HStack(spacing: 5) {
                Text(verbatim: d.to).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if d.cancelled { BoardNews(departure: d, words: words).lineLimit(1).fixedSize() }
                else if let p = d.platform {
                    HStack(spacing: 1) {
                        if d.planned != nil { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small) }
                        Text(verbatim: p).monospacedDigit().fontWeight(.semibold)
                    }
                    .foregroundStyle(d.planned == nil ? AnyShapeStyle(.primary) : mode.alert)
                    .fixedSize()
                }
            }
            .font(.caption)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: d.spoken(words)))
    }
}

/// The Home Screen sizes: the stop, how old it is, and as many whole departures as fit.
struct BoardHomeView: View {
    let shown: BoardShown
    let isSmall: Bool
    /// The most departures it takes.
    let most: Int

    var body: some View {
        VStack(alignment: .leading, spacing: isSmall ? 6 : 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: shown.name).font(.headline).lineLimit(1).minimumScaleFactor(0.85).widgetAccentable().privacySensitive(shown.isPrivate)
                Spacer(minLength: 0)
                if !isSmall {
                    Text(verbatim: shown.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if shown.link != nil {
                        // (44 pt to tap, without the row growing for it)
                        Button(intent: RefreshBoardIntent()) {
                            Image(systemName: "arrow.clockwise").font(.caption.weight(.semibold)).foregroundStyle(Palette.accentInk).frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(-15)
                        .accessibilityLabel(Text(verbatim: shown.words.refresh))
                    }
                }
            }
            if let empty = shown.empty {
                Text(verbatim: empty).font(isSmall ? .caption : .subheadline).foregroundStyle(.secondary).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                // (a departure cut in half is left out)
                ViewThatFits(in: .vertical) {
                    ForEach((1...max(1, min(most, shown.rows.count))).reversed(), id: \.self) { rows($0) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if isSmall, !shown.status.isEmpty { Text(verbatim: shown.status).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7) }
        }
    }

    private func rows(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: isSmall ? 6 : 7) {
            ForEach(Array(shown.rows.prefix(n).enumerated()), id: \.offset) { _, d in
                if isSmall { BoardShortRow(departure: d, words: shown.words) } else { BoardRow(departure: d, words: shown.words) }
            }
        }
    }
}

/// The Lock Screen: the next one in a circle or beside the clock, two with their stop in the rectangle.
struct BoardCircle: View {
    let shown: BoardShown
    @Environment(\.redactionReasons) private var hidden
    var body: some View {
        if let d = shown.rows.first(where: { !$0.cancelled }) {
            VStack(spacing: 0) {
                Text(verbatim: d.line.label).font(.system(.headline, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6).widgetAccentable()
                Text(verbatim: d.time).font(.caption2.weight(.medium).monospacedDigit())
            }
            .padding(5)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: shown.isPrivate && hidden.contains(.privacy) ? d.spoken(shown.words) : "\(shown.name), \(d.spoken(shown.words))"))
        } else {
            Image(systemName: "tram").font(.title3).accessibilityLabel(Text(verbatim: shown.empty ?? shown.name))
        }
    }
}

struct BoardRectangle: View {
    let shown: BoardShown
    @Environment(\.layoutDirection) private var direction
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: shown.name).font(.headline).lineLimit(1).widgetAccentable().privacySensitive(shown.isPrivate)
            if let empty = shown.empty { Text(verbatim: empty).font(.caption).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.8) }
            ForEach(Array(shown.rows.prefix(2).enumerated()), id: \.offset) { _, d in
                HStack(spacing: 4) {
                    Text(verbatim: d.time).monospacedDigit().strikethrough(d.cancelled)
                    Text(verbatim: d.line.label).fontWeight(.bold).fixedSize()
                    Text(verbatim: d.cancelled ? shown.words.cancelled : d.to).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if d.late > 0, !d.cancelled { Text(verbatim: SignedNumber.text(d.late, isRightToLeft: direction == .rightToLeft)).fixedSize() }
                    if let p = d.platform, !d.cancelled {
                        HStack(spacing: 1) {
                            if d.planned != nil { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small) }
                            Text(verbatim: p).fontWeight(.semibold)
                        }
                        .fixedSize()
                    }
                }
                .font(.footnote)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: d.spoken(shown.words)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One line beside the date: "S7 12:04 Rapperswil".
struct BoardLine: View {
    let shown: BoardShown
    var body: some View {
        if let d = shown.rows.first(where: { !$0.cancelled }) { Label { Text(verbatim: "\(d.line.label) \(d.time) \(d.to)") } icon: { Image(systemName: "tram") } }
        else { Label { Text(verbatim: shown.name).privacySensitive(shown.isPrivate) } icon: { Image(systemName: "tram") } }
    }
}

/// The answer to "Next departures" in Siri and Shortcuts.
struct BoardSnippet: View {
    let shown: BoardShown
    var isRightToLeft = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: shown.name).font(.headline)
            if let empty = shown.empty { Text(verbatim: empty).foregroundStyle(.secondary) }
            ForEach(Array(shown.rows.prefix(5).enumerated()), id: \.offset) { _, d in BoardRow(departure: d, words: shown.words) }
            Text(verbatim: shown.status).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
    }
}

nonisolated extension BoardShown {
    /// A board for the widget gallery and the pictures: Bern, from now on.
    static func sample(now: Date, words: OutsideWords, isOffline: Bool = false) -> BoardShown {
        // (as `SwissTime.seconds`, which the widgets do not have)
        func seconds(_ t: Double) -> UInt32 { t >= 0 ? UInt32(min(t, Double(UInt32.max))) : 0 }
        func d(_ min: Double, _ cat: String, _ n: String, _ to: String, _ p: String?, late: Double = 0, planned: String? = nil, off: Bool = false, op: String = "") -> OutsideDeparture {
            let t = now.timeIntervalSince1970 + min * 60
            return OutsideDeparture(dep: seconds(t + late * 60), aimed: seconds(t), live: true, cancelled: off, category: cat, number: n, operator: op, to: to, platform: p, planned: planned, kind: .platform)
        }
        let all = [
            d(2, "S", "3", "Belp", "12", op: "BLS AG (bls)"), d(4, "IC", "1", "St. Gallen", "5", late: 3), d(6, "RE", "1", "Lausanne", "9", planned: "7"), d(9, "S", "7", "Worb Dorf", "21", op: "RBS"),
            d(11, "IR", "17", "Zürich HB", "3", off: true), d(14, "IC", "61", "Interlaken Ost", "7"), d(16, "S", "1", "Thun", "11"), d(19, "S", "2", "Langnau i.E.", "10"),
            d(22, "IC", "8", "Brig", "6"), d(26, "IR", "65", "Biel/Bienne", "8"), d(30, "S", "31", "Münchenbuchsee", "12"), d(34, "IC", "6", "Basel SBB", "4"),
        ]
        let board = KeptBoard(departures: all, at: now.addingTimeInterval(isOffline ? -1500 : 0), tried: now, fails: isOffline ? 2 : 0, isOffline: isOffline)
        return BoardShown(stop: OutsideStop(uic: "8507000", name: "Bern"), board: board, words: words, now: now)
    }
}
