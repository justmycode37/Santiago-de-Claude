import SwiftUI

/// What the ski and the bike add-on have in the settings: the lifts' states, measuring your speed and what was measured.
struct OutdoorSettings: View {
    let sport: Sport
    @Environment(Outdoors.self) private var outdoors
    @State private var asksToDelete = false
    @State private var deleted = false

    var body: some View {
        let store = outdoors.store(sport), recorder = store.recorder
        Section {
            if let lifts = store.lifts {
                SettingToggle(
                    title: "Lift busyness",
                    note: "Which lifts are open, and about how long the wait is (an estimate).",
                    symbol: "clock",
                    isOn: Binding(get: { lifts.isOn }, set: { store.setLiftStates($0) })
                )
            }
            SettingToggle(title: sport == .ski ? "Track my skiing speed" : "Track my riding speed",
                          note: sport == .ski ? "In a ski area, your location measures how fast you ski on each kind of run, also with your iPhone locked if you open Santiago as you start. Kept only on this device."
                              :
                              "In a bike area, your location measures how fast you ride down each grade of trail and how fast you climb, also with your iPhone locked if you open Santiago as you start. Kept only on this device.",
                          symbol: "speedometer", isOn: Binding(get: { recorder.isOn }, set: { recorder.isOn = $0 }))
            if let stats = recorder.stats { SportStatsTable(sport: sport, stats: stats) }
            if let mine = recorder.mine { Text(mine.note(sport)).font(.footnote).foregroundStyle(.secondary) }
            if !recorder.history.isEmpty {
                Button(sport == .ski ? "Delete my ski history" : "Delete my bike history", role: .destructive) {
                    asksToDelete = true
                }
                .confirmationDialog(
                    Text(sport == .ski ? "Delete the skiing speeds measured on this device?" :
                        "Delete the riding speeds measured on this device?"),
                    isPresented: $asksToDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) {
                        store.deleteHistory()
                        deleted = true
                    }
                }
            } else if deleted {
                Text(sport == .ski ? "Ski history deleted." : "Bike history deleted.").font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: { Text("Settings") } footer: {
            Text(
                "Turning it off keeps what was measured. Removed and added back, the add-on tracks again: turn it off first."
            )
        }
    }
}

/// Average and top speed by kind of run or trail, on the last day and in all.
struct SportStatsTable: View {
    let sport: Sport
    let stats: SportStats

    private var day: String { stats.date.map { SwissTime.dayLabel($0) } ?? stats.lastDay }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(sport == .ski ? "Average and top speed" : "Average and top speed downhill, and climbing")
                .font(.footnote).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text(day)
                    Text("All days")
                }
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(stats.rows) { row in
                    GridRow {
                        Text(row.name).fontWeight(.medium)
                        cell(row.lastDay)
                        cell(row.all)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(said(row))
                }
            }
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func cell(_ c: SportStats.Cell?) -> some View {
        if let c {
            VStack(alignment: .leading, spacing: 0) {
                Text(c.main).monospacedDigit()
                Text(c.small).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        } else {
            Text(verbatim: "–").foregroundStyle(.secondary)
        }
    }

    private func said(_ r: SportStats.Row) -> Text {
        let last = r.lastDay.map { "\(day): \($0.main), \($0.small). " } ?? ""
        return Text(verbatim: "\(r.name). \(last)\(String(localized: "All days")): \(r.all.main), \(r.all.small)")
    }
}
