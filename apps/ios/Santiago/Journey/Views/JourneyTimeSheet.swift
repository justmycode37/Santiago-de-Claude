import SwiftUI

/// "Depart at" or "Arrive by" a date and a time (apps/web/src/app/time-picker.ts). Both are Swiss, as the timetable is, whatever zone the
/// phone is in, and within the days the timetable has.
struct JourneyTimeSheet: View {
    let query: JourneyTimeQuery
    var meta: Kante_V1_Meta?
    /// The journey on show: its times are where the picker starts.
    var journey: JourneyTimeline?
    /// When the last sensible connection leaves on the evening of a Swiss day; nil where it cannot be looked for.
    var last: ((String) async throws -> Date?)?
    let onSearch: (JourneyTimeQuery) -> Void

    @Environment(\.dismiss) private var dismiss
    static let arriveByKey = "santiago.journey-time.arriveBy"
    /// The way last asked for, for the next time ("Reset all settings" forgets it).
    @AppStorage(Self.arriveByKey) private var lastArriveBy = false
    @State private var arriveBy = false
    @State private var date = AppClock.now
    @State private var isTouched = false
    @State private var ranged = false
    @State private var until = AppClock.now

    private var end: Date {
        let cal = SwissTime.calendar
        let endTime = cal.dateComponents([.hour, .minute], from: until)
        let sameDay = cal
            .date(bySettingHour: endTime.hour ?? 0, minute: endTime.minute ?? 0, second: 0, of: date) ?? date
        let start = JourneyTimeQuery.picked(arriveBy: false, date).date ?? date
        return sameDay < start ? cal.date(byAdding: .day, value: 1, to: sameDay) ?? sameDay : sameDay
    }

    private var selection: JourneyTimeQuery {
        var result = JourneyTimeQuery.picked(arriveBy: arriveBy, min(max(date, covered.lowerBound), covered.upperBound))
        if ranged, let start = result.date {
            result.windowS = UInt32(clamping: Int(end.timeIntervalSince(start)))
            if arriveBy { result.date = end }
        }
        return result
    }
    @State private var finding: Task<Void, Never>?
    /// Why "Last connection" led nowhere.
    @State private var lastNote: String?

    /// The app's language with a day of 24 hours, as every other time in the app is written.
    static var locale: Locale {
        var parts = Locale.Components(locale: AppText.locale)
        parts.hourCycle = .zeroToTwentyThree
        return Locale(components: parts)
    }

    private var covered: ClosedRange<Date> {
        meta.flatMap { JourneyTimeQuery.covered(validFrom: $0.validFrom, validTo: $0.validTo) } ?? Date
            .distantPast ... Date.distantFuture
    }

    var body: some View {
        NavigationStack {
            GroupedList {
                Section {
                    Picker(
                        "Time",
                        selection: Binding(get: { arriveBy }, set: { Haptics.play(.select); arriveBy = $0 })
                    ) {
                        if ranged {
                            Text("Leave between").tag(false)
                            Text("Arrive between").tag(true)
                        } else {
                            Text("Depart at").tag(false)
                            Text("Arrive by").tag(true)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                Section {
                    DatePicker("Date", selection: picked, in: covered, displayedComponents: .date)
                    DatePicker(selection: picked, displayedComponents: .hourAndMinute) {
                        if ranged { Text("From") } else { Text("Time") }
                    }
                    if ranged {
                        DatePicker(selection: $until, displayedComponents: .hourAndMinute) {
                            if SwissTime.calendar.isDate(date, inSameDayAs: end) { Text("Until") }
                            else { Text("Until tomorrow") }
                        }
                    }
                    Toggle("Time range", isOn: $ranged)
                }
                .environment(\.timeZone, SwissTime.zone)
                .environment(\.locale, Self.locale)
                Section {
                    Button("Leave now") { onSearch(.init()); dismiss() }.disabled(query.isNow && !isTouched)
                    if last != nil {
                        Button(action: findLast) {
                            HStack {
                                Text("Last connection")
                                Spacer(minLength: 8)
                                if finding != nil { ProgressView().accessibilityLabel("Searching…") }
                            }
                        }
                        .disabled(finding != nil)
                    }
                } footer: {
                    if let lastNote { Text(verbatim: lastNote) }
                }
            }
            .navigationTitle(Text("When"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Search") {
                        lastArriveBy = arriveBy
                        onSearch(selection)
                        dismiss()
                    }
                    .disabled(ranged && ((selection.windowS ?? 0) == 0 || !covered.contains(end)))
                }
            }
        }
        .onAppear {
            arriveBy = query.isNow ? lastArriveBy : query.arriveBy
            propose()
            if let span = query.windowS, let start = query.start {
                date = start
                until = start.addingTimeInterval(Double(span))
                ranged = true
                isTouched = true
            }
        }
        .onChange(of: ranged) { _, on in
            if on && query.windowS == nil { until = date.addingTimeInterval(3600) }
        }
        .onChange(of: arriveBy) { _, _ in if !isTouched && !ranged { propose() } }
        // (another evening: what is looked for is not wanted any more)
        .onChange(of: SwissTime.date(date)) { _, _ in leaveLast() }
        .onDisappear { leaveLast() }
        .presentationDetents([.medium, .large])
    }

    private var picked: Binding<Date> { Binding(get: { date }, set: { date = $0; isTouched = true }) }

    /// The last connection on the evening of the picked day, which goes on to 04:00: "Depart at" its time.
    private func findLast() {
        guard let last else { return }
        let day = SwissTime.date(date)
        lastNote = nil
        finding = Task {
            let note: String
            do {
                if let leaves = try await last(day) {
                    guard !Task.isCancelled else { return }
                    lastArriveBy = false
                    onSearch(.picked(arriveBy: false, leaves))
                    return dismiss()
                }
                note = String(localized: "No last connection was found for that evening.")
            } catch { note = String(localized: "Connections could not be loaded") }
            guard !Task.isCancelled else { return }
            (finding, lastNote) = (nil, note)
            AccessibilityNotification.Announcement(note).post()
        }
    }
    private func leaveLast() {
        finding?.cancel()
        (finding, lastNote) = (nil, nil)
    }

    private func propose() {
        date = JourneyTimeQuery.proposal(
            arriveBy: arriveBy,
            asked: query,
            start: journey?.start,
            end: journey?.end,
            now: AppClock.now
        )
    }
}

#Preview { Color.clear.sheet(isPresented: .constant(true)) { JourneyTimeSheet(query: .init()) { _ in } } }
