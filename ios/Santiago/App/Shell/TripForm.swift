import SwiftUI

/// The search bar, and with a trip open its card: where from, by which stop, where to, and under them when, the stay and the options
/// (index.html `.trip`, src/app/trip-ends.ts). In the home sheet it is one large field.
struct TripForm: View {
    var isHome = false
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search

    private var isPlan: Bool { !isHome && app.hasTripFields && search.assigning == nil }

    /// `stop`: one of several stops on the way.
    private enum Line: Hashable { case end(SearchField), stop(Int) }
    private var lines: [Line] {
        guard isPlan else { return [.end(.to)] }
        // (several step aside while something is typed)
        let vias: [Line] = isTyped(.via) || app.vias.count == 1 ? [.end(.via)] : app.searching ? [] : app.vias.indices.map { .stop($0) }
        return [.end(.from)] + vias + [.end(.to)]
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(lines, id: \.self) { line in
                    Group { switch line { case .end(let end): row(end); case .stop(let n): ViaStopRow(n: n) } }
                        .overlay(alignment: .top) { if line != lines.first { Palette.hair.frame(height: 1).padding(.leading, 46) } }
                }
            }
            .padding(.trailing, 54)
            .overlay(alignment: .trailing) { button.padding(.trailing, isHome ? 5 : 2) }
            if isPlan, !app.searching { TripChips() }
        }
        .surface(isHome ? Palette.pressed : Palette.barBg, in: RoundedRectangle(cornerRadius: isHome ? 15 : 18, style: .circular), shadow: isHome ? nil : .shadow)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2) // (larger, half a word would fill it)
    }

    private func isTyped(_ end: SearchField) -> Bool { !isHome && app.searching && search.field == end }

    // MARK: A field

    private func row(_ end: SearchField) -> some View {
        HStack(spacing: 0) {
            pin(end).padding(.trailing, 3)
            if isTyped(end) {
                SearchInput(prompt: prompt(end), label: label(end), weight: weight(end)).fieldInset(17).frame(minHeight: height).id(end)
            } else {
                Button { search.begin(end) } label: { said(end).fieldInset(isHome ? 21 : 17).frame(maxWidth: .infinity, minHeight: height, alignment: .leading).contentShape(Rectangle()) }
                    .buttonStyle(.feltPlain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label(end))
                    .accessibilityValue(name(end).map { Text(verbatim: $0) } ?? prompt(end))
                    .accessibilityHint("Opens the search")
                    .accessibilityAddTraits(.isButton)
            }
            if isTyped(end) ? !search.query.isEmpty : name(end) != nil { clear(end) }
        }
        .padding(.leading, isHome ? 7 : 3)
        .frame(minHeight: height)
    }
    private var height: CGFloat { isHome ? 54 : 46 }

    private func name(_ end: SearchField) -> String? {
        guard isPlan else { return isHome || end != .to || search.assigning != nil ? nil : search.openName }
        switch end {
        case .from: return app.shownFrom?.shownName
        case .via: return app.vias.first?.place.title
        case .to: return app.shownTo?.shownName
        }
    }

    private func prompt(_ end: SearchField) -> Text {
        if app.searching, let role = search.assigning, !isHome { return Text(role.searchPrompt) }
        switch end {
        case .from: return Text("Your location")
        case .via: return store.features.contains("via_place") ? Text("Via stop") : Text("Via station")
        case .to: return Text("Where to?")
        }
    }

    private func label(_ end: SearchField) -> Text {
        if app.searching, let role = search.assigning, !isHome { return Text(role.searchPrompt) }
        switch end {
        case .from: return Text("Starting point")
        case .via: return Text("Via stop")
        case .to: return Text("Destination")
        }
    }

    @ViewBuilder private func said(_ end: SearchField) -> some View {
        let name = name(end), text = name.map { Text(verbatim: $0) } ?? prompt(end)
        Group {
            if isHome { text.type(21, 720).foregroundStyle(Palette.barText) } else {
                // ("Your location" stands for a place)
                text.type(17, weight(end))
                    .foregroundStyle(end == .from && name != nil || end != .from && name == nil ? Palette.barSecondary : Palette.barText)
            }
        }
        .lineLimit(1)
    }
    private func weight(_ end: SearchField) -> Int { isPlan && end == .to ? 650 : 400 }

    /// The field's pin: a tap on it, and the next one on the map is that place.
    private func pin(_ end: SearchField) -> some View {
        let isArmed = search.pickingOnMap == .trip(end)
        return Button { isArmed ? search.leavePicking() : search.pickOnMap(.trip(end)) } label: {
            Group {
                if search.isSubmitting, isTyped(end) { ProgressView().controlSize(.small) } else {
                    Icon(.pin(end), width: isHome ? 18 : 15, height: isHome ? 22 : 19)
                }
            }
            .frame(width: 32, height: 32)
            .background(Palette.pressed, in: Circle())
            .overlay { if isArmed { Circle().inset(by: -1.25).stroke(Palette.you, lineWidth: 2.5) } }
            .frame(width: 40, height: 40)
            .contentShape(Rectangle().inset(by: -2))
        }
        .buttonStyle(PressFade())
        .disabled(end == .via && !store.features.contains("via_place"))
        .accessibilityLabel("Pick a spot on the map")
        .accessibilityValue(label(end))
        .accessibilityAddTraits(isArmed ? .isSelected : [])
    }

    private func clear(_ end: SearchField) -> some View {
        Button { isTyped(end) ? search.type("") : search.clear(end) } label: {
            ClearDisc()
        }
        .buttonStyle(PressFade())
        .accessibilityLabel(end == .from ? "Start from where you are" : end == .via ? "Remove the via stop" : "Clear the destination")
    }

    // MARK: The button beside the fields

    /// The way there from somewhere else; with both ends on show it swaps them.
    private var button: some View {
        Button(action: go) {
            Icon(isPlan ? WebIcon.Bar.swap : WebIcon.Bar.plan, size: 20, line: 2.2).foregroundStyle(Palette.icon)
                .frame(width: 36, height: 36).background(isPlan ? Palette.pressed : .clear, in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(PressFade())
        .accessibilityLabel(isPlan ? "Swap start and destination" : place == nil ? "Choose where the trip starts" : "Directions")
    }

    private var place: AppPlace? { if case .place(let p) = app.inSheet { p } else { nil } }

    private func go() {
        if !isPlan { return if let place { search.directions(to: place) } else { app.open(.journeys) } }
        Haptics.play(.swap)
        switch search.swapEnds() {
        case .trip: app.planTripAgain()
        case .asksDestination: search.clear(.to)
        case .sameSpot, nil: break
        }
    }
}

private extension View {
    /// Safari on the iPhone sets the text of a search field in by half its size, and a little higher.
    func fieldInset(_ size: CGFloat) -> some View { padding(.leading, size * 0.51).offset(y: -1) }
}

struct ClearDisc: View {
    var body: some View {
        Icon(WebIcon.Bar.clear, size: 8, line: 2).foregroundStyle(Palette.barBg).frame(width: 18, height: 18).background(Palette.clearBg, in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

/// One of several stops on the way: the arrow changes places with the one above (the first: below), its name over its stay sets the stay.
private struct ViaStopRow: View {
    let n: Int
    @Environment(AppModel.self) private var app

    var body: some View {
        let rows = app.vias.rows
        // (the row goes with its stop)
        if rows.indices.contains(n) {
            let row = rows[n], via = row.via
            HStack(spacing: 0) {
                Button { app.change(row, .swap) { $0.move(at: $1, to: n == 0 ? $1 + 1 : $1 - 1) } } label: {
                    Icon(n == 0 ? WebIcon.Station.down : WebIcon.Station.up, size: 17, line: 2.2).foregroundStyle(Palette.icon)
                        .frame(width: 32, height: 32).background(Palette.pressed, in: Circle())
                        .frame(width: 40, height: 40).contentShape(Rectangle().inset(by: -2))
                }
                .buttonStyle(PressFade())
                .accessibilityLabel(n == 0 ? "Move the via stop down" : "Move the via stop up")
                .accessibilityValue(Text(verbatim: via.place.title))
                .padding(.trailing, 3)
                StayMenu(row: row) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: via.place.title).type(17).foregroundStyle(Palette.barText)
                        Text(verbatim: JourneyVia.stayText(via.stayS, chip: true)).type(13).foregroundStyle(Palette.barSecondary)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .contentShape(Rectangle())
                }
                Button { app.change(row, .select) { $0.drop(at: $1) } } label: { ClearDisc() }
                    .buttonStyle(PressFade())
                    .accessibilityLabel("Remove the via stop")
                    .accessibilityValue(Text(verbatim: via.place.title))
            }
            .padding(.leading, 3)
        }
    }
}

private extension AppModel {
    /// A tap on the row of a stop on the way is for the stop it was drawn with, wherever that is by now (`how` has its place); once that has gone
    /// it changes nothing.
    func change(_ row: JourneyVia.Row, _ felt: Haptic, _ how: (inout [JourneyVia], Int) -> Void) {
        var new = vias
        guard let i = new.index(of: row) else { return }
        how(&new, i)
        guard new != vias else { return }
        Haptics.play(felt)
        change(vias: new)
    }
}

/// Sets the least time at a stop on the way.
private struct StayMenu<Label: View>: View {
    let row: JourneyVia.Row
    @ViewBuilder let label: () -> Label
    @Environment(AppModel.self) private var app

    var body: some View {
        let now = row.via.stayS
        Menu {
            Picker("Minimum stay at the via stop", selection: Binding { now } set: { stay in app.change(row, .select) { $0.setStay(stay, at: $1) } }) {
                ForEach(JourneyVia.stays(with: now, room: app.vias.room(at: row.i)), id: \.self) { Text(verbatim: JourneyVia.stayText($0)).tag($0) }
            }
        } label: { label() }
            .accessibilityLabel("Minimum stay at the via stop")
            .accessibilityValue(Text(verbatim: JourneyVia.stayText(now)))
    }
}

/// The field that is typed in. What it said is chosen, so that the first letter takes its place.
private struct SearchInput: View {
    let prompt: Text, label: Text, weight: Int
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @State private var selection: TextSelection?
    @FocusState private var isTyping: Bool

    var body: some View {
        TextField(text: Binding { search.query } set: { if $0 != search.query { search.type($0) } }, selection: $selection, prompt: prompt.foregroundStyle(Palette.barSecondary)) { label }
            .accessibilityLabel(label) // (said here: the field does not pass its own on)
            .type(17, weight).foregroundStyle(Palette.barText).tint(Palette.accentInk)
            .focused($isTyping)
            .submitLabel(.search)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit { search.submitTyped() }
            .onAppear { isTyping = true }
            // (once it has the keyboard: with that the field sets the cursor itself, after what it says)
            .onChange(of: isTyping) { _, isTyping in
                guard isTyping, search.isUntouched else { return }
                Task {
                    let text = search.query
                    if search.isUntouched { selection = TextSelection(range: text.startIndex..<text.endIndex) }
                }
            }
            .onChange(of: search.wantsField) { _, _ in isTyping = true }
            // (as Safari has it over the keyboard: beside the results there is little of the map to tap on)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button { Haptics.play(.select); app.leaveSearch() } label: { Image(systemName: "checkmark") }.accessibilityLabel("Done")
                }
            }
    }
}

/// "Leave now ⌄ · + Via · Options", and "Close" while there are no journeys to close.
private struct TripChips: View {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search

    var body: some View {
        // (what is changed under way leaves now, whatever was picked for another trip)
        let time = (app.isTripUnderWay ? JourneyTimeQuery() : store.query).title
        HStack(alignment: .bottom, spacing: 6) {
            if app.shownTo != nil {
                WrapLayout(spacing: 6, lineSpacing: 14) {
                    chip(Text(verbatim: time), opens: true) {
                        app.planFromGuide()
                        app.tripSheet = .time
                    }
                    .accessibilityLabel(Text("Change the time: \(time)"))
                    if app.vias.count < JourneyVia.most, !app.editsVia, store.features.contains("via"), store.join == nil {
                        chip(Text("Via"), WebIcon.Bar.plus, size: 16) { search.begin(.via, isMore: !app.vias.isEmpty) }.accessibilityLabel("Add a via stop")
                    }
                    if app.vias.count == 1, let row = app.vias.rows.first {
                        StayMenu(row: row) { words(Text(verbatim: JourneyVia.stayText(row.via.stayS, chip: true)), WebIcon.K.clock, size: 16, opens: true) }
                    }
                    chip(Text("Options"), WebIcon.Bar.options, size: 12) { app.openSettings(at: .access) }.accessibilityHint("Walking and accessibility")
                }
            }
            Spacer(minLength: 0)
            if app.shownTo == nil {
                Button { app.closeTrip() } label: { Text("Close").type(14, 600).foregroundStyle(Palette.accentInk).padding(.horizontal, 7).frame(minHeight: 30).contentShape(Rectangle().inset(by: -7)) }
                    .buttonStyle(PressFade())
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private func chip(_ text: Text, _ icon: WebIcon? = nil, size: CGFloat = 12, opens: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { words(text, icon, size: size, opens: opens) }.buttonStyle(PressFade())
    }

    private func words(_ text: Text, _ icon: WebIcon?, size: CGFloat, opens: Bool = false) -> some View {
        HStack(spacing: 5) {
            if let icon { Icon(icon, size: size, line: size > 12 ? 2.2 : 2.6).padding(.leading, size > 12 ? -3 : 0) }
            text.type(14, 600).lineLimit(1).contentTransition(.numericText())
            if opens { Icon(WebIcon.Bar.chevron, size: 12, line: 2.6) }
        }
        .foregroundStyle(Palette.accentInk)
        .padding(.horizontal, 7)
        .frame(minHeight: 30)
        .contentShape(Rectangle().inset(by: -7))
    }
}

extension WebIcon {
    /// The trip's pins (`.pin-art`): the start's is white with an ink line, the one of the stop on the way has a yellow eye, the destination's
    /// is ink all over.
    static func pin(_ end: SearchField) -> WebIcon {
        let drop = "M13 34C10 25 0 20 0 13C0 5.82 5.82 0 13 0C20.18 0 26 5.82 26 13C26 20 16 25 13 34Z", eye = "M18 13C18 15.76 15.76 18 13 18C10.24 18 8 15.76 8 13C8 10.24 10.24 8 13 8C15.76 8 18 10.24 18 13Z"
        let ink = Color(light: 0x14161A, dark: 0xF2F3F5), ground = Color(light: 0xFFFFFF, dark: 0x14161A)
        func line(_ d: String, _ width: CGFloat, _ color: Color) -> Part { var p = Part.line(d, width: width); p.color = color; return p }
        let parts: [Part] = switch end {
        case .from: [.fill(drop, color: ground), line(drop, 3.5, ink), .fill(eye, color: ink)]
        case .via: [.fill(drop, color: ground), line(drop, 3.5, ink), .fill(eye, color: Palette.sun), line(eye, 2, Color(light: 0x14161A, dark: 0x14161A, opacity: (1, 0)))]
        case .to: [.fill(drop, color: ink), .fill(eye, color: Color(light: 0xFFD34B, dark: 0x14161A))]
        }
        return WebIcon(box: CGRect(x: -2, y: -2, width: 30, height: 38), width: 2.4, parts)
    }
}
