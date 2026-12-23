import SwiftUI

/// The trip as the fare history keeps it: from the first stop to the last, with what it is made of.
nonisolated struct FareSubject: Equatable, Sendable {
    var from: String, to: String, departure: Date, signature: String

    init?(_ j: Journey) {
        guard let a = j.rides.first?.from, let b = j.rides.last?.to, let dep = a.timetabledDep ?? a.expectedDep else { return nil }
        (from, to, departure) = (a.stopName, b.stopName, Date(kante: dep))
        signature = j.rides.map { "\($0.line.label),\($0.from.stopName),\($0.to.stopName),\($0.from.timetabledDep ?? 0)" }.joined(separator: ";")
    }
}

/// "CHF 12.40 Half Fare": the standard price of the journey. A tap chooses with or without the Half Fare Travelcard; with trip history
/// on it opens the trip's fares, to confirm it (`tripForm` of src/extensions/fares/index.ts).
struct FareChip: View {
    let journey: Journey
    let quote: FareQuote?

    @Environment(FareStore.self) private var fares
    @State private var isOpen = false

    var body: some View {
        let half = fares.profile.hasHalfFare == true, shown = quote?.text(halfFare: half)
        if fares.keeping(), let trip = FareSubject(journey) {
            let id = FareStore.tripID(from: trip.from, to: trip.to, departure: trip.departure, signature: trip.signature)
            let before = fares.routeFare(from: trip.from, to: trip.to)?.0, kept = half ? before?.halfFare : before?.fare
            Button { isOpen = true } label: {
                Label {
                    if let shown { price(shown.price, Text(verbatim: shown.rate)) }
                    else if let kept { price(FareQuote.money(kept), Text("Saved price")) }
                    else { Text("Trip fares") }
                } icon: { Image(systemName: fares.findConfirmed(id: id) == nil ? "francsign" : "checkmark.circle.fill") }
            }
            .buttonStyle(.chip())
            .accessibilityHint("Fare options")
            .sheet(isPresented: $isOpen) { FareSheet(trip: trip, id: id, quote: quote) }
        } else if let shown {
            Menu {
                Section("Standard second-class fare") {
                    Picker("Fare", selection: Binding(get: { half }, set: { fares.setHalfFare($0) })) {
                        if let full = quote?.text(halfFare: false) { Text(verbatim: "\(full.rate) · \(full.price)").tag(false) }
                        if let reduced = quote?.text(halfFare: true) { Text(verbatim: "\(reduced.rate) · \(reduced.price)").tag(true) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            } label: { price(shown.price, Text(verbatim: shown.rate)) }
                .menuStyle(.button)
                .buttonStyle(.chip())
                .accessibilityHint("Standard second-class fare")
        }
    }

    private func price(_ amount: String, _ rate: Text) -> Text {
        Text("\(Text(verbatim: amount).fontWeight(.semibold)) \(rate.foregroundStyle(.secondary))").monospacedDigit()
    }
}

/// The price paid, to be kept with the trip on this device.
private struct FareSheet: View {
    let trip: FareSubject
    let id: String
    let quote: FareQuote?

    @Environment(FareStore.self) private var fares
    @Environment(\.dismiss) private var dismiss
    @State private var amount: Double?
    @State private var outcome: FareStore.Outcome?

    var body: some View {
        let half = fares.profile.hasHalfFare == true, isKept = fares.findConfirmed(id: id) != nil
        NavigationStack {
            GroupedList {
                Section {
                    LabeledContent(half ? "Half Fare (CHF)" : "Full fare (CHF)") {
                        TextField("Price", value: $amount, format: .number.precision(.fractionLength(0...2)), prompt: Text(verbatim: "0.00"))
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    Toggle("Half Fare Travelcard", isOn: Binding(get: { half }, set: { fares.setHalfFare($0); amount = proposal(half: $0) }))
                } header: { Text(verbatim: "\(trip.from) → \(trip.to)").textCase(nil) } footer: { footer(half: half) }
                Section {
                    Button(isKept ? "Save fares" : "Confirm trip") { save(half: half) }.fontWeight(.semibold).disabled((amount ?? 0) < 0)
                    NavigationLink { FareSuggestionsScreen() } label: { Text("Fare suggestions") }
                } footer: { if let outcome { Text(verbatim: said(outcome)) } }
            }
            .navigationTitle(Text("Trip fares"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { amount = proposal(half: half) }
        .sensoryFeedback(.success, trigger: outcome) { _, now in now == .saved || now == .updated }
        .presentationDetents([.medium, .large])
    }

    private func proposal(half: Bool) -> Double? {
        if let kept = fares.findConfirmed(id: id) { return half ? kept.halfFare : kept.fare }
        return half ? quote?.halfFare : quote?.full
    }

    @ViewBuilder private func footer(half: Bool) -> some View {
        if (half ? quote?.halfFare : quote?.full) != nil { Text("Standard second-class fare") }
        else if let before = fares.routeFare(from: trip.from, to: trip.to) { Text("Saved on \(before.date). Enter the price for this trip.") }
        else { Text("Enter the price you paid, if known.") }
    }

    /// The price shown is the one typed; the other one stays as it is known.
    private func save(half: Bool) {
        let kept = fares.findConfirmed(id: id)
        let full = half ? kept?.fare ?? quote?.full : amount, reduced = half ? amount : kept?.halfFare ?? quote?.halfFare
        outcome = fares.confirm(from: trip.from, to: trip.to, departure: trip.departure, signature: trip.signature, fare: full, halfFare: reduced)
        if let outcome { AccessibilityNotification.Announcement(said(outcome)).post() }
    }

    private func said(_ o: FareStore.Outcome) -> String {
        switch o {
        case .saved: return String(localized: "Trip saved to your trip history")
        case .duplicate: return String(localized: "Trip already saved")
        case .updated: return String(localized: "Saved fares updated")
        case .unavailable: return String(localized: "Could not save this trip on this device")
        }
    }
}
