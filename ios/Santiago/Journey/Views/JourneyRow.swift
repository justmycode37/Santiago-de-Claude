import SwiftUI

/// One journey of the list: when it leaves and arrives, how long it takes, its lines, and what is worth knowing at a
/// glance (delay, tight change, cancelled, time outside, the engine's most serious alert).
struct JourneyRow: View {
    let journey: Journey
    var extraChangeMin = 0
    var showOutside = false
    var selected = false

    private var notes: JourneyNotes.RowNotes { JourneyNotes.rowNotes(journey, extraMin: extraChangeMin) }
    private var firstRide: JourneyRide? { journey.rides.first }
    private var lastRide: JourneyRide? { journey.rides.last }
    /// The journey's first ride is boarded where the traveller starts: its own delay is the journey's.
    private var startsOnRide: Bool { if case .ride? = journey.parts.first { return true } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if journey.isWalkOnly {
                    Label("Walk", systemImage: "figure.walk")
                        .font(.headline)
                        .foregroundStyle(Palette.accentInk)
                } else {
                    times
                }
                Spacer(minLength: 8)
                Text(SwissTime.duration(journey.durationS))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            if !journey.isWalkOnly { lines }
            meta
            if let alert = notes.alert {
                Label(alert.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(alert.severity == .severe ? Palette.alert : Palette.warn)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .opacity(notes.cancelled ? 0.6 : 1)
        .accessibilityElement(children: .combine)
    }

    private var times: some View {
        HStack(spacing: 6) {
            StopTimeView(expected: journey.dep, aimed: startsOnRide ? firstRide?.from.timetabledDep : nil,
                         late: startsOnRide ? firstRide?.from.lateMinutes(arrival: false) ?? 0 : 0)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
            StopTimeView(expected: journey.arr, aimed: journey.timetabledArrival,
                         late: lastRide.map { $0.to.lateMinutes(arrival: true) } ?? 0)
            if SwissTime.dayLabel(journey.departure) != "Today" {
                Text(SwissTime.dayLabel(journey.departure)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var lines: some View {
        HStack(spacing: 4) {
            ForEach(Array(journey.parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .ride(let r):
                    LineBadge(r.line)
                case .walk(let w):
                    if w.durationS >= 60 || w.kind != .transfer {
                        Image(systemName: "figure.walk").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private var meta: some View {
        HStack(spacing: 6) {
            if notes.cancelled {
                Text("Cancelled").foregroundStyle(Palette.alert).fontWeight(.semibold)
            } else if let label = firstRide.flatMap({ QuayText.label($0.from) }), let ride = firstRide {
                let changed = QuayText.changedFrom(ride.from) != nil
                Text("\(QuayText.noun(for: ride.line)) \(label)").foregroundStyle(changed ? Palette.alert : .secondary)
            }
            if !journey.isWalkOnly {
                Text(journey.transfers == 0 ? "Direct" : "\(journey.transfers) change\(journey.transfers == 1 ? "" : "s")")
            } else {
                Text(distance(Int(journey.api.walkM)))
            }
            if let flag = notes.flag {
                Text(flag == .missed ? "Missed change" : "Tight change")
                    .fontWeight(.semibold)
                    .foregroundStyle(flag == .missed ? Palette.alert : Palette.warn)
            }
            if showOutside, let o = journey.outside {
                Label("\(o.minutes) min outside", systemImage: "cloud.sun")
                    .labelStyle(.titleAndIcon)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func distance(_ m: Int) -> String { m >= 1000 ? String(format: "%.1f km", Double(m) / 1000) : "\(m) m" }
}
