import SwiftUI

/// Under "Platform & coaches": the coaches as they stand at the platform, and how full the train will be (`.boarding-strip`).
struct CoachOrderView: View {
    let query: CoachQuery

    @Environment(AppModel.self) private var app
    @State private var model = CoachOrderModel()
    @State private var round = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let order = model.order { shown(order, now: AppClock.now) } else { Text("Loading coach order…") }
        }
        .type(12, line: 16)
        .foregroundStyle(Palette.ink2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(query.hashValue)|\(round)") { await model.run(query, engineHasCrowd: app.kante.has("occupancy")) }
    }

    @ViewBuilder private func shown(_ order: CoachOrder, now: Date) -> some View {
        if order.isNothing(now: now) {
            Text(verbatim: CoachOrder.nothing)
        } else {
            if let s = order.section {
                let at = s.sectors.joined(separator: ", ")
                Text("\(Text(verbatim: s.name).bold()) · \(s.sectors.count == 1 ? String(localized: "Sector \(at)") : String(localized: "Sectors \(at)"))")
            }
            Text(verbatim: order.caption(now: now, retrying: model.retrying))
            if !model.retrying, order.missing == .failed || order.missing == .pending { again }
            if let coaches = order.coaches { Coaches(cars: StationRide.row(coaches)) }
            if let crowd = order.crowd {
                WrapLayout(spacing: 8, lineSpacing: 0) {
                    Text("Expected crowding")
                    if let n = crowd.first { CrowdWord(name: String(localized: "1st", comment: "1st class"), level: n) }
                    if let n = crowd.second { CrowdWord(name: String(localized: "2nd", comment: "2nd class"), level: n) }
                }
            } else if order.crowdFailed {
                Text(model.retrying ? "Loading crowding…" : "Crowding couldn’t be loaded")
                if !model.retrying, order.missing != .failed, order.missing != .pending { again }
            } else {
                Text("No crowding forecast for this train")
            }
        }
    }

    private var again: some View {
        Button { round += 1 } label: { Text("Try again").underline().foregroundStyle(Palette.accentInk).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(PressFade())
    }
}

/// The coaches side by side, each with its sector over it and its class in it (`.coach-order`).
private struct Coaches: View {
    let cars: [StationRide.Car]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 3) {
                ForEach(cars) { car in
                    VStack(spacing: 0) {
                        if let c = car.coach { cell(c) } else { Text(verbatim: "—") }
                    }
                    .frame(minWidth: 32)
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(StationRide.spoken(car, isBoarding: true))
                }
            }
            .padding(.top, 2).padding(.bottom, 4)
        }
    }

    @ViewBuilder private func cell(_ c: TrainCoach) -> some View {
        let isFirst = c.classes == .first || c.classes == .both, shape = RoundedRectangle(cornerRadius: 4, style: .circular)
        Text(verbatim: c.sectors.isEmpty ? "—" : c.sectors.joined(separator: "·"))
        Text(verbatim: name(c)).type(13, 700, line: 19).foregroundStyle(Palette.ink).padding(.horizontal, 6).padding(.vertical, 1)
            .frame(maxWidth: .infinity)
            .background { shape.fill(Palette.tonal).overlay(alignment: .top) { if isFirst { Self.first.frame(height: 4) } }.clipShape(shape) }
            .overlay { shape.strokeBorder(Palette.ink2, lineWidth: 1) }
        if c.business { Text("Business") }
        if c.closed || c.declassed { Text(c.closed ? "Closed" : "Open to all") }
    }
    private static let first = Color(light: 0x9E7B00, dark: 0xE8B600)

    /// "2", "1/2", "Dining 2", "Loco".
    private func name(_ c: TrainCoach) -> String {
        let classes = c.classes.map { $0 == .both ? "1/2" : "\($0.rawValue)" } ?? "", kind = switch c.kind {
        case .coach: String(localized: "Coach")
        case .loco: String(localized: "Loco")
        case .restaurant: String(localized: "Dining")
        case .sleeper: String(localized: "Sleeper")
        case .luggage: String(localized: "Luggage")
        case .other: String(localized: "Unit")
        }
        return c.kind == .coach && !classes.isEmpty ? classes : [kind, classes].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// "2nd moderate", with three bars (`.crowd-level`).
struct CrowdWord: View {
    var name = ""
    let level: Int

    var body: some View {
        HStack(spacing: 3) {
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(1...3, id: \.self) { n in (n <= level ? Palette.ink2 : Palette.tonal2).frame(width: 3, height: CGFloat(1 + n * 3)) }
            }
            .accessibilityHidden(true)
            Text(verbatim: name.isEmpty ? Crowding.text(level) : "\(name) \(Crowding.word(level))")
        }
        .accessibilityElement(children: .combine)
    }
}
