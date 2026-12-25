import SwiftUI

/// The tour's pages in their order.
enum TourPage: Int, CaseIterable {
    case hello, search, guide, explore, places, travel, location
}

/// The tour: a short film of the app itself, over its own map (`TourStage`), in which one sets it up on the way. A clear full-screen cover.
struct TourScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var page = Self.firstPage
    @State private var stage: TourStage?
    /// Where it opens, and the moment of its journey (scenes for pictures).
    static var firstPage = TourPage.hello, moment = DemoTimeline.t4 + 4.25

    var body: some View {
        ZStack {
            ground
            Group {
                switch page {
                case .hello: TourHello()
                case .search: TourSearch()
                case .guide: TourGuide()
                case .travel: TourTravel()
                default: Color.clear
                }
            }
            .transition(.opacity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { foot }
        .overlay(alignment: .topTrailing) { skip }
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .onAppear { stage = TourStage(map: app.map); stage?.show(page, at: Self.moment) }
        .onDisappear { stage?.strike() }
    }

    /// What lies between the map and the words: nothing where the map is looked at, the page's colour where one reads.
    @ViewBuilder private var ground: some View {
        switch page {
        case .hello:
            LinearGradient(stops: [.init(color: .clear, location: 0.42), .init(color: Palette.sheet.opacity(0.8), location: 0.66), .init(color: Palette.sheet, location: 0.8)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false)
        case .guide:
            LinearGradient(stops: [.init(color: Palette.sheet.opacity(0.95), location: 0), .init(color: Palette.sheet.opacity(0.8), location: 0.17), .init(color: .clear, location: 0.32),
                                   .init(color: .clear, location: 0.7), .init(color: Palette.sheet.opacity(0.9), location: 0.9)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false)
        default:
            Rectangle().fill(.thinMaterial).overlay(Palette.sheet.opacity(0.88)).ignoresSafeArea()
        }
    }

    private var foot: some View {
        Button(action: next) {
            Text(page == .hello ? "Show me" : "Continue").font(.headline).frame(maxWidth: .infinity, minHeight: 30)
        }
        .mainButton()
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var skip: some View {
        Button(action: close) { Text("Skip").font(.body.weight(.medium)).padding(.horizontal, 6) }
            .buttonStyle(.feltGlass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.primary)
            .padding(.trailing, 16)
            .padding(.top, 4)
    }

    private func next() {
        guard let to = TourPage(rawValue: page.rawValue + 1) else { return close() }
        withAnimation(still ? nil : .smooth(duration: 0.45)) { page = to }
        stage?.show(to, at: Self.moment)
    }

    private func close() {
        app.showOnboarding = false
        if location.authorization == .notDetermined { app.askingLocation = true }
    }
}

/// A page's thought, very large at its top.
private struct TourTitle: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(.largeTitle, weight: .bold)).accessibilityAddTraits(.isHeader)
            if let note { Text(note).font(.title3).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 64)
    }
}

private struct TourHello: View {
    @ScaledMetric(relativeTo: .largeTitle) private var size = 56.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Santiago").font(.system(size: min(size, 84), weight: .bold)).tracking(-1.2).lineLimit(1).minimumScaleFactor(0.5).accessibilityAddTraits(.isHeader)
            Text("Knows when to leave, and takes you there.").font(.title2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
    }
}

/// "Where to?" fills itself, and the journeys come in: the app's own rows.
private struct TourSearch: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "Say where to.")
            Spacer(minLength: 16)
            VStack(spacing: 10) {
                ForEach(rows.prefix(3)) { JourneyRow(row: $0) }
            }
            .padding(.horizontal, 16)
            HStack(spacing: 12) {
                SantiagoPin().frame(width: 18, height: 24)
                Text(verbatim: "Zermatt").font(.title3)
                RoundedRectangle(cornerRadius: 1).fill(Palette.accent).frame(width: 2, height: 24).padding(.leading, -10)
                Spacer(minLength: 0)
            }
            .padding(.leading, 18)
            .frame(maxWidth: .infinity, minHeight: 54)
            .glassEffect(.regular.tint(Palette.sheet.opacity(0.4)), in: .rect(cornerRadius: 27))
            .padding(.horizontal, 16)
            .padding(.top, 16)
        }
    }

    private var rows: [JourneyRowModel] {
        JourneyListModel.rows(app.journeys.journeys.compactMap { app.journeys.timelines[$0.id] }.filter { $0.journey.alerts.isEmpty }, SheetContext(now: AppClock.now.timeIntervalSince1970)).rows
    }
}

/// The journey under way, said as the guide says it (`NowHead`).
private struct TourGuide: View {
    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "It takes you there.")
            Spacer(minLength: 0)
            NowHead(guidance: guidance)
                .padding(22)
                .glassEffect(.regular, in: .rect(cornerRadius: 32))
                .padding(.horizontal, 12)
        }
    }

    private var guidance: Guidance {
        var g = Guidance(kind: .gps, action: .alight, key: "tour-off")
        g.place = "Bern, Bahnhof"
        g.line = ShownLine(category: "T", number: "9", operator: "Städtische Verkehrsbetriebe Bern")
        g.stops = 1
        g.cue = String(localized: "Then 100 m on foot to the main entrance")
        return g
    }
}

/// What changes the journeys and their prices, each with a good default.
private struct TourTravel: View {
    @Environment(SettingsStore.self) private var store
    @Environment(FareStore.self) private var fares

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                TourTitle(title: "How do you travel?", note: "All of it can wait. It is in Settings too.").padding(.horizontal, -24)
                question("Travelcard") {
                    choice("None", fares.profile.hasHalfFare != true) { fares.setHalfFare(false) }
                    choice("Half Fare", fares.profile.hasHalfFare == true) { fares.setHalfFare(true) }
                    choice("GA", false) {}
                }
                question("Walking pace") {
                    ForEach([(LocalizedStringKey("Slow"), 3.0), ("Normal", 4.7), ("Fast", 6.5)], id: \.1) { name, kmh in
                        choice(name, Settings.nearestPreset(store.settings.walkKmh).kmh == kmh) { store.settings.walkKmh = kmh }
                    }
                }
                question("Stairs") {
                    choice("No problem", !store.settings.effective.fewerStairs) { (store.settings.fewerStairs, store.settings.stepFree, store.settings.wheelchair) = (false, false, false) }
                    choice("Rather not", store.settings.effective.fewerStairs && !store.settings.effective.stepFree) { (store.settings.fewerStairs, store.settings.stepFree, store.settings.wheelchair) = (true, false, false) }
                    choice("None", store.settings.stepFree && !store.settings.wheelchair) { (store.settings.stepFree, store.settings.wheelchair) = (true, false) }
                    choice("Wheelchair", store.settings.wheelchair) { store.settings.wheelchair = true }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .softEdges()
    }

    private func question(_ title: LocalizedStringKey, @ViewBuilder _ choices: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            WrapLayout(spacing: 10, lineSpacing: 10) { choices() }
        }
    }

    private func choice(_ title: LocalizedStringKey, _ on: Bool, _ choose: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy(duration: 0.2)) { choose() } } label: {
            Text(title).font(.body.weight(.medium)).padding(.horizontal, 20).frame(minHeight: 48)
                .foregroundStyle(on ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(.primary))
                .background(on ? Palette.accent : Palette.quiet, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.feltPlain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
