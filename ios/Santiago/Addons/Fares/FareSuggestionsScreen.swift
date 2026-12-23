import SwiftUI

/// Fare suggestions: from the trips confirmed in the last 30 days, which tickets or travelcard would pay off — with the travel
/// profile they depend on and the trips kept (src/extensions/fares/pricing-panel.ts).
struct FareSuggestionsScreen: View {
    @Environment(FareStore.self) private var fares
    @Environment(SettingsStore.self) private var store

    @State private var draft = FareProfile()
    @State private var status = ""
    @State private var clearAll = false
    @State private var tripsOpen = false
    @State private var profileOpen = false

    private static let money: FloatingPointFormatStyle<Double>.Currency =
        .currency(code: "CHF").locale(Locale(identifier: "en_CH"))

    var body: some View {
        List {
            results
            Section {
                DisclosureGroup(isExpanded: $profileOpen) { profileForm } label: {
                    HStack { Text("Travel profile"); Spacer(); Text(fares.profile.hasHalfFare == true ? "Half Fare" : "Full fare").foregroundStyle(.secondary) }
                }
            }
            Section {
                DisclosureGroup(isExpanded: $tripsOpen) { trips } label: {
                    HStack { Text("Trip history"); Spacer(); Text("\(fares.trips.count)").foregroundStyle(.secondary) }
                }
            }
            if !status.isEmpty { Section { Text(status).font(.footnote) } }
        }
        .navigationTitle(Text("Fare suggestions"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { draft = fares.profile }
    }

    // MARK: Results

    @ViewBuilder
    private var results: some View {
        let r = fares.recommendation()
        if let best = r.ranked.first {
            let months = fares.profile.months ?? 1
            let period = months == 1 ? AppText.string("1 month") : String(format: AppText.string("%lld months"), months)
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(r.ranked.count > 1 ? "Suggested for your second-class trips" : "Your second-class ticket estimate")
                        .font(.caption.weight(.semibold)).foregroundStyle(Palette.accentInk)
                    Text(best.label).font(.title3.bold())
                    Text("\(best.cost.formatted(Self.money)) · \(period)").font(.title2.weight(.semibold)).foregroundStyle(Palette.accentInk)
                    Text(best.detail).font(.footnote)
                    if let url = URL(string: best.url) { Link("View on SBB", destination: url).font(.subheadline.weight(.semibold)) }
                    let savings = ((r.monthlySpend * Double(months) - best.cost) * 100).rounded() / 100
                    if savings > 0 {
                        Text("Estimated savings of \(savings.formatted(Self.money)) over \(period) compared with buying the same route tickets.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                Text(receipt(r)).font(.footnote).foregroundStyle(.secondary)
                if fares.profile.age == nil || fares.profile.covered == nil {
                    Button("Set travel profile") { profileOpen = true }
                    Text("Add your age and route coverage to compare eligible passes.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if r.ranked.count > 1 {
                Section {
                    DisclosureGroup("Compare other options") {
                        ForEach(r.ranked.dropFirst()) { offer in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(offer.label).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(offer.cost.formatted(Self.money)).font(.subheadline)
                                }
                                Text(offer.detail).font(.footnote).foregroundStyle(.secondary)
                                if let url = URL(string: offer.url) { Link("View on SBB", destination: url).font(.footnote) }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            Section {} footer: { Text("Estimates repeat your recent travel pattern. Check fares and validity with SBB.") }
        } else {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(r.tripCount > 0 ? "Add fares to compare tickets" : "No recent trips").font(.headline)
                    Text(r.tripCount > 0 ? "Enter ticket prices for your recent trips in Trip history."
                         : fares.trips.isEmpty ? "Tap the fare below Get ticket on a journey, then choose Confirm trip."
                         : "Suggestions use confirmed rides that departed within the last 30 days.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if r.tripCount > 0, fares.profile.hasHalfFare != true, fares.trips.contains(where: { $0.fare == nil && $0.halfFare != nil }) {
                        Text("If you already have Half Fare, select it in your travel profile to use saved reduced fares.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if r.tripCount > 0 { Button("Edit trip fares") { tripsOpen = true } }
                }
            }
        }
        if let route = r.repeatedRoute, let url = URL(string: FareRecommender.regionalURL) {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(route.from) ↔ \(route.to) on \(route.dayCount) of the last 30 days.").font(.footnote)
                    Link("Check monthly or yearly point-to-point and regional travelcard prices on SBB", destination: url).font(.footnote)
                }
            }
        }
    }

    private func receipt(_ r: FareRecommendation) -> String {
        let basis = "Last 30 days · \(r.dayCount) priced travel \(r.dayCount == 1 ? "day" : "days")"
        let spend = r.monthlySpend.isFinite ? " · \(r.monthlySpend.formatted(Self.money)) in estimated route tickets." : ""
        let missing = r.missingCount > 0 ? " \(r.missingCount) \(r.missingCount == 1 ? "travel day has" : "travel days have") missing fares." : ""
        return basis + spend + missing
    }

    // MARK: Travel profile

    @ViewBuilder
    private var profileForm: some View {
        Toggle("I have a valid Half Fare Travelcard for this period", isOn: Binding(get: { draft.hasHalfFare == true }, set: { draft.hasHalfFare = $0 }))
        Text("Select and save to show Half Fare ticket prices. Clear and save to show full fares.").font(.footnote).foregroundStyle(.secondary)
        LabeledContent("Age (16+)") {
            TextField("—", value: $draft.age, format: .number)
                .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 80)
        }
        Stepper(value: Binding(get: { draft.months ?? 1 }, set: { draft.months = $0 }), in: 1...12) {
            LabeledContent("Months to compare", value: "\(draft.months ?? 1)")
        }
        if let age = draft.age, (16..<25).contains(age) {
            Stepper(value: Binding(get: { draft.groupSize ?? 1 }, set: { draft.groupSize = $0 }), in: 1...4) {
                LabeledContent("Group size", value: "\(draft.groupSize ?? 1)")
            }
            if (draft.groupSize ?? 1) > 1 {
                Toggle("Everyone is under 25 and travels together on every projected travel day", isOn: Binding(get: { draft.allUnder25 == true }, set: { draft.allUnder25 = $0 }))
            }
        }
        if draft.age == 64 {
            Picker("Eligible for the GA Senior rate?", selection: Binding(get: { draft.seniorEligibility }, set: { draft.seniorEligibility = $0 })) {
                Text("Select eligibility").tag(Bool?.none)
                Text("Yes").tag(Bool?.some(true))
                Text("No").tag(Bool?.some(false))
            }
        }
        Toggle("All routes are within the GA validity area", isOn: Binding(get: { draft.covered == true }, set: { draft.covered = $0 }))
        if draft.covered == true {
            Text("Saver Day Pass quotes").font(.subheadline.weight(.semibold))
            Text("Optional. Enter quotes only if you expect those fares on the days you travel.").font(.footnote).foregroundStyle(.secondary)
            LabeledContent("Full fare (CHF)") {
                TextField("—", value: saver(\.full), format: .number.precision(.fractionLength(0...2)))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 90)
            }
            LabeledContent("Half Fare (CHF)") {
                TextField("—", value: saver(\.half), format: .number.precision(.fractionLength(0...2)))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 90)
            }
        }
        Button("Save profile") {
            status = fares.setProfile(draft) ? AppText.string("Travel profile saved.") : AppText.string("Could not save your travel profile.")
            draft = fares.profile
        }
        .buttonStyle(.borderedProminent)
    }

    private func saver(_ key: WritableKeyPath<FareProfile.Saver, Double?>) -> Binding<Double?> {
        Binding(get: { draft.saver?[keyPath: key] }, set: { v in
            var s = draft.saver ?? FareProfile.Saver()
            s[keyPath: key] = v
            draft.saver = s
        })
    }

    // MARK: Trip history

    @ViewBuilder
    private var trips: some View {
        if fares.trips.isEmpty {
            Text("Confirmed journeys will appear here.").font(.footnote).foregroundStyle(.secondary)
        } else {
            ForEach(fares.trips) { trip in TripFareRow(trip: trip) { status = $0 } }
            Button("Clear trip history", role: .destructive) { clearAll = true }
                .confirmationDialog(Text("Remove all confirmed trips from this device?"), isPresented: $clearAll, titleVisibility: .visible) {
                    Button("Clear all trips", role: .destructive) { fares.clear(); status = AppText.string("Trip history cleared.") }
                }
        }
    }
}

/// One saved trip, with its two fares to correct and a way to remove it.
private struct TripFareRow: View {
    let trip: FareTrip
    var report: (String) -> Void
    @Environment(FareStore.self) private var fares
    @Environment(SettingsStore.self) private var store
    @State private var fare: Double?
    @State private var half: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(trip.from) → \(trip.to)").font(.subheadline.weight(.semibold))
            Text(trip.date).font(.footnote).foregroundStyle(.secondary)
            HStack {
                field("Full fare (CHF)", $fare)
                field("Half Fare (CHF)", $half)
            }
            HStack {
                Button("Save fares") {
                    report(fares.update(id: trip.id, fare: fare, halfFare: half) ? AppText.string("Fares saved.") : AppText.string("Could not save fares."))
                }
                .buttonStyle(.bordered)
                Button("Remove", role: .destructive) { fares.remove(id: trip.id); report(AppText.string("Trip removed.")) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Remove \(trip.from) to \(trip.to) on \(trip.date)")
            }
        }
        .padding(.vertical, 4)
        .onAppear { fare = trip.fare; half = trip.halfFare }
    }

    private func field(_ title: LocalizedStringKey, _ value: Binding<Double?>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("—", value: value, format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)
        }
    }
}
