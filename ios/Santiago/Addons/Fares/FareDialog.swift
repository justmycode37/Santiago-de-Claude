import SwiftUI

/// "Fare suggestions" (`.fare-dialog` in pricing.css, src/extensions/fares/index.ts `openSuggestions`): from the trips confirmed in the last 30
/// days, which tickets or travelcard would pay off; under it the travel profile and the trips, folded. It comes up over everything.
struct FareDialog: View {
    /// What of it is unfolded as it opens.
    enum Part { case suggestions, profile, history }
    fileprivate enum Box: Hashable { case others, profile, history }

    @Environment(AppModel.self) private var app
    @Environment(FareStore.self) private var fares
    @State private var open: Set<Box>
    /// What was done last, and the way to take it back.
    @State private var status: (text: String, undo: (() -> Void)?)?

    init(_ part: Part) { _open = State(initialValue: part == .profile ? [.profile] : part == .history ? [.history] : []) }

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .circular)
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
            VStack(spacing: 0) {
                head
                ScrollViewReader { page in
                    // (32 under the top of the screen; on a phone whose clock is lower, under that)
                    FittedScroll(most: app.screen.size.height - max(32, app.screen.top) - 72 - (status == nil ? app.screen.foot : 52 + app.screen.foot)) {
                        VStack(alignment: .leading, spacing: 12) {
                            FareResults(open: $open) { box in
                                open.insert(box)
                                withAnimation { page.scrollTo(box, anchor: .top) }
                            }
                            FareDetails(isOpen: isOpen(.profile)) {
                                HStack(spacing: 10) {
                                    Text("Travel profile")
                                    Text(fares.profile.hasHalfFare == true ? "Half Fare" : "Full fare").type(13, 650).foregroundStyle(Palette.accentInk)
                                }
                            } content: { FareProfileForm { say($0) } }
                                .id(Box.profile)
                            FareDetails(isOpen: isOpen(.history)) { Text("\(Text("Trip history")) · \(fares.trips.count)") } content: { FareTrips { say($0, undo: $1) } }
                                .id(Box.history)
                        }
                        .padding(EdgeInsets(top: 16, leading: 18, bottom: status == nil ? max(20 - app.screen.foot, 0) : 12, trailing: 18))
                    }
                }
                if let status {
                    HStack {
                        Text(verbatim: status.text).type(14, 600, line: 20.3)
                        Spacer()
                        if let undo = status.undo { Button("Undo") { undo(); self.status = nil }.type(14, 600).buttonStyle(.setButton) }
                    }
                    .frame(minHeight: 20).padding(.horizontal, 18).padding(.bottom, max(20 - app.screen.foot, 8))
                }
            }
            .type(14, line: 20.3)
            .foregroundStyle(Palette.barText)
            .frame(maxWidth: 520)
            .background { shape.fill(Palette.sheetBg).overlay { shape.strokeBorder(Palette.hair, lineWidth: 1) }.ignoresSafeArea(edges: .bottom) }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }

    private var head: some View {
        HStack(spacing: 12) {
            Text("Fare suggestions").type(20, 700, tracking: -0.4).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button(action: close) {
                Text(verbatim: "×").type(26, 600, line: 26).frame(width: 44, height: 44).background(Palette.pressed, in: Circle())
            }
            .buttonStyle(PressFade())
            .accessibilityLabel("Close fare suggestions")
        }
        .padding(EdgeInsets(top: 14, leading: 19, bottom: 13, trailing: 19))
        .overlay(alignment: .bottom) { Palette.hair.frame(height: 1) }
    }

    private func isOpen(_ box: Box) -> Binding<Bool> { Binding { open.contains(box) } set: { if $0 { open.insert(box) } else { open.remove(box) } } }
    private func close() { app.fareDialog = nil }
    private func say(_ text: String, undo: (() -> Void)? = nil) {
        status = (text, undo)
        AccessibilityNotification.Announcement(text).post()
    }
}

// MARK: What would pay off

private struct FareResults: View {
    @Binding var open: Set<FareDialog.Box>
    /// Unfolds a part of the dialog and goes to it.
    let goTo: (FareDialog.Box) -> Void
    @Environment(FareStore.self) private var fares
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    private var months: Int { fares.profile.months ?? 1 }
    private var period: String { String(localized: "\(months) months") }

    var body: some View {
        let r = fares.recommendation()
        VStack(alignment: .leading, spacing: 10) {
            if let best = r.ranked.first {
                card(best, r)
                Text(verbatim: basis(r)).type(13, line: 18.85)
                if fares.profile.age == nil || fares.profile.covered == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Add your age and route coverage to compare eligible passes.").type(13, line: 18.85)
                        Button("Set travel profile") { goTo(.profile) }.buttonStyle(.fare)
                    }
                }
                if r.ranked.count > 1 {
                    FareDetails(isOpen: Binding { open.contains(.others) } set: { if $0 { open.insert(.others) } else { open.remove(.others) } }) { Text("Compare other options") } content: {
                        VStack(spacing: 0) { ForEach(r.ranked.dropFirst()) { other($0, isLast: $0 == r.ranked.last) } }
                    }
                }
                Text("Estimates repeat your recent travel pattern. Check fares and validity with SBB.").type(13, line: 18.85)
            } else { nothingYet(r) }
            if let route = r.repeatedRoute {
                Text("\(route.from) ↔ \(route.to) on \(route.dayCount) of the last 30 days. \(link("Check monthly or yearly point-to-point and regional travelcard prices on SBB", FareRecommender.regionalURL, font: .web(13 * scale, 600)))")
                    .type(13, line: 18.85).tint(Palette.accentInk)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func card(_ best: FareOffer, _ r: FareRecommendation) -> some View {
        FareCard {
            Text(r.ranked.count > 1 ? "Suggested for your second-class trips" : "Your second-class ticket estimate").type(14, 650, line: 20.3).foregroundStyle(Palette.accentInk)
            Text(verbatim: best.title).type(19, 700, line: 23.75).accessibilityAddTraits(.isHeader)
            Text(line: "\(best.cost.chf) · \(period)").type(19, 700, line: 27.55).monospacedDigit()
            Text(verbatim: best.detail)
            OfferLink(offer: best).padding(.top, 4)
            let savings = ((r.monthlySpend * Double(months) - best.cost) * 100).rounded() / 100
            if savings > 0 {
                Text("Estimated savings of \(savings.chf) over \(period) compared with buying the same route tickets.").type(13, line: 18.85)
            }
        }
    }

    private func basis(_ r: FareRecommendation) -> String {
        let days = String(localized: "Last 30 days · \(r.dayCount) priced travel days · \(r.monthlySpend.chf) in estimated route tickets.")
        return r.missingCount == 0 ? days : days + " " + String(localized: "\(r.missingCount) travel days have missing fares.")
    }

    private func other(_ offer: FareOffer, isLast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) { name(offer).fixedSize(); Spacer(minLength: 0); price(offer) }
                VStack(alignment: .leading, spacing: 8) { name(offer); price(offer) }
            }
            Text(verbatim: offer.detail).type(13, line: 18.85)
            OfferLink(offer: offer)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 10)
        .padding(.bottom, isLast ? 0 : 9)
        .overlay(alignment: .top) { Palette.hair.frame(height: 1) }
    }
    private func name(_ offer: FareOffer) -> some View { Text(verbatim: offer.title).type(14, 700, line: 20.3) }
    private func price(_ offer: FareOffer) -> some View { Text(verbatim: offer.cost.chf).type(14, 650, line: 20.3).monospacedDigit().fixedSize() }

    private func nothingYet(_ r: FareRecommendation) -> some View {
        FareCard {
            Text(r.tripCount > 0 ? "Add fares to compare tickets" : "No recent trips").type(19, 700, line: 23.75).accessibilityAddTraits(.isHeader)
            Text(r.tripCount > 0 ? "Enter ticket prices for your recent trips in Trip history."
                 : fares.trips.isEmpty ? "Tap the fare below Get ticket on a journey, then choose Confirm trip."
                 : "Suggestions use confirmed rides that departed within the last 30 days.")
            if r.tripCount > 0 {
                if fares.profile.hasHalfFare != true, fares.trips.contains(where: { $0.fare == nil && $0.halfFare != nil }) {
                    Text("If you already have Half Fare, select it in your travel profile to use saved reduced fares.")
                }
                Button("Edit trip fares") { goTo(.history) }.buttonStyle(.fare)
            }
        }
    }
}

/// The card with the suggestion (`.fare-card`).
private struct FareCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .circular)
        VStack(alignment: .leading, spacing: 5) { content }
            .padding(.horizontal, 17).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.sheetBg.mix(with: Palette.accentInk, by: 0.09, in: .device), in: shape)
            .overlay { shape.strokeBorder(Palette.hair, lineWidth: 1) }
    }
}

private struct OfferLink: View {
    let offer: FareOffer
    var body: some View {
        Text(link("View on SBB", offer.url)).type(14, 600, line: 20.3).tint(Palette.accentInk).accessibilityLabel("View \(offer.title) on SBB")
    }
}

/// Words that lead to a page of SBB's (`.fare-dialog a`).
private func link(_ words: LocalizedStringResource, _ url: String, font: Font? = nil) -> AttributedString {
    var text = AttributedString(localized: words)
    text.link = URL(string: url)
    text.underlineStyle = .single
    text.font = font
    return text
}

/// What folds (`details`): its words behind a small triangle, and under them what they are about.
private struct FareDetails<Title: View, Content: View>: View {
    @Binding var isOpen: Bool
    @ViewBuilder let title: Title
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .circular)
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Triangle().fill(Palette.barText).frame(width: 7, height: 8).rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
                    title.type(14, 650, line: 20.3)
                }
                .padding(12).frame(maxWidth: .infinity, minHeight: 44.8, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.feltPlain)
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            if isOpen { content.frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 8, leading: 12, bottom: 12, trailing: 12)) }
        }
        .padding(1)
        .background(Palette.sheetBg, in: shape)
        .overlay { shape.strokeBorder(Palette.hair, lineWidth: 1) }
    }

    private struct Triangle: Shape {
        func path(in r: CGRect) -> Path { Path { $0.addLines([r.origin, CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.minX, y: r.maxY)]); $0.closeSubpath() } }
    }
}

// MARK: The travel profile

private struct FareProfileForm: View {
    let say: (String) -> Void
    @Environment(FareStore.self) private var fares
    @State private var draft = FareProfile()
    @State private var typed = (age: "", months: "", group: "", saverFull: "", saverHalf: "")
    @State private var opensSaver = false

    var body: some View {
        let age = Int(typed.age), isYoung = age.map { (16..<25).contains($0) } == true, group = Int(typed.group) ?? 1
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                FareCheck("I have a valid Half Fare Travelcard for this period", weight: 650, isOn: flag(\.hasHalfFare))
                Text("Select and save to show Half Fare ticket prices. Clear and save to show full fares.").type(13, line: 18.85)
            }
            .padding(.bottom, 11)
            .overlay(alignment: .bottom) { Palette.hair.frame(height: 1) }
            FareFields {
                FareInput("Age (16+)", text: $typed.age, isWhole: true)
                FareInput("Months to compare", text: $typed.months, isWhole: true)
                if isYoung { FareInput("Group size", text: $typed.group, isWhole: true) }
            }
            if age == 64 { senior }
            FareCheck("All routes are within the GA validity area", isOn: flag(\.covered))
            if isYoung, group > 1 { FareCheck("Everyone is under 25 and travels together on every projected travel day", isOn: flag(\.allUnder25)) }
            if draft.covered == true {
                FareDetails(isOpen: $opensSaver) { Text("Saver Day Pass quotes") } content: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Optional. Enter quotes only if you expect those fares on the days you travel.").type(13, line: 18.85)
                        FareFields {
                            FareInput("Full fare (CHF)", text: $typed.saverFull)
                            FareInput("Half Fare (CHF)", text: $typed.saverHalf)
                        }
                    }
                }
            }
            Button("Save profile") { save(isYoung: isYoung, group: group) }.buttonStyle(.fare(isMain: true))
        }
        .onAppear {
            draft = fares.profile
            typed = (draft.age.map(String.init) ?? "", String(draft.months ?? 1), String(draft.groupSize ?? 1), FareInput.text(draft.saver?.full), FareInput.text(draft.saver?.half))
        }
    }

    private var senior: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Eligible for the GA Senior rate?").type(14, line: 20.3).accessibilityHidden(true)
            Menu {
                Picker("Eligible for the GA Senior rate?", selection: $draft.seniorEligibility) {
                    Text("Select eligibility").tag(Bool?.none)
                    Text("Yes").tag(Bool?.some(true))
                    Text("No").tag(Bool?.some(false))
                }
            } label: {
                HStack {
                    draft.seniorEligibility.map { $0 ? Text("Yes") : Text("No") } ?? Text("Select eligibility")
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.web(12, 600))
                }
                .type(16, 600, line: 23.2).foregroundStyle(Palette.barText).modifier(FareInput.Box())
            }
            .haptic(.select, trigger: draft.seniorEligibility)
            .accessibilityLabel("Eligible for the GA Senior rate?")
        }
    }

    private func flag(_ key: WritableKeyPath<FareProfile, Bool?>) -> Binding<Bool> {
        Binding { draft[keyPath: key] == true } set: { draft[keyPath: key] = $0 }
    }

    private func save(isYoung: Bool, group: Int) {
        var p = draft
        (p.age, p.months, p.groupSize) = (Int(typed.age), Int(typed.months) ?? 1, group)
        if let age = p.age, !(16...130).contains(age) { return say(String(localized: "Enter an age from 16 to 130.")) }
        if !isYoung || group < 2 { p.allUnder25 = false }
        if p.age != 64 { p.seniorEligibility = nil }
        p.saver = .init(full: FareInput.amount(typed.saverFull), half: FareInput.amount(typed.saverHalf))
        guard fares.setProfile(p) else { return say(String(localized: "Could not save your travel profile.")) }
        Haptics.play(.success)
        say(String(localized: "Travel profile saved."))
    }
}

// MARK: The trips

private struct FareTrips: View {
    let say: (String, (() -> Void)?) -> Void
    @Environment(FareStore.self) private var fares
    @State private var asksToClear = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            if fares.trips.isEmpty { Text("Confirmed journeys will appear here.").type(13, line: 18.85) } else {
                ForEach(fares.trips) { TripFares(trip: $0, say: say) }
                if asksToClear {
                    Text("Remove all confirmed trips from this device?")
                    HStack {
                        Button("Cancel") { asksToClear = false }.buttonStyle(.fare)
                        Spacer()
                        Button("Clear all trips") {
                            fares.clear()
                            asksToClear = false
                            Haptics.play(.success)
                            say(String(localized: "Trip history cleared."), nil)
                        }
                        .buttonStyle(.fare)
                    }
                } else { Button("Clear trip history") { asksToClear = true }.buttonStyle(.fare) }
            }
        }
    }
}

/// A trip kept, with its two prices (`.fare-trip`).
private struct TripFares: View {
    let trip: FareTrip
    let say: (String, (() -> Void)?) -> Void
    @Environment(FareStore.self) private var fares
    @State private var full: String
    @State private var half: String

    init(trip: FareTrip, say: @escaping (String, (() -> Void)?) -> Void) {
        (self.trip, self.say) = (trip, say)
        (_full, _half) = (State(initialValue: FareInput.text(trip.fare)), State(initialValue: FareInput.text(trip.halfFare)))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .circular)
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(line: "\(trip.from) → \(trip.to)").type(14, 700, line: 20.3)
                Text(verbatim: trip.date).type(13, line: 18.85)
            }
            .accessibilityElement(children: .combine)
            FareFields {
                FareInput("Full fare (CHF)", text: $full)
                FareInput("Half Fare (CHF)", text: $half)
            }
            HStack(spacing: 8) {
                Button("Save fares") {
                    let isKept = fares.update(id: trip.id, fare: FareInput.amount(full), halfFare: FareInput.amount(half))
                    if isKept { Haptics.play(.success) }
                    say(isKept ? String(localized: "Fares saved.") : String(localized: "Could not save fares."), nil)
                }
                .buttonStyle(.fare(isMain: true))
                Spacer()
                Button("Remove") {
                    guard let gone = fares.remove(id: trip.id) else { return say(String(localized: "Could not remove this trip."), nil) }
                    say(String(localized: "Trip removed.")) { [fares] in fares.restore(gone) }
                }
                .buttonStyle(.fare)
                .accessibilityLabel("Remove \(trip.from) to \(trip.to) on \(trip.date)")
            }
        }
        .padding(13)
        .background(Palette.rowBg, in: shape)
        .overlay { shape.strokeBorder(Palette.hair, lineWidth: 1) }
    }
}

// MARK: Its controls

/// Fields side by side, two in a row (`.fare-fields`); below each other with very large text.
struct FareFields<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: size.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 8) { content }
    }
}

/// A number with its name over it (`.fare-fields label`).
struct FareInput: View {
    let label: LocalizedStringKey
    @Binding var text: String
    /// No decimals.
    var isWhole = false

    init(_ label: LocalizedStringKey, text: Binding<String>, isWhole: Bool = false) { (self.label, _text, self.isWhole) = (label, text, isWhole) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).type(13, 600, line: 18.85).accessibilityHidden(true)
            TextField(text: $text, prompt: Text(verbatim: "")) { Text(label) }
                .type(16, 600, line: 23.2).foregroundStyle(Palette.barText)
                .keyboardType(isWhole ? .numberPad : .decimalPad)
                .modifier(Box())
        }
    }

    struct Box: ViewModifier {
        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .circular)
            content.padding(.horizontal, 9).padding(.vertical, 7).frame(minHeight: 39.2).background(Palette.sheetBg, in: shape).overlay { shape.strokeBorder(Palette.hair, lineWidth: 1) }
                .contentShape(Rectangle())
        }
    }

    /// The price typed, with a point or a comma; nil: none.
    static func amount(_ text: String) -> Double? { Double(text.trimmingCharacters(in: .whitespaces).replacing(",", with: ".")).flatMap { $0 >= 0 ? $0 : nil } }
    static func text(_ amount: Double?) -> String { amount.map { $0.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_CH"))) } ?? "" }
}

/// A box to tick (`.fare-check`); the whole line is it.
private struct FareCheck: View {
    let title: LocalizedStringKey
    var weight = 400
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, weight: Int = 400, isOn: Binding<Bool>) { (self.title, self.weight, _isOn) = (title, weight, isOn) }

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 5, style: .circular).fill(isOn ? Palette.userBlue : Palette.sheetBg)
                    .overlay { if isOn { Icon(WebIcon.K.check, size: 14, line: 3).foregroundStyle(.white) } else { RoundedRectangle(cornerRadius: 5, style: .circular).strokeBorder(Palette.barSecondary, lineWidth: 1) } }
                    .frame(width: 20, height: 20)
                Text(title).type(14, weight, line: 20.3).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.feltPlain)
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
    }
}

/// `.fare-dialog button`; `isMain`: what sends the form.
struct FareButtonStyle: PrimitiveButtonStyle {
    var isMain = false

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look(isMain: isMain)) }

    private struct Look: ButtonStyle {
        let isMain: Bool
        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .circular)
            configuration.label.type(14, 600, line: 20.3).foregroundStyle(isMain ? Palette.accentInk : Palette.barText)
                .padding(.horizontal, 13).padding(.vertical, 8).frame(minHeight: 44)
                .background(Palette.pressed, in: shape).overlay { shape.strokeBorder(Palette.hair, lineWidth: 1) }
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

extension PrimitiveButtonStyle where Self == FareButtonStyle {
    static var fare: FareButtonStyle { FareButtonStyle() }
    static func fare(isMain: Bool) -> FareButtonStyle { FareButtonStyle(isMain: isMain) }
}
