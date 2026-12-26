import SwiftUI

/// "Depart at" or "Arrive by" a date and a time (`#tSheet`, src/app/time-picker.ts): a card that comes up over the darkened app. Both are Swiss, as
/// the timetable is, whatever zone the phone is in, and within the days the timetable has.
struct JourneyTimeSheet: View {
    let query: JourneyTimeQuery
    var meta: Kante_V1_Meta?
    /// The journey on show: its times are where the picker starts.
    var journey: JourneyTimeline?
    /// Its departure or its arrival was tapped; nil: the way it was asked for last.
    var arrives: Bool?
    let onSearch: (JourneyTimeQuery) -> Void
    let onClose: () -> Void

    static let arriveByKey = "santiago.journey-time.arriveBy"
    /// The way last asked for, for the next time ("Reset all settings" forgets it).
    @AppStorage(Self.arriveByKey) private var lastArriveBy = false
    @State private var arriveBy = false
    @State private var date = AppClock.now
    @Environment(\.dynamicTypeSize) private var size

    /// The app's language with a day of 24 hours, as every other time in the app is written.
    static var locale: Locale {
        var parts = Locale.Components(locale: AppText.locale)
        parts.hourCycle = .zeroToTwentyThree
        return Locale(components: parts)
    }

    private var covered: ClosedRange<Date> {
        meta.flatMap { JourneyTimeQuery.covered(validFrom: $0.validFrom, validTo: $0.validTo) } ?? Date.distantPast...Date.distantFuture
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) { mode("Depart at", false); mode("Arrive by", true) }
                .padding(3)
                .background(Palette.rowBg, in: RoundedRectangle(cornerRadius: 12, style: .circular))
                .padding(.bottom, 14)
            MomentField(title: "Date", date: $date, days: covered)
            MomentField(title: "Time", date: $date)
            actions.padding(.top, 6)
        }
        .environment(\.timeZone, SwissTime.zone)
        .environment(\.locale, Self.locale)
        .padding(.top, 10).padding(.horizontal, 18).padding(.bottom, 18)
        .frame(maxWidth: 460)
        .surface(Palette.sheetBg, in: RoundedRectangle(cornerRadius: 28, style: .circular))
        .foregroundStyle(Palette.barText)
        .padding(8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose travel time")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        // (another way of asking leaves the time as it is)
        .onAppear {
            arriveBy = arrives ?? (query.isNow ? lastArriveBy : query.arriveBy)
            date = JourneyTimeQuery.proposal(arriveBy: arriveBy, asked: query, start: journey?.start, end: journey?.end, now: AppClock.now)
        }
    }

    private func mode(_ title: LocalizedStringKey, _ value: Bool) -> some View {
        Button { arriveBy = value } label: {
            Text(title).type(15, 600).frame(maxWidth: .infinity, minHeight: 44)
                .background { if arriveBy == value { RoundedRectangle(cornerRadius: 10, style: .circular).fill(Color(light: 0xFFFFFF, dark: 0x636366)).shadow(color: .black.opacity(0.15), radius: 2, y: 1) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityAddTraits(arriveBy == value ? .isSelected : [])
    }

    private var actions: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(ThirdsLayout(spacing: 10))
        return layout {
            Button("Leave now") { onSearch(.init()) }.buttonStyle(ActionStyle(ground: Palette.rowBg, ink: Palette.barText))
            Button("Search") {
                lastArriveBy = arriveBy
                onSearch(.picked(arriveBy: arriveBy, min(max(date, covered.lowerBound), covered.upperBound)))
            }
            .buttonStyle(ActionStyle(ground: Palette.userBlue, ink: .white))
        }
    }

}

/// `.t-field`: its name, and at its end what is chosen, in a box; tapped, the system's picker.
private struct MomentField: View {
    let title: LocalizedStringKey
    @Binding var date: Date
    /// It is for the day, and these can be chosen; nil: for the time.
    var days: ClosedRange<Date>?
    @State private var isOpen = false

    private var said: String {
        days == nil ? SwissTime.clock(date) : date.formatted(Date.FormatStyle(locale: AppText.locale, calendar: SwissTime.calendar, timeZone: SwissTime.zone).day().month(.abbreviated).year())
    }

    var body: some View {
        Button { isOpen = true } label: {
            WrapLayout(spacing: 10, lineSpacing: 6, isSpread: true, endsLast: true) {
                Text(title).type(16)
                Text(verbatim: said).type(17, 600).monospacedDigit().padding(.vertical, 6).padding(.horizontal, 12.5).frame(minHeight: 42)
                    .background(Palette.barBg, in: RoundedRectangle(cornerRadius: 8, style: .circular))
                    .popover(isPresented: $isOpen) { picker.labelsHidden().tint(Palette.userBlue).padding(8).presentationCompactAdaptation(.popover) }
            }
            .padding(.vertical, 7).padding(.leading, 14).padding(.trailing, 8)
            .background(Palette.rowBg, in: RoundedRectangle(cornerRadius: 12, style: .circular))
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: said))
        .accessibilityAddTraits(.isButton)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var picker: some View {
        if let days { DatePicker(title, selection: $date, in: days, displayedComponents: .date).datePickerStyle(.graphical).frame(width: 320) }
        else { DatePicker(title, selection: $date, displayedComponents: .hourAndMinute).datePickerStyle(.wheel).frame(width: 240) }
    }
}

/// `.t-btn`
private struct ActionStyle: ButtonStyle {
    let ground: Color, ink: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.type(17, 700).lineLimit(1).minimumScaleFactor(0.7).padding(.vertical, 8).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(ink).background(ground, in: RoundedRectangle(cornerRadius: 14, style: .circular)).opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// One third and two thirds beside each other (`1fr 2fr`).
private struct ThirdsLayout: Layout {
    let spacing: CGFloat

    private func widths(_ width: CGFloat) -> [CGFloat] { [(width - spacing) / 3, (width - spacing) * 2 / 3] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        return CGSize(width: width, height: zip(subviews, widths(width)).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(bounds.width)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

extension View {
    /// The trip's time over the whole app, while it is asked for (`AppModel.tripSheet`).
    func asksTripTime() -> some View { modifier(TripTimeCover()) }
}

private struct TripTimeCover: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var journeys
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let sheet = app.tripSheet, isOpen = sheet != nil
        // (the trip under way has been asked for no time: its own are where the picker starts)
        let isUnderWay = app.isTripUnderWay
        content.overlay {
            ZStack(alignment: .bottom) {
                if isOpen {
                    Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { app.tripSheet = nil }.accessibilityHidden(true).transition(.opacity.animation(.easeInOut(duration: 0.3)))
                    JourneyTimeSheet(query: isUnderWay ? .init() : journeys.query, meta: app.kante.knownMeta, journey: isUnderWay ? app.tracking?.trip : journeys.timeline,
                                     arrives: sheet == .time ? nil : sheet == .arrival) {
                        Haptics.play(.select)
                        app.planTrip(at: $0)
                    } onClose: { app.tripSheet = nil }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(still ? .opacity : .move(edge: .bottom))
                }
            }
            .animation(WebCurve.sheetSlide.animation(), value: isOpen)
        }
    }
}
