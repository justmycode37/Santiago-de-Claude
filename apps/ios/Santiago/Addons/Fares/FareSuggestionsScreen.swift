import Charts
import SwiftUI

/// Fare suggestions: from the trips confirmed in the last 30 days, which tickets or travelcard would pay off, what the trips
/// cost day by day, and the way to the travel profile and the trips (apps/web/src/extensions/fares/index.ts `openSuggestions`).
struct FareSuggestionsScreen: View {
    @Environment(FareStore.self) private var fares

    var body: some View {
        let r = fares.recommendation()
        GroupedList {
            if let best = r.ranked.first {
                bestOffer(best, r)
                if r.ranked.count > 1 { others(r) }
                spending(r)
            } else if hasGA {
                Section {
                    Text("The GA includes most lines. Some mountain railways cost extra.").foregroundStyle(.secondary)
                }
            } else {
                nothingYet(r)
            }
            if !hasGA, let route = r.repeatedRoute, let url = URL(string: FareRecommender.regionalURL) {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "\(route.from) ↔ \(route.to)").font(.headline)
                        Text("On \(route.dayCount) of the last 30 days").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    Link(destination: url) {
                        Text("Check monthly or yearly point-to-point and regional travelcard prices on SBB")
                            .multilineTextAlignment(.leading).wordsReach()
                    }.font(.subheadline)
                } header: { Text("Your usual route") }
            }
            Section {
                NavigationLink { FareProfileScreen() } label: {
                    SettingValue(
                        title: "Travel profile",
                        value: Text(fares.profile.travelcard == .ga ? "GA" : fares.profile
                            .travelcard == .halfFare ? "Half Fare" : "Full fare"),
                        symbol: "person.text.rectangle"
                    )
                }
                NavigationLink { TripHistoryScreen() } label: {
                    SettingValue(title: "Trip history", value: Text(verbatim: "\(fares.trips.count)"), symbol: "ticket")
                }
            } footer: {
                if !r.ranked
                    .isEmpty { Text("Estimates repeat your recent travel pattern. Check fares and validity with SBB.") }
            }
        }
        .navigationTitle(Text("Fare suggestions"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var hasGA: Bool { fares.profile.travelcard == .ga }
    private var months: Int { fares.profile.months ?? 1 }
    private var period: String { String(localized: "\(months) months") }

    // MARK: The offers

    private func bestOffer(_ best: FareOffer, _ r: FareRecommendation) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(r.ranked.count > 1 ? "Suggested for your second-class trips" : "Your second-class ticket estimate")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text(verbatim: best.title).font(.title2.bold())
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        cost(best).fixedSize(); Text(verbatim: period).fixedSize().foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        cost(best).lineLimit(1).minimumScaleFactor(0.6); Text(verbatim: period)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: best.detail).font(.subheadline).foregroundStyle(.secondary)
                let savings = ((r.monthlySpend * Double(months) - best.cost) * 100).rounded() / 100
                if savings > 0 {
                    Label {
                        Text(
                            "Estimated savings of \(savings.chf) over \(period) compared with buying the same route tickets."
                        )
                    } icon: { Image(systemName: "arrow.down.circle") }
                        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.live)
                        .padding(.top, 4)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            offerLink(best)
            if fares.profile.age == nil || fares.profile.covered == nil {
                NavigationLink { FareProfileScreen() } label: {
                    SettingLabel(
                        title: "Set travel profile",
                        note: "Add your age and route coverage to compare eligible passes."
                    )
                }
            }
        }
    }

    private func others(_ r: FareRecommendation) -> some View {
        Section {
            let most = r.ranked.map(\.cost).max() ?? 1
            ForEach(r.ranked.dropFirst()) { offer in
                DisclosureGroup {
                    Text(verbatim: offer.detail).font(.subheadline).foregroundStyle(.secondary)
                    offerLink(offer)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text(verbatim: offer.title).fixedSize(); Spacer(minLength: 12); price(offer)
                                    .fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 2) { Text(verbatim: offer.title); price(offer) }
                        }
                        CostBar(share: offer.cost / most, best: (r.ranked.first?.cost ?? 0) / most)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: { Text("Compare other options") } footer: {
            Text("The dark part of each bar is the cost of the suggested option.")
        }
    }

    private func cost(_ offer: FareOffer) -> some View {
        Text(verbatim: offer.cost.chf).font(.title.bold()).monospacedDigit()
    }

    private func price(_ offer: FareOffer) -> some View {
        Text(verbatim: offer.cost.chf).monospacedDigit().foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func offerLink(_ offer: FareOffer) -> some View {
        if let url = URL(string: offer.url) {
            Link(destination: url) { Label("View on SBB", systemImage: "arrow.up.forward.app") }
                .accessibilityLabel("View \(offer.title) on SBB")
        }
    }

    // MARK: What the trips cost

    private func spending(_ r: FareRecommendation) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: r.monthlySpend.chf).font(.title3.bold()).monospacedDigit()
                    Text("in estimated route tickets on \(r.dayCount) days").font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                SpendingChart(days: FareRecommender.spending(fares.trips, halfFare: fares.profile.hasHalfFare == true))
            }
            .padding(.vertical, 6)
            if r.missingCount > 0 {
                NavigationLink { TripHistoryScreen() } label: {
                    Label { Text("Fares are missing on \(r.missingCount) travel days") } icon: {
                        Image(systemName: "exclamationmark.circle")
                    }
                }
            }
        } header: { Text("Last 30 days") }
    }

    private func nothingYet(_ r: FareRecommendation) -> some View {
        Section {
            VStack(spacing: 8) {
                Image(systemName: "ticket").font(.system(size: 38)).foregroundStyle(.secondary).padding(.bottom, 4)
                    .accessibilityHidden(true)
                Text(r.tripCount > 0 ? "Add fares to compare tickets" : "No recent trips").font(.title3.bold())
                Text(r.tripCount > 0 ? "Enter ticket prices for your recent trips in Trip history."
                    : fares.trips.isEmpty ? "Open the fare on a journey, then choose Confirm trip."
                    : "Suggestions use confirmed rides that departed within the last 30 days.")
                    .foregroundStyle(.secondary)
                if r.tripCount > 0, (fares.profile.travelcard ?? Travelcard.none) == Travelcard.none,
                   fares.trips.contains(where: { $0.fare == nil && $0.halfFare != nil })
                {
                    Text("If you already have Half Fare, select it in your travel profile to use saved reduced fares.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            if r.tripCount > 0 { NavigationLink { TripHistoryScreen() } label: { Text("Edit trip fares") } }
        }
    }
}

/// How an offer's cost compares: its length is the cost, its dark part the suggested option's.
private struct CostBar: View {
    let share: Double
    let best: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.line).frame(width: geo.size.width * share)
                Capsule().fill(Palette.accent).frame(width: geo.size.width * min(best, share))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// The tickets of the last 30 days, a bar a day; a finger on it says which.
private struct SpendingChart: View {
    let days: [FareSpendingDay]
    @State private var picked: Date?

    private var chosen: FareSpendingDay? {
        picked.flatMap { p in days.first { SwissDate.calendar.isDate($0.day, inSameDayAs: p) } }
            .flatMap { $0.trips > 0 ? $0 : nil }
    }

    var body: some View {
        Chart(days) { d in
            BarMark(x: .value("Day", d.day, unit: .day), y: .value("CHF", d.amount ?? 0), width: .ratio(0.7))
                .foregroundStyle(Palette.accent.opacity(chosen == nil || chosen == d ? 1 : 0.35))
                .cornerRadius(3)
                .accessibilityLabel(Text(verbatim: d.day
                        .formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppText.locale))))
                .accessibilityValue(d.amount.map { Text(verbatim: $0.chf) } ?? Text("Price not known"))
                .accessibilityHidden(d.trips == 0)
            if let chosen, chosen == d {
                RuleMark(x: .value("Day", d.day, unit: .day))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) { note(d)
                    }
            }
        }
        .chartXAxis {
            AxisMarks(values: weeks) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(AppText.locale))
            }
        }
        .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
        .chartXSelection(value: $picked)
        .environment(\.timeZone, SwissDate.calendar.timeZone)
        .frame(height: 150)
        .haptic(.select, trigger: chosen, always: true) { $1 != nil }
    }

    /// Every seventh day, as long as there is room for its date.
    private var weeks: [Date] {
        stride(from: 0, to: max(days.count - 4, 1), by: 7)
            .compactMap { days.indices.contains($0) ? days[$0].day : nil }
    }

    private func note(_ d: FareSpendingDay) -> some View {
        VStack(spacing: 1) {
            Text(verbatim: d.day
                .formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(AppText.locale)))
                .foregroundStyle(.secondary)
            (d.amount.map { Text(verbatim: $0.chf) } ?? Text("Price not known")).fontWeight(.semibold)
        }
        .font(.caption)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The travel profile the suggestions are worked out for; every change counts at once.
struct FareProfileScreen: View {
    @Environment(FareStore.self) private var fares
    @State private var draft = FareProfile()
    @FocusState private var typingAge: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var ready = false

    var body: some View {
        GroupedList {
            Section {
                TravelcardPicker(card: Binding(
                    get: { draft.travelcard },
                    set: { Haptics.play(.select); draft.travelcard = $0 }
                ))
            } footer: { Text("Journeys show what a ticket costs with it.") }
            Section {
                LabeledContent("Age (16+)") { number($draft.age, "Age (16+)").focused($typingAge) }
                Stepper(
                    value: Binding(get: { draft.months ?? 1 }, set: { Haptics.play(.select); draft.months = $0 }),
                    in: 1 ... 12
                ) {
                    SettingValue(
                        title: "Months to compare",
                        value: Text(verbatim: "\(draft.months ?? 1)").monospacedDigit()
                    )
                }
                if let age = draft.age, (16 ..< 25).contains(age) {
                    Stepper(
                        value: Binding(get: { draft.groupSize ?? 1 },
                                       set: { Haptics.play(.select); draft.groupSize = $0 }),
                        in: 1 ... 4
                    ) {
                        SettingValue(
                            title: "Group size",
                            value: Text(verbatim: "\(draft.groupSize ?? 1)").monospacedDigit()
                        )
                    }
                    if (draft.groupSize ?? 1) > 1 {
                        Toggle(
                            "Everyone is under 25 and travels together on every projected travel day",
                            isOn: flag(\.allUnder25)
                        )
                    }
                }
                if draft.age == 64 {
                    ChoicePicker(
                        selection: Binding(get: { draft.seniorEligibility },
                                           set: { Haptics.play(.select); draft.seniorEligibility = $0 }),
                        chosen: Text(draft.seniorEligibility.map { $0 ? "Yes" : "No" } ?? "Select eligibility")
                    ) {
                        Text("Select eligibility").tag(Bool?.none)
                        Text("Yes").tag(Bool?.some(true))
                        Text("No").tag(Bool?.some(false))
                    } title: { Text("Eligible for the GA Senior rate?") }
                }
                Toggle("All routes are within the GA validity area", isOn: flag(\.covered))
            } footer: {
                if let age = draft.age, !(16 ... 130).contains(age), age > 130 || !typingAge {
                    Text("Enter an age from 16 to 130. This one was not saved.").foregroundStyle(Palette.alert)
                } else if draft.age == nil || draft
                    .covered == nil { Text("Add your age and route coverage to compare eligible passes.") }
            }
            if draft.covered == true {
                Section {
                    LabeledContent("Full fare (CHF)") { FareField(value: saver(\.full), label: "Full fare (CHF)") }
                    LabeledContent("Half Fare (CHF)") { FareField(value: saver(\.half), label: "Half Fare (CHF)") }
                } header: { Text("Saver Day Pass quotes") } footer: {
                    Text("Optional. Enter quotes only if you expect those fares on the days you travel.")
                }
            }
        }
        .animation(.snappy, value: draft.covered)
        .animation(.snappy, value: draft.age)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Text("Travel profile"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { draft = fares.profile; ready = true }
        .onChange(of: draft) { if ready { save() } }
    }

    private func save() {
        var p = draft
        if !(p.age.map { (16 ..< 25).contains($0) } ?? false) || (p.groupSize ?? 1) < 2 { p.allUnder25 = false }
        if p.age != 64 { p.seniorEligibility = nil }
        if p.cleaned() != fares.profile { fares.setProfile(p) }
    }

    private func flag(_ key: WritableKeyPath<FareProfile, Bool?>) -> Binding<Bool> {
        Binding(get: { draft[keyPath: key] == true }, set: { draft[keyPath: key] = $0 })
    }

    private func number(_ value: Binding<Int?>, _ label: LocalizedStringKey) -> some View {
        // (at the large text sizes the field is under its name, at the start of the row)
        TextField("", value: value, format: .number, prompt: Text(verbatim: "–"))
            .keyboardType(.numberPad).multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
            .frame(maxWidth: 90).accessibilityLabel(label)
    }

    private func saver(_ key: WritableKeyPath<FareProfile.Saver, Double?>) -> Binding<Double?> {
        Binding(get: { draft.saver?[keyPath: key] }, set: { v in
            var s = draft.saver ?? FareProfile.Saver()
            s[keyPath: key] = v
            draft.saver = s
        })
    }
}

/// The trips kept: a tap corrects the prices of one, a swipe removes it.
struct TripHistoryScreen: View {
    @Environment(FareStore.self) private var fares
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editing: FareTrip?
    @State private var clearAll = false

    var body: some View {
        GroupedList {
            ForEach(byDay, id: \.day) { day, trips in
                Section {
                    ForEach(trips) { trip in row(trip) }
                } header: { Text(verbatim: dayName(day)) }
            }
            if !fares.trips.isEmpty {
                Section {
                    Button("Clear trip history", role: .destructive) { clearAll = true }
                        .confirmationDialog(
                            Text("Remove all confirmed trips from this device?"),
                            isPresented: $clearAll,
                            titleVisibility: .visible
                        ) {
                            Button("Clear all trips", role: .destructive) {
                                withAnimation { fares.clear() }
                                search.closeNotice() // (its "Undo" is of what is erased now)
                                Haptics.play(.success)
                                AccessibilityNotification.Announcement(String(localized: "Trip history cleared."))
                                    .post()
                            }
                        }
                }
            }
        }
        .listSectionSpacing(.compact)
        .overlay {
            if fares.trips.isEmpty {
                ContentUnavailableView(
                    "No trips yet",
                    systemImage: "ticket",
                    description: Text("Confirmed journeys will appear here.")
                )
            }
        }
        .navigationTitle(Text("Trip history"))
        .navigationBarTitleDisplayMode(.inline)
        .searchNotices()
        .sheet(item: $editing) { TripFareEditor(trip: $0) }
    }

    private var byDay: [(day: String, trips: [FareTrip])] {
        Dictionary(grouping: fares.trips, by: \.date).map { (
            $0.key,
            $0.value.sorted { ($0.departure ?? "") > ($1.departure ?? "") }
        ) }.sorted { $0.day > $1.day }
    }

    private func dayName(_ key: String) -> String {
        guard let date = SwissDate.parse("\(key)T12:00:00Z") else { return key }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(AppText.locale))
    }

    private func row(_ trip: FareTrip) -> some View {
        Button { editing = trip } label: {
            let large = typeSize.isAccessibilitySize
            let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
                AnyLayout(HStackLayout(spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(line: "\(trip.from) → \(trip.to)").foregroundStyle(.primary)
                    if let d = trip
                        .departureDate
                    {
                        Text(verbatim: SwissTime.clock(d.kanteSeconds)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !large { Spacer(minLength: 8) }
                let reduced = fares.profile.hasHalfFare == true
                if let price = reduced ? trip.halfFare ?? trip.fare.map({ $0 / 2 }) : trip.fare {
                    VStack(alignment: large ? .leading : .trailing, spacing: 2) {
                        Text(verbatim: price.chf).monospacedDigit().foregroundStyle(.secondary)
                        // (half the full fare, where no Half Fare price is known)
                        if reduced,
                           trip.halfFare == nil { Text("Estimate").font(.footnote).foregroundStyle(.secondary) }
                    }
                } else {
                    Text("Add price").foregroundStyle(Palette.accentInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.feltPlain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Edits the prices")
        .swipeActions {
            Button("Remove", role: .destructive) {
                let removed = withAnimation { fares.remove(id: trip.id) }
                guard let gone = removed else { return }
                search.flash(String(localized: "Trip removed."), .done) { [fares] in fares.restore(gone) }
            }
            .tint(Palette.alertGround)
        }
    }
}

/// The two prices of a trip.
private struct TripFareEditor: View {
    let trip: FareTrip
    @Environment(FareStore.self) private var fares
    @Environment(\.dismiss) private var dismiss
    @State private var fare: Double?
    @State private var half: Double?

    var body: some View {
        NavigationStack {
            GroupedList {
                Section {
                    LabeledContent("Full fare (CHF)") { FareField(value: $fare, label: "Full fare (CHF)") }
                    LabeledContent("Half Fare (CHF)") { FareField(value: $half, label: "Half Fare (CHF)") }
                } header: { Text(line: "\(trip.from) → \(trip.to)").textCase(nil) } footer: {
                    Text("Enter the price you paid, if known.")
                }
            }
            .navigationTitle(Text("Trip fares"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { Haptics.play(.success); fares.update(
                        id: trip.id,
                        fare: fare,
                        halfFare: half
                    ); dismiss() } label: { Image(systemName: "checkmark").foregroundStyle(Palette.onAccent) }
                        .tint(Palette.accent)
                        .accessibilityLabel("Save fares")
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear { (fare, half) = (trip.fare, trip.halfFare) }
    }
}

/// A price in francs.
struct FareField: View {
    @Binding var value: Double?
    let label: LocalizedStringKey
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TextField("", value: $value, format: .number.precision(.fractionLength(0 ... 2)), prompt: Text(verbatim: "–"))
            .keyboardType(.decimalPad)
            .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
            .frame(maxWidth: 110)
            .accessibilityLabel(label)
    }
}
