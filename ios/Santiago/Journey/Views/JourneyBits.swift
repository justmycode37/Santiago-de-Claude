import SwiftUI

// The small pieces the journey screens share: a line that wraps, a journey's chain of badges, a platform's sign, a delay.

extension View {
    /// Words in a journey's sheet (`.kj`): their lines are a quarter higher than the letters.
    func sheetType(_ size: CGFloat, _ weight: Int = 400, tracking: CGFloat = 0) -> some View { type(size, weight, line: size * 1.25, tracking: tracking) }
}

extension View {
    /// The map is fitted again once the sheet has come to rest at another height that leaves some of it free (`setDetent` of src/app/sheet.ts), unless
    /// something else has the map by then.
    func refitsMap(_ fit: @escaping () -> Void) -> some View { modifier(MapRefit(fit: fit)) }
}

private struct MapRefit: ViewModifier {
    let fit: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var vehicles: LiveVehiclesStore?
    @Environment(\.route) private var route

    func body(content: Content) -> some View {
        content.onChange(of: app.detent) { _, d in
            guard d != .full, app.isLookedAt(route, search) else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(320))
                if app.detent == d, vehicles?.ride == nil, app.isLookedAt(route, search) { fit() }
            }
        }
    }
}

/// Puts its views side by side and goes on in the next line where one is full, as words do.
struct WrapLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6
    /// Over the whole width, the room that is left between them (`justify-content: space-between`).
    var isSpread = false
    /// The last one stands at the end, also alone in its line (`margin-inline-start: auto`).
    var endsLast = false

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [(items: [(index: Int, size: CGSize)], width: CGFloat, height: CGFloat)] {
        let sizes = subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            return size.width > width + LineBreaks.slack ? view.sizeThatFits(ProposedViewSize(width: width, height: nil)) : size
        }
        return LineBreaks.lines(sizes.map { Double($0.width) }, spacing: spacing, in: width).map { line in
            (line.map { ($0, sizes[$0]) }, line.reduce(spacing * CGFloat(line.count - 1)) { $0 + sizes[$1].width }, line.map { sizes[$0].height }.max() ?? 0)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let all = lines(proposal.width ?? .infinity, subviews), widest = all.map(\.width).max() ?? 0
        return CGSize(width: isSpread ? max(widest, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0) : widest,
                      height: all.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, all.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            let left = isSpread ? max(0, bounds.width - line.width) : 0, between = line.items.count > 1 ? left / CGFloat(line.items.count - 1) : 0
            var x = bounds.minX + (endsLast && line.items.count == 1 && line.items[0].index == subviews.count - 1 && subviews.count > 1 ? left : 0)
            for item in line.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (line.height - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing + between
            }
            y += line.height + lineSpacing
        }
    }
}

/// A journey's lines, its longer walks and its via, one after the other (`.chain`): in the list on as many lines as it takes, in the head
/// of a journey on one that fades out at its end.
struct JourneyChainView: View {
    let chain: JourneyChain
    var isTitle = false

    var body: some View {
        Group {
            if isTitle {
                HStack(spacing: 4) { legs }.fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .mask { HStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28) } }
            } else {
                WrapLayout(spacing: 3, lineSpacing: 3) { legs }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: chain.spoken))
    }

    @ViewBuilder private var legs: some View {
        ForEach(Array(chain.items.enumerated()), id: \.offset) { n, item in
            if n > 0, !item.isSeated { Icon(WebIcon.K.right, size: 12).foregroundStyle(Palette.ink3) }
            switch item {
            case .ride(let line): LineBadge(line, size: .route, hasIcon: line.needsIcon)
            case .walk(let minutes, let over): WalkMinutes(text: "\(minutes)", isOver: over, isQuiet: !isTitle)
            case .via: Circle().fill(Palette.sun).overlay { Circle().strokeBorder(Palette.ink, lineWidth: 3) }.frame(width: 12, height: 12)
            }
        }
        if chain.more > 0 { Text(verbatim: "+\(chain.more)").sheetType(12).foregroundStyle(Palette.ink2) }
    }
}

private extension JourneyChain.Item {
    var isSeated: Bool { if case .via(_, true) = self { true } else { false } }
}

/// A walk of so many minutes among the lines (`.chain-walk`).
struct WalkMinutes: View {
    let text: String
    /// Longer than the longest walk of the settings.
    var isOver = false
    /// In the list: larger, and without a ground.
    var isQuiet = false

    var body: some View {
        HStack(spacing: 1) { Icon(WebIcon.K.walk, size: 14); Text(verbatim: text).type(isQuiet ? 14 : 12, 700).monospacedDigit() }
            .foregroundStyle(isOver ? Palette.warn : Palette.ink)
            .padding(.leading, isQuiet ? 0 : 3).padding(.trailing, isQuiet ? 0 : 5)
            .frame(minHeight: isQuiet ? 25 : 20)
            .background(isQuiet ? .clear : isOver ? Palette.warnBg : Palette.tonal2, in: RoundedRectangle(cornerRadius: 4, style: .circular))
            .lineLimit(1).fixedSize()
    }
}

/// The platform, bay or pier in plain words, its number strong (`.plat`): "Pl. 7", "Bay B"; on orange where it is another one than planned.
struct PlatformSign: View {
    let platform: QuayInfo
    /// "Platform 7" rather than "Pl. 7".
    var full = false

    var body: some View {
        if !platform.label.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: full ? platform.word : platform.short)
                Text(verbatim: platform.label).fontWeight(.bold)
            }
            .monospacedDigit()
            .lineLimit(1).fixedSize()
            .foregroundStyle(platform.planned == nil ? AnyShapeStyle(.foreground) : AnyShapeStyle(Palette.warn))
            .background { if platform.planned != nil { RoundedRectangle(cornerRadius: 4, style: .circular).fill(Palette.warnBg).padding(.horizontal, -5) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: platform.spoken ?? ""))
        }
    }
}

/// "+3 min" in rose, "−1 min" in navy (`.delay`).
struct DelayText: View {
    let minutes: Int

    var body: some View {
        if minutes != 0 {
            Text(verbatim: SwissTime.delay(minutes))
                .fontWeight(.bold)
                .monospacedDigit()
                .lineLimit(1).fixedSize()
                .foregroundStyle(minutes > 0 ? Palette.alarm : Palette.ok)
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
        Button("Share journey", systemImage: "square.and.arrow.up") { share = .init { await store.share(journey) } }.disabled(share != nil)
        if let saved = store.isSaved(journey) {
            Button(saved ? "Remove from saved journeys" : "Save journey", systemImage: saved ? "bookmark.slash" : "bookmark") { store.toggleSaved(journey) }
        }
    }
}

/// A quiet line under something (`.quiet-line`): an icon and words that may wrap.
struct QuietLine: View {
    let text: Text
    var icon: WebIcon?
    var isWarning = false

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Icon(icon, size: 14) }
            text.fixedSize(horizontal: false, vertical: true)
        }
        .sheetType(14)
        .foregroundStyle(isWarning ? Palette.warn : Palette.ink2)
    }
}

/// What is worth knowing before all else, in a tinted box (`.notice`).
struct Notice<Words: View>: View {
    var isSevere = false
    @ViewBuilder let words: Words

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Icon(WebIcon.K.alert, size: 16).padding(.top, 1)
            words.sheetType(14, isSevere ? 700 : 400).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(isSevere ? Palette.alarm : Palette.warn)
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(isSevere ? Palette.alarmBg : Palette.warnBg, in: RoundedRectangle(cornerRadius: 12, style: .circular))
    }
}

extension Notice where Words == Text {
    init(_ text: Text, isSevere: Bool = false) { self.init(isSevere: isSevere) { text } }
    init(text: String, isSevere: Bool = false) { self.init(Text(verbatim: text), isSevere: isSevere) }
}

/// Above the connections where "Precise Location" is off (`AppModel.isStartRough`): what that means for the start, and both ways out.
struct RoughStartNote: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Notice(Text("Precise location is off: your start may be a few kilometres off."))
            WrapLayout(spacing: 8, lineSpacing: 8) {
                Button("Use exact location") { app.location.askForPrecise(to: .plan) }
                Button("Choose a start") { search.begin(.from) }
            }
            .buttonStyle(.pill)
        }
        .padding(.bottom, 10)
    }
}

extension StepNote.Icon {
    var icon: WebIcon {
        switch self {
        case .alert: WebIcon.K.alert
        case .info: WebIcon.K.info
        case .clock: WebIcon.K.clock
        case .shelter: WebIcon.K.shelter
        case .temperature: WebIcon.K.temp
        case .stay: WebIcon.K.stay
        case .join: WebIcon.K.join
        }
    }
}

/// A note under a step (`qLine`), with the badge, name and time that belong to it.
struct StepNoteView: View {
    let note: StepNote

    var body: some View {
        HStack(spacing: 6) {
            if let icon = note.icon { Icon(icon.icon, size: 14) }
            WrapLayout(spacing: 6, lineSpacing: 2) {
                if note.isOperators { OperatorText(text: note.text) } else { Text(verbatim: note.text).fixedSize(horizontal: false, vertical: true) }
                if let line = note.line { LineBadge(line, size: .small); Icon(WebIcon.K.go, size: 12) }
                if let name = note.name { Text(verbatim: name).fixedSize(horizontal: false, vertical: true) }
                if let time = note.time { Text(verbatim: time).fontWeight(.bold).monospacedDigit().foregroundStyle(Palette.ink) }
            }
        }
        .sheetType(14)
        .foregroundStyle(note.warning ? Palette.warn : Palette.ink2)
        .padding(.top, 6)
        .accessibilityElement(children: note.isOperators ? .contain : .combine)
    }
}

/// The time to spare at a change, or that it is missed (`.spare`).
struct SpareLineView: View {
    let spare: SpareLine

    var body: some View {
        SpareBox(level: spare.level) {
            Text(verbatim: spare.text).fontWeight(.bold)
            if let note = spare.note { Text(verbatim: "— \(note)").type(12, line: 16) }
        }
    }
}

struct SpareBox<Words: View>: View {
    let level: ChangeSpare.Level
    @ViewBuilder let words: Words

    var body: some View {
        HStack(spacing: 6) {
            Icon(level == .ok ? WebIcon.K.check : WebIcon.K.alert, size: 15)
            WrapLayout(spacing: 4, lineSpacing: 0) { words }.fixedSize(horizontal: false, vertical: true)
        }
        .sheetType(14)
        .foregroundStyle(level == .ok ? Palette.ok : level == .tight ? Palette.warn : Palette.alarm)
        .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 4)
        .background(level == .ok ? Palette.okBg : level == .tight ? Palette.warnBg : Palette.alarmBg, in: RoundedRectangle(cornerRadius: 8, style: .circular))
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }
}
