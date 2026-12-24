import SwiftUI

/// The trip as the fare history keeps it: from the first stop to the last, with what it is made of.
nonisolated struct FareSubject: Equatable, Sendable {
    var from: String, to: String, departure: Date, signature: String
    var id: String { FareStore.tripID(from: from, to: to, departure: departure, signature: signature) }

    init?(_ j: Journey) {
        guard let a = j.rides.first?.from, let b = j.rides.last?.to, let dep = a.timetabledDep ?? a.expectedDep else { return nil }
        (from, to, departure) = (a.stopName, b.stopName, Date(kante: dep))
        signature = j.rides.map { "\($0.line.label),\($0.from.stopName),\($0.to.stopName),\($0.from.timetabledDep ?? 0)" }.joined(separator: ";")
    }
}

/// What the journey costs, under its other actions (`.ticket-fare-row`): "CHF 12.40  Half Fare · 2nd class", once it is certain. With trip history on
/// it unfolds, to keep the trip on this device with the price paid (`tripForm` of src/extensions/fares/index.ts).
struct JourneyFare: View {
    let journey: Journey
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(FareStore.self) private var fares
    @State private var isOpen: Bool
    /// What was typed in place of the fare that is known.
    @State private var typed: String?
    @State private var isAsking = false
    @State private var status: String?

    init(journey: Journey) {
        self.journey = journey
        #if DEBUG
        _isOpen = State(initialValue: JourneyScenes.unfolded.contains("fare"))
        #else
        _isOpen = State(initialValue: false)
        #endif
    }

    private var half: Bool { fares.profile.hasHalfFare == true }
    private var quote: FareQuote? { store.fares[journey.ridesKey] }

    var body: some View {
        if let trip = FareSubject(journey) {
            let before = fares.routeFare(from: trip.from, to: trip.to), shown = FareQuote.shown(quote, saved: half ? before?.0.halfFare : before?.0.fare, halfFare: half)
            if fares.keeping() {
                Button { isOpen.toggle() } label: {
                    HStack(spacing: 10) {
                        if let shown { price(shown) } else { (TicketLink.url(for: journey) != nil ? Text("Check fare on SBB") : Text("Trip fares")).type(13, line: 17.55).foregroundStyle(Palette.ink2) }
                        Spacer(minLength: 0)
                        chevron
                    }
                    .padding(.vertical, 5).padding(.horizontal, 8).frame(minHeight: 44)
                    .background(Palette.tonal, in: RoundedRectangle(cornerRadius: 8, style: .circular))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.feltPlain)
                .accessibilityHint("Fare options")
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                if isOpen { form(trip, saved: before?.date, shown) }
            } else if let shown {
                price(shown).padding(.vertical, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            }
        }
    }

    private func price(_ shown: FareQuote.Shown) -> some View {
        WrapLayout(spacing: 9, lineSpacing: 2) {
            Text(verbatim: shown.price).type(13, 600, line: 17.55).foregroundStyle(Palette.ink)
            Text(verbatim: shown.rate).type(13, line: 17.55).foregroundStyle(Palette.ink2)
        }
        .accessibilityElement(children: .combine)
    }

    /// `.ticket-fare-chevron`: the lower right corner of a square of 7, turned.
    private var chevron: some View {
        Path { $0.addLines([CGPoint(x: 6.25, y: 0), CGPoint(x: 6.25, y: 6.25), CGPoint(x: 0, y: 6.25)]) }
            .stroke(Palette.ink, lineWidth: 1.5)
            .frame(width: 7, height: 7)
            .rotationEffect(.degrees(isOpen ? 225 : 45))
            .padding(isOpen ? EdgeInsets(top: 3, leading: 3, bottom: 0, trailing: 3) : EdgeInsets(top: 0, leading: 3, bottom: 3, trailing: 3))
            .accessibilityHidden(true)
    }

    // MARK: The trip's own fare

    private func form(_ trip: FareSubject, saved date: String?, _ shown: FareQuote.Shown?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .circular), kept = fares.findConfirmed(id: trip.id)
        return VStack(alignment: .leading, spacing: 0) {
            if shown?.isLive != true {
                (shown != nil && date != nil ? Text("Saved on \(date!). Enter the price for this trip.") : Text("Enter the price you paid, if known."))
                    .foregroundStyle(Palette.ink2).padding(.bottom, 8)
            }
            VStack(alignment: .leading, spacing: 3) {
                let name: LocalizedStringKey = half ? "Half Fare (CHF)" : "Full fare (CHF)", field = RoundedRectangle(cornerRadius: 8, style: .circular)
                Text(name).accessibilityHidden(true)
                TextField(text: Binding { typed ?? known(kept) } set: { if $0 != typed ?? known(kept) { typed = $0 } }, prompt: nil) { Text(name) }
                    .type(16, line: 20).foregroundStyle(Palette.ink).keyboardType(.decimalPad)
                    .padding(8).background(Palette.tonal, in: field).overlay { field.strokeBorder(Palette.line, lineWidth: 1) }
            }
            WrapLayout(spacing: 10, lineSpacing: 10) {
                Button(kept == nil ? "Confirm trip" : "Save fares") { save(trip) }.buttonStyle(.pill(haptic: nil, ground: Palette.card)).disabled(isAsking)
                Button { app.fareDialog = .suggestions } label: { Text("Fare suggestions").underline().padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(PressFade())
            }
            .padding(.top, 8)
            if let status { Text(verbatim: status).padding(.top, 6) }
        }
        .type(13, line: 16.25).foregroundStyle(Palette.ink)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11).padding(.horizontal, 13)
        .background(Palette.surface, in: shape)
        .overlay { shape.strokeBorder(Palette.line, lineWidth: 1) }
        .padding(.top, 5).padding(.bottom, 7)
    }

    /// The price of this trip as far as it is known: the one kept with it, else today's.
    private func known(_ kept: FareTrip?) -> String {
        let fare = kept.map { half ? $0.halfFare : $0.fare } ?? (half ? quote?.halfFare : quote?.full)
        return fare.map { String(format: "%.2f", $0) } ?? ""
    }

    /// Keeps the trip with the price shown; the other one stays as it is known.
    private func save(_ trip: FareSubject) {
        Task {
            if quote == nil, fares.findConfirmed(id: trip.id) == nil {
                (isAsking, status) = (true, String(localized: "Checking the fare…"))
                await store.loadFare(journey)
                isAsking = false
            }
            let kept = fares.findConfirmed(id: trip.id)
            let amount = typed.map { FareInput.amount($0) }
            func price(_ known: Double?, isShown: Bool) -> Double? { isShown ? amount ?? known : known }
            let outcome = fares.confirm(from: trip.from, to: trip.to, departure: trip.departure, signature: trip.signature,
                                        fare: price(kept.map(\.fare) ?? quote?.full, isShown: !half), halfFare: price(kept.map(\.halfFare) ?? quote?.halfFare, isShown: half))
            if outcome != .unavailable { typed = nil }
            let words = switch outcome {
            case .saved: String(localized: "Trip saved to your trip history")
            case .duplicate: String(localized: "Trip already saved")
            case .updated: String(localized: "Saved fares updated")
            case .unavailable: String(localized: "Could not save this trip on this device")
            }
            Haptics.play(outcome == .unavailable ? .failure : outcome == .duplicate ? .warning : .success)
            status = words
            AccessibilityNotification.Announcement(words).post()
        }
    }
}
