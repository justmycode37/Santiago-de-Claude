import SwiftUI

// The small pieces the journey screens share: a line that wraps, a journey's chain of badges, a platform's sign, a delay.

/// Puts its views side by side and goes on in the next line where one is full, as words do.
struct WrapLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [(
        items: [(index: Int, size: CGSize)],
        width: CGFloat,
        height: CGFloat
    )] {
        let sizes = subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            return size.width > width + LineBreaks.slack ? view.sizeThatFits(ProposedViewSize(
                width: width,
                height: nil
            )) : size
        }
        return LineBreaks.lines(sizes.map { Double($0.width) }, spacing: spacing, in: width).map { line in
            (
                line.map { ($0, sizes[$0]) },
                line.reduce(spacing * CGFloat(line.count - 1)) { $0 + sizes[$1].width },
                line.map { sizes[$0].height }.max() ?? 0
            )
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let all = lines(proposal.width ?? .infinity, subviews)
        return CGSize(
            width: all.map(\.width).max() ?? 0,
            height: all.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, all.count - 1))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            var x = bounds.minX
            for item in line.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (line.height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }
}

/// A journey's lines, its longer walks and its via, one after the other: on one line while they fit, closer together and without the minutes of
/// the shortest walks where they would not, else on as many lines as it takes.
struct JourneyChainView: View {
    let chain: JourneyChain
    private static let gap: CGFloat = 4, narrow: CGFloat = 2

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(Self.gap)
            line(Self.narrow)
            line(Self.narrow, quiet: chain.quietWalks(1))
            line(Self.narrow, quiet: chain.quietWalks(2))
            WrapLayout(spacing: Self.gap, lineSpacing: 5) { legs(Self.gap) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: chain.spoken))
    }

    private func line(_ gap: CGFloat,
                      quiet: Set<Int> = []) -> some View
    {
        HStack(spacing: gap) { legs(gap, quiet: quiet) }.lineLimit(1).fixedSize(
        )
    }

    @ViewBuilder private func legs(_ gap: CGFloat, quiet: Set<Int> = []) -> some View {
        ForEach(Array(chain.items.enumerated()), id: \.offset) { n, item in
            // (the arrow belongs to what is before it: a new line begins with a badge or a name)
            HStack(spacing: gap) {
                part(item, isQuiet: quiet.contains(n))
                if n < chain.items
                    .count -
                    1 { Image(systemName: "chevron.compact.forward").font(.caption).foregroundStyle(.tertiary) }
            }
        }
        if chain
            .more >
            0
        {
            Text(verbatim: SwissTime.shortDelay(chain.more)).font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func part(_ item: JourneyChain.Item, isQuiet: Bool) -> some View {
        switch item {
        case .ride(let line): LineBadge(line)
        case .walk(let minutes, let over):
            HStack(spacing: 1) {
                Image(systemName: "figure.walk")
                if !isQuiet { Text(verbatim: "\(minutes)").monospacedDigit() }
            }
            .font(.subheadline.weight(over ? .semibold : .regular))
            .foregroundStyle(over ? Palette.warn : .secondary)
        case .via(let name, let seated):
            Label { Text(verbatim: name).lineLimit(1) } icon: {
                Image(systemName: seated ? "smallcircle.filled.circle" : "mappin.and.ellipse")
            }
            .labelStyle(TightLabel())
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }
}

/// Icon and words closer together than the system's label.
struct TightLabel: LabelStyle {
    var spacing: CGFloat = 4
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
            configuration.icon.imageScale(.small); configuration.title
        }
    }
}

/// The platform, bay or pier in plain words, its number strong: "Pl. 7", "Bay B"; with a warning where it is another one than planned.
struct PlatformSign: View {
    let platform: QuayInfo
    /// "Platform 7 A–D" rather than "Pl. 7".
    var full = false
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if !platform.label.isEmpty {
            HStack(spacing: 4) {
                if platform.planned != nil { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small) }
                Text(
                    "\(Text(verbatim: full ? platform.word : platform.short)) \(Text(verbatim: platform.label + (full && !platform.sectors.isEmpty ? " \(platform.sectors)" : "")).fontWeight(.bold))"
                )
            }
            .monospacedDigit()
            .foregroundStyle(platform.planned == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.alert))
            .lineLimit(size.isAccessibilitySize ? 2 : 1)
            .fixedSize(horizontal: !size.isAccessibilitySize, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: platform.spoken ?? ""))
        }
    }
}

/// "+3 min" in red, or "−1 min" quietly.
struct DelayText: View {
    let minutes: Int

    var body: some View {
        if minutes != 0 {
            Text(verbatim: SwissTime.delay(minutes))
                .fontWeight(.semibold)
                .monospacedDigit()
                .lineLimit(1).fixedSize()
                .foregroundStyle(minutes > 0 ? Palette.alert : .secondary)
                .accessibilityLabel(Text(verbatim: SheetTime.spoken(late: minutes) ?? ""))
        }
    }
}

/// "Share journey" and "Save journey" in a menu.
struct JourneyKeepItems: View {
    let journey: Journey
    @Binding var share: JourneySharing.Share?

    @Environment(JourneyStore.self) private var store

    var body: some View {
        Button("Share journey", systemImage: "square.and.arrow.up") { share = .init { await store.share(journey) } }
            .disabled(share != nil)
        if let saved = store.isSaved(journey) {
            Button(
                saved ? "Remove from saved journeys" : "Save journey",
                systemImage: saved ? "bookmark.slash" : "bookmark"
            ) { store.toggleSaved(journey) }
        }
    }
}

/// "less exposure to the weather", "3 min to spare", a warning: an icon and a line that may wrap.
struct QuietLine: View {
    let text: Text
    var symbol: String?
    var color: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).imageScale(.small).frame(minWidth: 16).accessibilityHidden(true) }
            text.fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
    }
}

/// Above the connections where "Precise Location" is off (`AppModel.isStartRough`): what that means for the start, and both ways out.
struct RoughStartNote: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            QuietLine(
                text: Text("Precise location is off: your start may be a few kilometres off."),
                symbol: "location.slash",
                color: Palette.warn
            )
            WrapLayout(spacing: 8, lineSpacing: 8) {
                Button("Use exact location") { app.location.askForPrecise(to: .plan) }.buttonStyle(.chip())
                Button("Choose a start") { app.tripSheet = .end(.from) }.buttonStyle(.chip())
            }
        }
        .padding(.vertical, 10)
    }
}

extension ChangeSpare.Level {
    var color: Color? { self == .missed ? Palette.alert : self == .tight ? Palette.warn : nil }
}

extension StepNote.Icon {
    var symbol: String {
        switch self {
        case .alert: return "exclamationmark.triangle.fill"
        case .info: return "info.circle"
        case .clock: return "clock"
        case .shelter: return "umbrella"
        case .temperature: return "thermometer.medium"
        case .stay: return "mappin.and.ellipse"
        case .join: return "person.2.fill"
        }
    }
}

/// A note under a step, with the badge, name and time that belong to it.
struct StepNoteView: View {
    let note: StepNote

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let icon = note
                .icon
            { Image(systemName: icon.symbol).imageScale(.small).frame(minWidth: 16).accessibilityHidden(true)
            }
            WrapLayout(spacing: 5, lineSpacing: 2) {
                if note.isOperators { OperatorText(text: note.text) } else { Text(verbatim: note.text).fixedSize(
                    horizontal: false,
                    vertical: true
                ) }
                if let line = note.line { LineBadge(line, compact: true) }
                if let name = note.name { Text(verbatim: name).fontWeight(.semibold).fixedSize(
                    horizontal: false,
                    vertical: true
                ) }
                if let time = note.time { Text(verbatim: time).monospacedDigit() }
            }
        }
        .font(.subheadline)
        .foregroundStyle(note.warning ? AnyShapeStyle(Palette.warn) : AnyShapeStyle(.secondary))
        .accessibilityElement(children: note.isOperators ? .contain : .combine)
    }
}

/// The time to spare at a change, or that it is missed.
struct SpareLineView: View {
    let spare: SpareLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: spare.level == .ok ? "checkmark.circle" : "exclamationmark.triangle.fill")
                .imageScale(.small).frame(minWidth: 16).accessibilityHidden(true)
            Text("\(Text(verbatim: spare.text).fontWeight(.semibold))\(spare.note.map { " — \($0)" } ?? "")")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(spare.level.color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
        .accessibilityElement(children: .combine)
    }
}
