import SwiftUI

/// "Leave at" or "Arrive by" a date and time (src/app/time-picker.ts). Dates and times are Swiss, as the timetable
/// is, whatever zone the phone is in.
struct JourneyTimeSheet: View {
    @Binding var query: JourneyStore.TimeQuery
    var onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var arriveBy = false
    @State private var date = AppClock.now

    var body: some View {
        NavigationStack {
            Form {
                Picker("When", selection: $arriveBy) {
                    Text("Leave at").tag(false)
                    Text("Arrive by").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                DatePicker("Time", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                    .environment(\.timeZone, SwissTime.zone)
            }
            .navigationTitle(Text("When"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    Button("Now") {
                        query = .init()
                        dismiss()
                        onDone()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        query = .picked(arriveBy: arriveBy, date)
                        dismiss()
                        onDone()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            arriveBy = query.arriveBy
            date = query.date ?? AppClock.now
        }
        .presentationDetents([.large])
    }
}
