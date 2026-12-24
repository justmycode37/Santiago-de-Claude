import SwiftUI

/// What the ski and the bike add-on have in the settings: the lifts' states, measuring your speed and what was measured
/// (src/extensions/sport-area.ts, "settings.parts").
struct SportPreferences: View {
    let sport: Sport
    @Environment(Outdoors.self) private var outdoors
    @State private var asksToDelete = false
    @State private var isDeleted = false

    var body: some View {
        let store = outdoors.store(sport), recorder = store.recorder, isSki = sport == .ski
        if let lifts = store.lifts {
            SetGroup {
                SetSwitch(WebIcon.Preference.lifts, Text("Lift busyness"), note: Text("Which lifts are open, and about how long the wait is (an estimate)."),
                          isOn: Binding(get: { lifts.isOn }, set: { store.setLiftStates($0) }))
            }
        }
        SetHead(isSki ? "Your skiing" : "Your riding")
        SetGroup {
            SetSwitch(WebIcon.Preference.speed, Text(isSki ? "Track my skiing speed" : "Track my riding speed"),
                      note: Text(isSki ? "In a ski area, your location measures how fast you ski on each kind of run, also with your iPhone locked if you open Santiago as you start. Kept only on this device."
                          : "In a bike area, your location measures how fast you ride down each grade of trail and how fast you climb, also with your iPhone locked if you open Santiago as you start. Kept only on this device."),
                      isOn: Binding(get: { recorder.isOn }, set: { recorder.isOn = $0 }))
            if !recorder.history.isEmpty {
                SetAction(isSki ? "Delete my ski history" : "Delete my bike history", hasLine: true) { asksToDelete = true }
                    .alert(Text(isSki ? "Delete the skiing speeds measured on this device?" : "Delete the riding speeds measured on this device?"), isPresented: $asksToDelete) {
                        Button("Delete", role: .destructive) { store.deleteHistory(); isDeleted = true }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        }
        if let stats = recorder.stats { SportStatsTable(sport: sport, stats: stats) }
        if let mine = recorder.mine { SetFoot(Text(verbatim: mine.note(sport))) }
        SetFoot("Turning it off keeps what was measured. Removed and added back, the add-on tracks again: turn it off first.")
        if isDeleted, recorder.history.isEmpty { SetFoot(isSki ? "Ski history deleted." : "Bike history deleted.") }
    }
}

/// Average and top speed by kind of run or trail, on the last day and in all (`.ski-stats`, `.mtb-stats`).
struct SportStatsTable: View {
    let sport: Sport
    let stats: SportStats

    private var day: String { stats.date.map { SwissTime.dayLabel($0) } ?? stats.lastDay }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(sport == .ski ? "Average and top speed" : "Average and top speed downhill, and climbing").type(13).foregroundStyle(Palette.barSecondary)
            Grid(alignment: .trailingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 0) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text(verbatim: day).padding(.vertical, 6)
                    Text("All days").padding(.vertical, 6)
                }
                .type(13).foregroundStyle(Palette.barSecondary)
                ForEach(stats.rows) { row in
                    GridRow {
                        HStack(spacing: 7) {
                            SportDot(sport: sport, grade: row.grade)
                            Text(verbatim: row.name)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        cell(row.lastDay)
                        cell(row.all)
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(said(row))
                }
            }
            .type(15)
            .foregroundStyle(Palette.barText)
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 4, trailing: 16))
    }

    @ViewBuilder
    private func cell(_ c: SportStats.Cell?) -> some View {
        if let c {
            VStack(alignment: .trailing, spacing: 0) {
                Text(verbatim: c.main)
                Text(verbatim: c.small).type(12).foregroundStyle(Palette.barSecondary)
            }
            .lineLimit(1)
        } else {
            Text(verbatim: "–")
        }
    }

    private func said(_ r: SportStats.Row) -> Text {
        let last = r.lastDay.map { "\(day): \($0.main), \($0.small). " } ?? ""
        return Text(verbatim: "\(r.name). \(last)\(String(localized: "All days")): \(r.all.main), \(r.all.small)")
    }
}
