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
                        Text("Depart at").tag(false)
                        Text("Arrive by").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                Section {
                    DatePicker("Date", selection: picked, in: covered, displayedComponents: .date)
                    DatePicker("Time", selection: picked, displayedComponents: .hourAndMinute)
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
                        onSearch(.picked(arriveBy: arriveBy, min(max(date, covered.lowerBound), covered.upperBound)))
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            arriveBy = query.isNow ? lastArriveBy : query.arriveBy
            propose()
        }
        .onChange(of: arriveBy) { _, _ in if !isTouched { propose() } }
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
