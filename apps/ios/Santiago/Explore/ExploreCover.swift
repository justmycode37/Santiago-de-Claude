import SwiftUI

/// The head of Explore: what is good for today, and in the evening for tomorrow, each on a photo from edge to edge, one beside the other. While
/// nothing is chosen, or where there is nothing at all, one photo of what the season is best for.
struct ExploreCover: View {
    let list: [Suggestion]
    let picks: [String: ExplorePhotos.Pick]
    /// Behind everything while there is nothing else.
    let opening: ExplorePhoto?
    let data: ExploreData
    /// The choice is made, and that is why there is nothing here.
    let lack: ExploreStore.Lack?
    /// What is further down, or still being asked about, is tomorrow's.
    var isTodayOver = false
    let size: CGSize
    /// What the system keeps for the clock.
    let clock: CGFloat
    /// So much of its foot lies under the strip and the tabs.
    let foot: CGFloat
    /// Its last points go over into the page; no words there.
    let softEnd: CGFloat
    /// The page is looked at.
    let isShown: Bool
    /// Told which card is in front.
    let looksAt: (String?) -> Void
    let open: (Suggestion) -> Void

    @Environment(\.photoZoom) private var zoom
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var isSpoken
    @Environment(\.accessibilitySwitchControlEnabled) private var isSwitched
    @ScaledMetric(relativeTo: .largeTitle) private var scale = 1.0
    @State private var page: String?
    @State private var isTouched = false

    var body: some View {
        Group {
            if list.isEmpty { empty } else { pages }
        }
        .frame(width: size.width, height: size.height)
        // (VoiceOver's name for the page: nobody else needs it over the photo)
        .overlay(alignment: .topLeading) {
            Text("Explore").font(.largeTitle).foregroundStyle(.clear).padding(.top, clock).padding(.leading, 80)
                .allowsHitTesting(false).accessibilityAddTraits(.isHeader).accessibilitySortPriority(1)
        }
        .accessibilityElement(children: .contain) // (the heading is the first of these)
    }

    private var empty: some View {
        PhotoPoster(photo: opening, isFirst: true, clock: clock, meetsClock: true, softEnd: softEnd) {
            VStack(alignment: .leading, spacing: 8) {
                Text(isTodayOver && lack != .ideas ? "Tomorrow" : "Today").font(.system(
                    size: 46 * min(scale, 1.3),
                    weight: .bold
                )).tracking(-0.6)
                switch lack {
                case .ideas?: Text("Nothing more near you today. The lists below have more.").font(.title3).wholeText()
                case .photos?: Text("The ideas near you are further down.").font(.title3).wholeText()
                case nil: EmptyView()
                }
            }
            .foregroundStyle(.white)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.bottom, below + 14)
        }
    }

    /// What the words keep clear of.
    private var below: CGFloat { max(foot, softEnd) }

    private var pages: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                    ExploreCard(
                        suggestion: s,
                        pick: picks[s.id],
                        data: data,
                        isLarge: true,
                        number: list.count > 1 ? (i + 1, list.count) : nil,
                        room: size.height - clock - below - 30,
                        clock: clock,
                        softEnd: softEnd,
                        margins: EdgeInsets(
                            top: 0,
                            leading: 20,
                            bottom: below + (list.count > 1 ? 24 : 10),
                            trailing: 20
                        ),
                        open: open
                    )
                    .frame(width: size.width, height: size.height)
                    .modifier(ZoomSource(id: s.id, zoom: zoom, corner: 0))
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .knowsItsDrag()
        .scrollPosition(id: $page)
        .onScrollPhaseChange { _, phase in if phase == .tracking || phase == .interacting { isTouched = true } }
        .haptic(.select, trigger: page) { old, _ in old != nil }
        .overlay(alignment: .bottom) { if list.count > 1 { dots.padding(.bottom, below + 4) } }
        .onChange(of: InFront(isShown: isShown, ids: list.map(\.id)), initial: true) { _, now in
            if now.isShown, let page, !now.ids.contains(page) { self.page = now.ids.first }
        }
        .onChange(of: page, initial: true) { looksAt(page) }
        .task(id: Turn(isShown: isShown, isTouched: isTouched, next: next)) { await turn() }
    }

    /// Where the one in front is no more, the first one is: at once, or as soon as the page is on show again; also where the cover was empty in between. (Set while the page is being left, the
    /// change of page can stand still half-way.)
    private struct InFront: Equatable { var isShown: Bool, ids: [String] }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(list) { s in Circle().fill(.white.opacity(s.id == (page ?? list.first?.id) ? 1 : 0.5)).frame(
                width: 6,
                height: 6
            ) }
        }
        .accessibilityHidden(true)
    }

    // MARK: The first change by itself

    /// Shows once that there is more: not after a touch, and not where moving things are in the way.
    private struct Turn: Equatable { var isShown: Bool, isTouched: Bool, next: String? }
    private static var hasTurned = false
    private static let pause = Duration.seconds(6)

    /// Nothing while a card still waits for its answer.
    private var next: String? {
        list.count > 1 && (page ?? list[0].id) == list[0].id && !list[0].isAsked && !list[1].isAsked ? list[1].id : nil
    }

    private func turn() async {
        #if DEBUG
            // (a picture shows the first one, unless it asks for the change)
            if DebugScene.requested != nil, !UserDefaults.standard.bool(forKey: "santiago.explore-turns") { return }
        #endif
        guard isShown, !isTouched, !Self.hasTurned, !still, !isSpoken, !isSwitched, let next else { return }
        try? await Task.sleep(for: Self.pause)
        guard !Task.isCancelled else { return }
        Self.hasTurned = true
        withAnimation(.smooth(duration: 0.9)) { page = next }
    }
}

/// Where the photo of a card grows from.
struct ZoomSource: ViewModifier {
    let id: String
    let zoom: Namespace.ID?
    let corner: CGFloat

    func body(content: Content) -> some View {
        if let zoom {
            content.matchedTransitionSource(id: id, in: zoom) { $0.clipShape(.rect(
                cornerRadius: corner,
                style: .continuous
            )) }
        } else { content }
    }
}

/// A suggestion on its photo, and a tap opens it: what it is and when, its name, a line that makes one look forward, and when to leave.
struct ExploreCard: View {
    let suggestion: Suggestion
    let pick: ExplorePhotos.Pick?
    let data: ExploreData
    var isLarge = false
    /// The how-manieth of how many, for VoiceOver: the dots are not read.
    var number: (Int, Int)?
    /// So high the words may be.
    let room: CGFloat
    /// So much of it lies under the clock.
    var clock: CGFloat = 0
    /// So much of it goes over into the page.
    var softEnd: CGFloat = 0
    let margins: EdgeInsets
    let open: (Suggestion) -> Void

    var body: some View {
        if suggestion.isAsked {
            poster.accessibilityElement(children: .ignore).accessibilityLabel("Loading…")
        } else {
            Button { open(suggestion) } label: { poster.contentShape(Rectangle()) }
                .buttonStyle(.feltPlain)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text(verbatim: spoken))
                .accessibilityValue(Text(verbatim: number.map { String(localized: "\($0.0) of \($0.1)") } ?? ""))
                .accessibilityInputLabels([ExploreText.name(suggestion)])
                .accessibilityAction { open(suggestion) }
        }
    }

    private var poster: some View {
        PhotoPoster(
            photo: pick?.photo,
            next: pick?.next,
            tone: pick?.tone,
            look: suggestion.plainLook,
            isParallax: isLarge,
            clock: clock,
            meetsClock: true,
            softEnd: softEnd
        ) {
            SuggestionWords(
                suggestion: suggestion,
                line: ExploreText.line(suggestion, pick, data: data, now: AppClock.now),
                size: isLarge ? 46 : 28,
                room: room,
                isExample: pick?.isExample == true && !suggestion.isAsked
            )
            .redacted(reason: suggestion.isAsked ? .placeholder : [])
            .padding(margins)
        }
    }

    private var spoken: String {
        let now = AppClock.now, isExample = pick?.isExample == true
        return [
            ExploreText.kicker(suggestion, now: now),
            ExploreText.spoken(suggestion, now: now),
            isExample ? String(localized: "The photo is an example.") : ""
        ].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The words on it. Where they have no room, the line goes first, then the note: what it is, its name and when to leave stay.
struct SuggestionWords: View {
    let suggestion: Suggestion
    let line: String
    /// Of the name.
    var size: CGFloat = 46
    var room: CGFloat = .infinity
    var hasPromise = true
    /// It stands on the photo of another place, and says so.
    var isExample = false
    @ScaledMetric(relativeTo: .largeTitle) private var scale = 1.0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        WithinHeight(most: max(0, room)) {
            ViewThatFits(in: .vertical) {
                words(line: true, note: true)
                words(line: false, note: true)
                words(line: false, note: false)
                words(line: false, note: false, isSmall: true)
            }
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    private func words(line hasLine: Bool, note hasNote: Bool, isSmall: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(line: ExploreText.kicker(suggestion, now: AppClock.now))
                .font(size > 40 ? .headline : .subheadline.weight(.semibold)).lineLimit(2).goesUnderClock()
            name(size * (isSmall ? 0.8 : min(scale, 1.3))).goesUnderClock()
            if hasLine,
               !line.isEmpty { Text(line: line).font(size > 40 ? .title3 : .body).lineLimit(3).goesUnderClock() }
            if hasNote,
               let note = ExploreText.note(suggestion) { Text(verbatim: note).font(.subheadline).goesUnderClock() }
            if hasPromise { SuggestionPromise(suggestion: suggestion).padding(.top, 8).goesUnderClock() }
            if isExample { Text("Example photo").font(.caption).goesUnderClock() }
        }
    }

    /// On one line where it can be, a little smaller for that; else on up to three.
    private func name(_ size: CGFloat) -> some View {
        // (a line does not begin with the dash)
        let name = ExploreText.name(suggestion).replacing(" – ", with: "\u{A0}– ")
        func text(_ size: CGFloat) -> Text {
            Text(verbatim: name).font(.system(size: size, weight: .bold))
                .tracking(-0.6)
        }
        return ViewThatFits(in: .horizontal) {
            text(size).lineLimit(1)
            text(size * 0.86).lineLimit(1)
            text(size * 0.74).lineLimit(1)
            text(size * 0.86).lineLimit(3).minimumScaleFactor(0.6)
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// As high as what is in it, which is told that it may be so high and no higher. (`frame(maxHeight:)` with `fixedSize` asks how high it would like to be: then
/// nothing has to fit.)
struct WithinHeight: Layout {
    let most: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: most)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: most))
    }
}

/// When to leave, and how long it takes, on glass.
private struct SuggestionPromise: View {
    let suggestion: Suggestion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let promise = ExploreText.promise(suggestion, now: AppClock.now) {
            let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) :
                AnyLayout(HStackLayout(
                    alignment: .firstTextBaseline,
                    spacing: 10
                ))
            layout {
                if let leave = promise.leave { Text(verbatim: leave).fontWeight(.semibold) }
                Text(verbatim: NumberUnit.tied(promise.there)).fontWeight(promise.leave == nil ? .semibold : .regular)
            }
            .font(.body).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            .contentTransition(.opacity)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .environment(\.colorScheme, .dark)
        }
    }
}
