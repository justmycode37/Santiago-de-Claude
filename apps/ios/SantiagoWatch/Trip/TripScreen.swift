import SwiftUI

/// The trip under way: what to do now, and by the crown its steps.
struct TripScreen: View {
    @Environment(WatchModel.self) private var model
    enum Part { case now, steps }
    @State private var part = Part.now

    var body: some View {
        if let page = model.tripPage {
            let isTrouble = page.now.tone == .trouble
            if page.now.tone == .arrived { TripEnds(page: page) } else {
                TabView(selection: $part) {
                    Group {
                        if isTrouble { TripEnds(page: page) } else {
                            TripNowPage(page: page, isSilent: model.isSilent)
                        }
                    }
                    .tag(Part.now)
                    if let journey = page.journey { TripStepsPage(
                        journey: journey,
                        words: page.words,
                        isSilent: model.isSilent
                    ).tag(Part.steps) }
                }
                .tabViewStyle(.verticalPage)
                // (whoever looks at the steps is to see it too)
                .onChange(of: isTrouble) { _, isTrouble in if isTrouble { part = .now } }
                #if DEBUG
                    .onAppear { if model.made.isDown { part = .steps } }
                #endif
            }
        } else { NoTrip() }
    }
}

/// What to do, where, how long until then, with which line, and how far along the trip is: each at the same place in every state, to be read while walking.
struct TripNowPage: View {
    let page: TripPage
    var isSilent = false
    @Environment(WatchModel.self) private var model
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        Ticking(turns: page.turns) { now in
            ViewThatFits(in: .vertical) {
                all(now, hasLine: true)
                all(now, hasLine: false)
                ScrollView { all(now, hasLine: true) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func all(_ now: Double, hasLine: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                TripTask(page: page)
                if isSilent {
                    Spacer(minLength: 0)
                    Image(systemName: "bell.slash").font(.footnote).foregroundStyle(Palette.small)
                        .accessibilityLabel(Text(verbatim: model.watchWords.noNotices))
                }
            }
            TripPlace(now: page.now, isDimmed: isDimmed)
            TripTime(page: page, at: now, isDimmed: isDimmed)
            Spacer(minLength: 0)
            TripLineOf(page: page)
            if hasLine {
                TripLineRow(now: page.now, words: page.words, isStale: page.isStale)
            }
        }
        .padding(.horizontal, WatchSize.side)
        .padding(.top, -6)
        .padding(.bottom, 9 * WatchSize.k)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Walk  240 m", "Change here", and since when nothing new has come.
private struct TripTask: View {
    let page: TripPage

    var body: some View {
        let now = page.now, how = page.isStale ? page.age.map { [$0] } ?? [] : now.how.map(TripNow.shorter) ?? []
        ViewThatFits(in: .horizontal) {
            ForEach(how, id: \.self) { line(now.verb, $0).fixedSize() }
            line(now.verb).fixedSize()
            line(now.verbShort ?? now.verb).minimumScaleFactor(0.7)
        }
        .lineLimit(1)
    }
    private func line(_ verb: String?, _ how: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: page.now.symbol).font(.system(size: 15, weight: .semibold)).accessibilityHidden(true)
            Text(verbatim: verb ?? "").font(.headline)
            if let how {
                Text(verbatim: page.words.line(how)).font(.callout).monospacedDigit().foregroundStyle(Palette.small)
            }
        }
        .foregroundStyle(Palette.accent)
    }
}

/// The platform's sign, as large as can be, or the stop.
private struct TripPlace: View {
    static let most = 44.0
    /// The same for a sign and a name, so that nothing below it moves.
    static let height = 52.0
    let now: TripNow
    let isDimmed: Bool

    var body: some View {
        let k = WatchSize.k
        if let sign = now.sign {
            ViewThatFits(in: .horizontal) {
                // (its number says it, where the word has no room)
                HStack(spacing: 9 * k) { word(24 * k); plate(sign, Self.most * k) }
                HStack(spacing: 9 * k) { word(20 * k); plate(sign, Self.most * k) }
                ForEach([Self.most, 38, 32, 26], id: \.self) { plate(sign, $0 * k) }
            }
            .frame(minHeight: Self.height * k)
        } else {
            let name = now.place ?? now.title
            ViewThatFits(in: .horizontal) {
                ForEach([40, 35, 30, 26], id: \.self) {
                    Text(verbatim: name).font(.system(size: $0 * k, weight: .bold)).fixedSize()
                }
                Text(verbatim: name).font(.system(size: 23 * k, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: Self.height * k)
        }
    }
    private func word(_ size: CGFloat) -> some View {
        Text(verbatim: now.place ?? "").font(.system(size: size, weight: .bold)).fixedSize()
    }
    private func plate(_ sign: String, _ size: CGFloat) -> some View {
        TripSign(sign: sign, size: size, isOutline: now.isAhead || isDimmed)
    }
}

/// How long until then; beside it, small, what it is the time of.
private struct TripTime: View {
    let page: TripPage
    let at: Double
    let isDimmed: Bool

    var body: some View {
        // (where they go is the largest thing, until there is no time to lose)
        let now = page.now, most = 40 * WatchSize.k, size = now.isLoud || now.haste != nil ? most : 34 * WatchSize.k,
            counts = now.until.map { WatchMinutes.counts(
                $0.timeIntervalSince1970,
                at
            ) } ?? false
        HStack(alignment: .center, spacing: 6) {
            clock(size)
                .foregroundStyle(page.isStale ? Palette.small : now.haste
                    .map(\.color) ?? (now.isLoud ? Palette.accent : Palette.ink))
                .frame(height: most).layoutPriority(1)
            Spacer(minLength: 0)
            TimeNote(label: label, time: counts ? now.untilText : nil, late: now.untilLate)
        }
    }

    /// "Leaves" of "Leaves 07:53".
    private var label: String? {
        let now = page.now
        if now.clock == .leave { return page.words.leaveAt }
        guard let all = now.untilLabel, let t = now.untilText else { return nil }
        return all.replacingOccurrences(of: t, with: "")
            .trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
    }

    @ViewBuilder private func clock(_ size: CGFloat) -> some View {
        let unit = page.words.minutes ?? "min"
        if let until = page.now.until?.timeIntervalSince1970, until > at {
            // (the last minutes to the second; on a display that is always on none run)
            if until - at < TripNow.secondsS, !isDimmed { TripClock(now: page.now, unit: unit, size: size) } else {
                Minutes(until: until, now: at, unit: unit, size: size, time: page.now.untilText)
            }
        } else if let t = page.now.untilText {
            Text(verbatim: t).font(.system(size: size, weight: .semibold)).monospacedDigit().lineLimit(1).fixedSize()
        }
    }
}

/// With which line, or what comes after this ride: "S15 to Rapperswil", "Then S15 41/42". A platform in it is drawn as its sign, which needs less room than the words
/// and is what somebody looks for.
private struct TripLineOf: View {
    let page: TripPage

    var body: some View {
        let now = page.now, isThen = now.isThen == true
        HStack(spacing: 7) {
            if let warning = now.warning {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) { badge; warns(warning).fixedSize() }
                    HStack(spacing: 7) {
                        badge; warns(warning).font(.footnote).lineLimit(2).minimumScaleFactor(0.75).lineSpacing(-2)
                            .fixedSize(
                                horizontal: false,
                                vertical: true
                            )
                    }
                }
            } else {
                let parts = now.detail.map(TripNow.parts) ?? []
                ViewThatFits(in: .horizontal) {
                    // (rather small than not at all. One `ForEach`: `ViewThatFits` stops the app where the same id comes twice, in another one too)
                    ForEach(0 ..< (parts.count + 1) * 3, id: \.self) { i in
                        HStack(spacing: 7) { if isThen { then }; badge; said(Array(parts.prefix(parts.count - i / 3))) }
                            .font([Font.callout, .footnote, .caption2][i % 3]).fixedSize()
                    }
                }
            }
        }
        .font(.callout)
        .monospacedDigit()
        .frame(minHeight: 26 * WatchSize.k)
    }

    @ViewBuilder private var badge: some View {
        if let badge = page.now.badge { TripBadge(badge: badge) } else if page.now.isThen == true {
            Image(systemName: "figure.walk").foregroundStyle(Palette.small)
        }
    }
    @ViewBuilder private var then: some View {
        if let then = page.words.then { Text(verbatim: then).foregroundStyle(Palette.small) }
    }
    private func warns(_ s: String) -> some View {
        Text(verbatim: page.words.line(s)).fontWeight(.semibold).foregroundStyle(page.now.warningLevel.color)
    }
    private func said(_ parts: [TripNow.Part]) -> some View {
        ForEach(parts, id: \.self) { p in
            switch p {
            case .sign(let s, let word): TripSign(sign: s, size: s.count > 2 ? 15 : 18, isOutline: true)
                .accessibilityLabel(Text(verbatim: "\(word) \(s)"))
            case .words(let s): Text(verbatim: page.words.line(s)).foregroundStyle(Palette.small)
            }
        }
    }
}

/// Nothing to wait for any more: they are there, or it does not work.
private struct TripEnds: View {
    let page: TripPage
    @Environment(WatchModel.self) private var model
    @State private var isAsking = false

    var body: some View {
        // (the way out is to be seen without the crown)
        ViewThatFits(in: .vertical) {
            ForEach([1, 0.86, 0.76], id: \.self) { size in
                all(size).frame(maxHeight: .infinity, alignment: .top)
            }
            ScrollView { all(1) }
        }
        // (the corners leave the button room enough)
        .ignoresSafeArea(.container, edges: .bottom)
        .modifier(AsksToEnd(words: page.words, isAsking: $isAsking))
    }

    private func all(_ size: CGFloat) -> some View {
        let now = page.now, isTrouble = now.tone == .trouble, k = WatchSize.k * size
        return VStack(alignment: .leading, spacing: 0) {
            if isTrouble {
                Text("\(Image(systemName: now.symbol)) \(now.title)").font(.system(size: 22 * k, weight: .bold))
                    .foregroundStyle(Palette.alert)
                    .fixedSize(horizontal: false, vertical: true).accessibilityLabel(Text(verbatim: now.title))
            } else {
                Image(systemName: now.symbol).font(.system(size: 26 * k, weight: .medium))
                    .foregroundStyle(Palette.accent).accessibilityHidden(true)
                Text(verbatim: now.place ?? now.title).font(.system(size: 28 * k, weight: .bold))
                    .minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            ViewThatFits(in: .horizontal) {
                ForEach(TripNow.shorter((isTrouble ? now.detail : now.verb) ?? ""), id: \.self) { said($0).fixedSize() }
                said(isTrouble ? now.detail ?? "" : now.verb ?? "")
            }
            .font(.callout).padding(.top, 3)
            if let age = page.age {
                Text(verbatim: page.words.line(age)).font(.footnote).foregroundStyle(Palette.small).padding(.top, 2)
            }
            MainButton(title: isTrouble ? page.words.otherWay ?? model.watchWords.otherWay : page.words.end) {
                if isTrouble { model.findOtherWay() } else { model.endTrip() }
            }
            .padding(.top, 14 * size).padding(.bottom, isTrouble ? 2 : 8)
            // (it may work after all, or they go on without the app)
            if isTrouble {
                Button { isAsking = true } label: {
                    Text(verbatim: page.words.end).font(.callout.weight(.semibold)).foregroundStyle(Palette.accent)
                        .frame(maxWidth: .infinity).padding(.vertical, 7).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.bottom, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, WatchSize.side)
    }

    private func said(_ s: String) -> some View {
        HStack(spacing: 7) {
            if page.now.tone == .trouble, let badge = page.now.badge,
               !page.now.title.contains(badge.label) { TripBadge(badge: badge) }
            Text(verbatim: page.words.line(s)).foregroundStyle(Palette.small)
        }
    }
}

/// Nobody ends a trip by chance.
struct AsksToEnd: ViewModifier {
    let words: TripNowWords
    @Binding var isAsking: Bool
    @Environment(WatchModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog(
            Text(verbatim: words.destination),
            isPresented: $isAsking,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) { model.endTrip() } label: { Text(verbatim: words.end) }
        }
    }
}

/// Opened from a complication after the trip was over, say.
private struct NoTrip: View {
    @Environment(WatchModel.self) private var model
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: model.watchWords.noTrip).font(.headline).fixedSize(horizontal: false, vertical: true)
                MainButton(title: model.watchWords.places) { model.path = [] }
            }
            .padding(.horizontal, WatchSize.side)
        }
    }
}
