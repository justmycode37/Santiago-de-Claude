import SwiftUI

/// The trip as the fare history keeps it: from the first stop to the last, with what it is made of.
nonisolated struct FareSubject: Equatable, Sendable {
    var from: String, to: String, departure: Date, signature: String

    init?(_ j: Journey) {
        guard let a = j.rides.first?.from, let b = j.rides.last?.to,
              let dep = a.timetabledDep ?? a.expectedDep else { return nil }
        (from, to, departure) = (a.stopName, b.stopName, Date(kante: dep))
        signature = j.rides
            .map { "\($0.line.label),\($0.from.stopName),\($0.to.stopName),\($0.from.timetabledDep ?? 0)" }
            .joined(separator: ";")
    }
}

/// What the journey costs, over the ticket button: "CHF 12.40  Half Fare · 2nd class", with and without where nobody has said which; with trip history on and no live fare, quietly, what was paid
/// the last time. Nothing where no fare is certain. It opens the details (`FareSheet`).
struct FarePrice: View {
    let journey: Journey
    let quote: FareQuote?
    @Binding var isOpen: Bool
    @Environment(FareStore.self) private var fares

    var body: some View {
        let card = fares.profile.travelcard
        if let shown = FareQuote.shown(quote, saved: saved(half: card == .halfFare), card: card) {
            Button { isOpen = true } label: {
                Text(
                    "\(Text(verbatim: shown.price).fontWeight(shown.isSaved ? .regular : .semibold).monospacedDigit())\(Text(verbatim: shown.rate.isEmpty ? "" : "  " + shown.rate).foregroundStyle(shown.isSaved ? AnyShapeStyle(Palette.small) : AnyShapeStyle(.secondary)))"
                )
                // (two lines with large text: what it is reduced by is always read)
                .font(.footnote).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8).fixedSize(
                    horizontal: false,
                    vertical: true
                ).padding(.horizontal, 4).padding(.vertical, 2)
            }
            .floating(isLarge: false)
            .foregroundStyle(shown.isSaved ? AnyShapeStyle(Palette.small) : AnyShapeStyle(.primary))
            .accessibilityHint("Fare options")
            .transition(.opacity)
        }
    }

    private func saved(half: Bool) -> Double? {
        guard fares.keeping(), let trip = FareSubject(journey), let before = fares.routeFare(
            from: trip.from,
            to: trip.to
        )?.0 else { return nil }
        return half ? before.halfFare : before.fare
    }
}

/// "Trip fares" in the journey's ••• menu, with trip history on: to confirm the trip, also one whose price nobody could say.
struct FareMenu: View {
    let journey: Journey
    /// The trip's fares (`fareSheet`).
    @Binding var isOpen: Bool

    @Environment(FareStore.self) private var fares

    var body: some View {
        if fares.keeping(), let trip = FareSubject(journey) {
            let id = FareStore.tripID(
                from: trip.from,
                to: trip.to,
                departure: trip.departure,
                signature: trip.signature
            ), before = fares.routeFare(from: trip.from, to: trip.to)?.0
            Button { isOpen = true } label: {
                Label("Trip fares", systemImage: fares.findConfirmed(id: id) == nil ? "francsign" : "checkmark")
                if let kept = fares.profile.hasHalfFare == true ? before?.halfFare : before?
                    .fare { Text(line: "\(String(localized: "Saved price")) · \(FareQuote.money(kept))") }
            }
            .accessibilityHint("Fare options")
        }
    }
}

extension View {
    /// The trip's fares, opened from `FarePrice` and `FareMenu`.
    func fareSheet(isPresented: Binding<Bool>, journey: Journey, quote: FareQuote?) -> some View {
        sheet(isPresented: isPresented) {
            if let trip = FareSubject(journey) {
                FareSheet(
                    trip: trip,
                    id: FareStore
                        .tripID(from: trip.from, to: trip.to, departure: trip.departure, signature: trip.signature),
                    quote: quote
                )
            }
        }
    }
}

/// The standard fare with and without the Half Fare Travelcard; with trip history on the price paid, to be kept with the trip on this device
/// (`tripForm` of apps/web/src/extensions/fares/index.ts).
private struct FareSheet: View {
    let trip: FareSubject
    let id: String
    let quote: FareQuote?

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
                            TextField(
                                "Price",
                                value: Binding(get: { entry.amount(half: half) }, set: { entry.type($0, half: half) }),
                                format: .number.precision(.fractionLength(0 ... 2)),
                                prompt: Text(verbatim: "0.00")
                            )
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                            .focused($isTyping)
                            .id(half) // (what one field says as it goes is not for the other)
                        }
                        TravelcardPicker(card: Binding(
                            get: { fares.profile.travelcard },
                            set: { fares.setTravelcard($0) }
                        ))
                    } header: { Text(line: "\(trip.from) → \(trip.to)").textCase(nil) } footer: { footer(half: half) }
                    Section {
                        Button(isKept ? "Save fares" : "Confirm trip") { save(half: half) }.fontWeight(.semibold)
                            .disabled(!entry.isSound(half: half))
                        NavigationLink { FareSuggestionsScreen() } label: { Text("Fare suggestions") }
                    } footer: { if let outcome { Text(verbatim: said(outcome)) } }
                }
            }
            .navigationTitle(Text("Trip fares"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
        }
        .onAppear { propose() }
        // (not under the cursor: the field would take its empty text for what they paid)
        .onChange(of: quote) { _, _ in if !isTyping { propose() } }
        .onChange(of: isTyping) { _, now in if !now { propose() } }
        .haptic(trigger: outcome, always: true) { felt($1) }
        .presentationDetents([.medium, .large])
    }

    private func standard(half: Bool) -> some View {
        Section {
            ForEach([false, true], id: \.self) { reduced in
                if let fare = quote?.text(halfFare: reduced) {
                    LabeledContent { Text(verbatim: fare.price).monospacedDigit().foregroundStyle(.primary) } label: {
                        Text(verbatim: fare.rate)
                    }
                    .fontWeight(fares.profile
                        .travelcard == (reduced ? Travelcard.halfFare : Travelcard.none) ? .semibold : .regular)
                }
            }
            TravelcardPicker(card: Binding(get: { fares.profile.travelcard }, set: { fares.setTravelcard($0) }))
        } header: { Text(line: "\(trip.from) → \(trip.to)").textCase(nil) } footer: {
            if fares.profile.travelcard == .ga { withGA } else { Text("Standard second-class fare") }
        }
    }

    private func propose() {
        let kept = fares.findConfirmed(id: id)
        entry.propose(kept == nil ? quote?.full : kept?.fare, half: false)
        entry.propose(kept == nil ? quote?.halfFare : kept?.halfFare, half: true)
    }

    /// (not which: nobody tells us)
    private var withGA: Text { Text("The GA includes most lines. Some mountain railways cost extra.") }

    @ViewBuilder private func footer(half: Bool) -> some View {
        if fares.profile.travelcard == .ga { withGA }
        else if (half ? quote?.halfFare : quote?.full) != nil { Text("Standard second-class fare") }
        else if let before = fares
            .routeFare(from: trip.from, to: trip.to) { Text("Saved on \(before.date). Enter the price for this trip.") }
        else { Text("Enter the price you paid, if known.") }
    }

    /// The price shown, and the other one as it was typed or is known.
    private func save(half: Bool) {
        guard entry.isSound(half: half) else { return }
        entry.dropUnsound(half: !half)
        propose() // (the fare came while the field was still being looked at)
        let full = entry.amount(half: false) ?? (half && !entry.isTyped(half: false) ? quote?.full : nil)
        let reduced = entry.amount(half: true) ?? (!half && !entry.isTyped(half: true) ? quote?.halfFare : nil)
        outcome = fares.confirm(
            from: trip.from,
            to: trip.to,
            departure: trip.departure,
            signature: trip.signature,
            fare: full,
            halfFare: reduced
        )
        if let outcome { AccessibilityNotification.Announcement(said(outcome)).post() }
    }

    private func felt(_ outcome: FareStore.Outcome?) -> Haptic? {
        switch outcome { case .saved,
             .updated: .success; case .duplicate: .warning; case .unavailable: .failure; case nil: nil }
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
