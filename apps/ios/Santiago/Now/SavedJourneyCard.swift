import SwiftUI

/// "Bern → Zürich HB · 14:05 – 15:10 · IC 8 · Platform 7 · Leaves in 12 min": a journey you saved, by its own rides and times. A tap opens that very journey.
struct SavedJourneyCard: View {
    let card: SavedCard
    let note: NowShown.Note?
    let now: Double
    let store: SavedCardStore
    let swipes: CardSwipes
    let swipe: CardSwipe
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var still

    private var says: SavedSays { card.says }
    private var warning: String? { says.off?.text ?? (says.tight ? String(localized: "Tight connection") : nil) }
    /// (with larger text nothing is cut off: it breaks where it has to, and takes as many lines)
    private var isRoomy: Bool { typeSize <= .xLarge }
    /// The whole way, for VoiceOver.
    private var title: String { card.saved.title }
    private var trip: SavedTrips.Trip? { search.savedTrips?.list().first { $0.id == card.saved.id } }

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        Button { if let trip { search.openTrip(trip) } } label: {
            let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) :
                AnyLayout(HStackLayout(spacing: 14))
            layout {
                CardSymbol("bookmark", isPinned: isLarge && card.isPinned)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // (two names, not one as on the other cards)
                        Group {
                            if isRoomy {
                                Text(verbatim: card.saved.ends).lineLimit(2).minimumScaleFactor(0.75)
                            } else { TwoEnds(names: card.saved.endNames) }
                        }
                        .font(.headline)
                        if card.isPinned, !isLarge { CardPin() }
                    }
                    detail
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                when
            }
            .padding(18)
            .frame(minHeight: 84)
            .background(Palette.tile, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(CardPress { [swipe, swipes] in swipe.isDragged || swipes.isScrolling && TouchWatch.isHere })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityInputLabels([title])
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows the whole journey")
        .accessibilityActions { actions }
        .contextMenu { actions }
        .contentShape(.contextMenuPreview, shape)
        .modifier(SwipeCard(
            swipe: swipe,
            swipes: swipes,
            shape: shape,
            goesAtOnce: true,
            isPinned: card.isPinned,
            id: card.id,
            delete: delete,
            pin: pin
        ))
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    // MARK: What it says

    @ViewBuilder private var when: some View {
        switch says.when(now: now) {
        case .minutes(let m):
            HowSoon(
                word: says.isWalk ? (m == 0 ? "Leave" : "Leave in") : m == 0 ? "Leaves" : "Leaves in",
                large: m == 0 ? String(localized: "Now") : SwissTime.minutes(m),
                minutes: m
            )
        case .at(let t, let day): HowSoon(word: says.isWalk ? "Leave at" : "Leaves at", large: Self.clock(t), day: day)
        case .left(let t): HowSoon(word: "Left at", large: Self.clock(t))
        case .arrived(let t): HowSoon(word: "Arrived", large: Self.clock(t))
        }
    }

    @ViewBuilder private var detail: some View {
        Group {
            if let written = says.written { Text(verbatim: written) }
            else {
                PartsText(["\(Self.clock(says.leave)) – \(Self.clock(says.arrive))", card.saved.viaText]
                    .compactMap(\.self).joined(separator: "\u{A0}· ")).monospacedDigit()
            }
            if let first = says.rides.first {
                let from = says.stage == .ahead && first.quay?.planned == nil ? first.quay?.title : nil
                // (the delay stands with the lines, also where the platform has no room beside them)
                ViewThatFits(in: .horizontal) {
                    ridden([lines(" → "), from].compactMap(\.self).joined(separator: "\u{A0}· "), late: first.late)
                        .lineLimit(1)
                    VStack(alignment: .leading, spacing: 3) {
                        ridden(lines(" → "), late: first.late)
                        if let from { Text(verbatim: from) }
                    }
                }
                if says.stage == .ahead, let quay = first.quay, quay.planned != nil { alert(quay.text) }
            }
            if let warning { alert(warning) }
            if let note { Text(verbatim: note.text) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func ridden(_ text: String, late: Int) -> some View {
        RiddenLines(text: text, late: says.stage == .there ? 0 : late)
    }

    private func alert(_ text: String) -> some View {
        Label { Text(line: text) } icon: { Image(systemName: "exclamationmark.triangle") }
            .foregroundStyle(Palette.alert)
    }

    /// "IC 8 → Bus 107"
    private func lines(_ between: String) -> String {
        says.rides.map(\.name).joined(separator: between)
    }

    private static func clock(_ t: Double) -> String {
        SwissTime.clock(UInt32(max(0, t)))
    }

    private var spoken: String {
        let first = says.rides.first, isAhead = says.stage == .ahead
        let when: String = switch says.when(now: now) {
        case .minutes(0): says.isWalk ? String(localized: "Leave now") : String(localized: "Leaves now")
        case .minutes(let m):
            says
                .isWalk ? String(localized: "Leave in \(SwissTime.shortDuration(m * 60))") :
                String(localized: "Leaves in \(SwissTime.shortDuration(m * 60))")
        case .at(let t, let day):
            [
                says
                    .isWalk ? String(localized: "Leave at \(Self.clock(t))") :
                    "\(String(localized: "Leaves at")) \(Self.clock(t))",
                day
            ].compactMap(\.self).joined(separator: ", ")
        case .left(let t): String(localized: "Left at \(Self.clock(t))")
        case .arrived(let t): "\(String(localized: "Arrived")) \(Self.clock(t))"
        }
        let parts: [String?] = [title, card.isPinned ? String(localized: "Pinned") : nil, when,
                                [
                                    lines(", "),
                                    isAhead ? first?.quay?.text : nil,
                                    says.stage == .there ? nil : first.flatMap { SheetTime.spoken(late: $0.late) }
                                ].compactMap(\.self).joined(separator: ", "),
                                says.stage == .there ? nil : String(localized: "arrive \(Self.clock(says.arrive))"),
                                says.written, warning, note?.text]
        return parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ". ")
    }

    // MARK: What is done with it

    @ViewBuilder private var actions: some View {
        Button(card.isPinned ? "Unpin" : "Pin", systemImage: card.isPinned ? "pin.slash" : "pin", action: pin)
        Button("Remove", systemImage: "trash", role: .destructive) { remove() }
    }

    private var motion: Animation? { still ? nil : .smooth }

    private func pin() {
        Haptics.play(.toggle(!card.isPinned))
        withAnimation(motion) { store.pin(card.saved.id, !card.isPinned) }
    }

    /// By a swipe or the bin behind the card: it goes to the side first.
    private func delete() {
        swipes.close(swipe, still: still)
        swipes.gone(swipe)
        if still { remove() } else { swipe.leave { remove() } }
    }

    /// The saved journey itself goes, everywhere; "Undo" brings it back, on top where it was pinned.
    private func remove() {
        guard let trip else { return }
        let id = card.saved.id, wasPinned = card.isPinned
        withAnimation(motion) {
            swipes.forget(card.id)
            store.pin(id, false)
            search
                .removeTrip(trip) { [store, motion] in if wasPinned { withAnimation(motion) { store.pin(id, true) } } }
        }
    }
}

/// "Saved journeys · Show all": what is not on the page.
struct SavedJourneysMore: View {
    let placed: SavedCard.Placed
    let store: SavedCardStore
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        if placed.more > 0 || placed.isLong {
            QuietRow(
                symbol: "bookmark",
                title: Text("Saved journeys"),
                detail: placed.more > 0 ? Text("Show all") : Text("Show less"),
                hasArrow: false
            ) {
                withAnimation(still ? nil : .smooth) { store.showsAll.toggle() }
            }
        }
    }
}

private extension SavedRide {
    /// "IC 8", never on two lines; a number alone says too little: "Bus 107".
    var name: String {
        let line = label.first?.isNumber == true ? category
            .map { "\(LineColors.categoryMode($0).word) \(label)" } ?? label : label
        return line.replacingOccurrences(of: " ", with: "\u{A0}")
    }
}

private extension SavedSays.Off {
    var text: String {
        switch self {
        case .ride(.cancelled, let r): String(localized: "\(r.name) is cancelled")
        case .ride(.from, let r): String(localized: "\(r.name) no longer stops at \(r.from)")
        case .ride(.to, let r): String(localized: "\(r.name) no longer stops at \(r.to)")
        case .missed(let r): String(localized: "Not enough time to change at \(r.from)")
        }
    }
}

/// "IC 8 → IR 17 +3 min". Where the lines need more than one row the delay stands under them, not in the middle of them.
struct RiddenLines: View {
    let text: String, late: Int

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                PartsText(text).lineLimit(1)
                DelayText(minutes: late)
            }
            VStack(alignment: .leading, spacing: 3) {
                PartsText(text).fixedSize(horizontal: false, vertical: true)
                DelayText(minutes: late)
            }
        }
    }
}

/// "Bern → Zürich HB" with large text, on as many lines as it takes. The arrow never has a line to itself: it stands with the second name, or where that is too long for it with the first;
/// where both are, the letters are a little smaller. (Not at the accessibility sizes: there the title has the whole card, and large letters are what is wanted.)
struct TwoEnds: View {
    let names: [String]
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if names.count < 2 { Text(verbatim: names.first ?? "").lineLimit(4) } else {
            ViewThatFits(in: .horizontal) {
                withSecond
                withFirst
                if !size.isAccessibilitySize {
                    withSecond.dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    withFirst.dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    withSecond.dynamicTypeSize(...DynamicTypeSize.large)
                    withFirst.dynamicTypeSize(...DynamicTypeSize.large)
                }
                Text(line: "\(names[0])\u{A0}→ \(names[1])").lineLimit(4)
            }
        }
    }

    private var withSecond: some View {
        let word = names[1].split(separator: " ").first.map(String.init) ?? names[1]
        return title("\(names[0]) →\u{A0}\(names[1])", holds: "→\u{A0}\(word)")
    }
    private var withFirst: some View {
        let word = names[0].split(separator: " ").last.map(String.init) ?? names[0]
        return title("\(names[0])\u{A0}→ \(names[1])", holds: "\(word)\u{A0}→")
    }
    /// - Parameter holds: what has to stand on one line
    private func title(_ text: String, holds: String) -> some View {
        AsWideAs {
            Text(line: holds).lineLimit(1).hidden().accessibilityHidden(true)
            Text(line: text).lineLimit(4)
        }
    }
}

/// The second view; asked how wide it would like to be it answers with the width of the first, which is not seen.
private struct AsWideAs: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard proposal.width == nil else { return subviews[1].sizeThatFits(proposal) }
        let width = subviews[0].sizeThatFits(.unspecified).width.rounded(.up)
        return CGSize(width: width, height: subviews[1].sizeThatFits(.init(width: width, height: nil)).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for s in subviews { s.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
    func explicitAlignment(
        of guide: VerticalAlignment,
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGFloat? {
        subviews[1].dimensions(in: ProposedViewSize(bounds.size))[explicit: guide].map { bounds.minY + $0 }
    }
}
