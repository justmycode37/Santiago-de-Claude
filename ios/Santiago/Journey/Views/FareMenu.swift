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

/// What the journey costs, among the journey's other actions (`.ticket-fare-row`): "CHF 12.40  Half Fare · 2nd class"; with trip history on and no live fare, quietly, what was paid
/// the last time. Nothing where no fare is certain. It opens the details (`FareSheet`).
struct FarePrice: View {
    let journey: Journey
    let quote: FareQuote?
    @Binding var isOpen: Bool
    @Environment(FareStore.self) private var fares

    var body: some View {
        let half = fares.profile.hasHalfFare == true
        if let shown = FareQuote.shown(quote, saved: saved(half: half), halfFare: half) {
            Button { isOpen = true } label: {
                WrapLayout(spacing: 9, lineSpacing: 2) {
                    Text(verbatim: shown.price).fontWeight(shown.isSaved ? .regular : .semibold).monospacedDigit().foregroundStyle(shown.isSaved ? Palette.ink2 : Palette.ink)
                    Text(verbatim: shown.rate)
                }
                .type(13, line: 17.6).foregroundStyle(Palette.ink2)
                .padding(.vertical, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .combine)
            .accessibilityHint("Fare options")
        }
    }

    private func saved(half: Bool) -> Double? {
        guard fares.keeping(), let trip = FareSubject(journey), let before = fares.routeFare(from: trip.from, to: trip.to)?.0 else { return nil }
        return half ? before.halfFare : before.fare
    }
}

/// "Trip fares" among the journey's other actions, with trip history on: to confirm the trip, also one whose price nobody could say.
struct FareMenu: View {
    let journey: Journey
    /// The trip's fares (`fareSheet`).
    @Binding var isOpen: Bool

    @Environment(FareStore.self) private var fares

    var body: some View {
        if fares.keeping(), let trip = FareSubject(journey) {
            let id = FareStore.tripID(from: trip.from, to: trip.to, departure: trip.departure, signature: trip.signature), before = fares.routeFare(from: trip.from, to: trip.to)?.0
            Button { isOpen = true } label: {
                HStack(spacing: 8) {
                    if fares.findConfirmed(id: id) != nil { Icon(WebIcon.K.check, size: 18) }
                    Text("Trip fares")
                    if let kept = fares.profile.hasHalfFare == true ? before?.halfFare : before?.fare { Text(verbatim: FareQuote.money(kept)).fontWeight(.regular).foregroundStyle(Palette.ink2) }
                }
            }
            .buttonStyle(.pill(ground: Palette.card))
            .accessibilityHint("Fare options")
        }
    }
}

extension View {
    /// The trip's fares, opened from `FarePrice` and `FareMenu`.
    func fareSheet(isPresented: Binding<Bool>, journey: Journey, quote: FareQuote?) -> some View {
        sheet(isPresented: isPresented) {
            if let trip = FareSubject(journey) {
                FareSheet(trip: trip, id: FareStore.tripID(from: trip.from, to: trip.to, departure: trip.departure, signature: trip.signature), quote: quote)
            }
        }
    }
}

/// The standard fare with and without the Half Fare Travelcard; with trip history on the price paid, to be kept with the trip on this device
/// (`tripForm` of src/extensions/fares/index.ts).
private struct FareSheet: View {
    let trip: FareSubject
    let id: String
    let quote: FareQuote?

    @Environment(AppModel.self) private var app
    @Environment(FareStore.self) private var fares
    @Environment(\.dismiss) private var dismiss
    @State private var entry = FareEntry()
    @FocusState private var isTyping: Bool
    @State private var outcome: FareStore.Outcome?

    var body: some View {
        let half = fares.profile.hasHalfFare == true, isKept = fares.findConfirmed(id: id) != nil
        NavigationStack {
            GroupedList {
                if !fares.keeping() { standard(half: half) } else {
                    Section {
                        LabeledContent(half ? "Half Fare (CHF)" : "Full fare (CHF)") {
                            TextField("Price", value: Binding(get: { entry.amount }, set: { entry.type($0) }), format: .number.precision(.fractionLength(0...2)), prompt: Text(verbatim: "0.00"))
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit().focused($isTyping)
                        }
                        Toggle("Half Fare Travelcard", isOn: Binding(get: { half }, set: { fares.setHalfFare($0); entry.propose(proposal(half: $0)) }))
                    } header: { Text(line: "\(trip.from) → \(trip.to)").textCase(nil) } footer: { footer(half: half) }
                    Section {
                        Button(isKept ? "Save fares" : "Confirm trip") { save(half: half) }.fontWeight(.semibold).disabled((entry.amount ?? 0) < 0)
                        Button("Fare suggestions") { dismiss(); app.fareDialog = .suggestions }
                    } footer: { if let outcome { Text(verbatim: said(outcome)) } }
                }
            }
            .navigationTitle(Text("Trip fares"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .onAppear { entry.propose(proposal(half: half)) }
        // (not under the cursor: the field would take its empty text for what they paid)
        .onChange(of: quote) { _, _ in if !isTyping { entry.propose(proposal(half: half)) } }
        .onChange(of: isTyping) { _, now in if !now { entry.propose(proposal(half: half)) } }
        .haptic(trigger: outcome, always: true) { felt($1) }
        .presentationDetents([.medium, .large])
    }

    private func standard(half: Bool) -> some View {
        Section {
            ForEach([false, true], id: \.self) { reduced in
                if let fare = quote?.text(halfFare: reduced) {
                    LabeledContent { Text(verbatim: fare.price).monospacedDigit().foregroundStyle(.primary) } label: { Text(verbatim: fare.rate) }
                        .fontWeight(reduced == half ? .semibold : .regular)
                }
            }
            Toggle("Half Fare Travelcard", isOn: Binding(get: { half }, set: { fares.setHalfFare($0) }))
        } header: { Text(line: "\(trip.from) → \(trip.to)").textCase(nil) } footer: { Text("Standard second-class fare") }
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
        entry.propose(proposal(half: half)) // (the fare came while the field was still being looked at)
        let kept = fares.findConfirmed(id: id), amount = entry.amount
        let full = half ? kept?.fare ?? quote?.full : amount, reduced = half ? amount : kept?.halfFare ?? quote?.halfFare
        outcome = fares.confirm(from: trip.from, to: trip.to, departure: trip.departure, signature: trip.signature, fare: full, halfFare: reduced)
        if let outcome { AccessibilityNotification.Announcement(said(outcome)).post() }
    }

    private func felt(_ outcome: FareStore.Outcome?) -> Haptic? {
        switch outcome { case .saved, .updated: .success; case .duplicate: .warning; case .unavailable: .failure; case nil: nil }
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
