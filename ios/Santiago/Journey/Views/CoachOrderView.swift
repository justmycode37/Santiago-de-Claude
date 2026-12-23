import SwiftUI

/// Under "Platform & coaches": the coaches as they stand at the platform, and how full the train will be.
struct CoachOrderView: View {
    let query: CoachQuery

    @Environment(AppModel.self) private var app
    @State private var model = CoachOrderModel()
    @State private var round = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let order = model.order { shown(order, now: Date()) } else { waiting("Loading coach order…") }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(query.hashValue)|\(round)") { await model.run(query, engineHasCrowd: app.kante.has("occupancy")) }
    }

    @ViewBuilder private func shown(_ order: CoachOrder, now: Date) -> some View {
        if order.isNothing(now: now) {
            Text(verbatim: CoachOrder.nothing).foregroundStyle(.secondary)
        } else {
            if let s = order.section {
                Text("\(Text(verbatim: s.name).bold()) · \(s.sectors.count == 1 ? "Sector" : "Sectors") \(s.sectors.joined(separator: ", "))")
            }
            WrapLayout(spacing: 10, lineSpacing: 4) {
                Text(verbatim: order.caption(now: now, retrying: model.retrying)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !model.retrying, order.missing == .failed || order.missing == .pending { again }
            }
            if let coaches = order.coaches { CoachStripView(coaches: coaches, chosen: nil, showSectors: order.placed) }
            if let crowd = order.crowd {
                WrapLayout(spacing: 12, lineSpacing: 4) {
                    Text("Expected crowding").foregroundStyle(.secondary)
                    if let n = crowd.first { CrowdWord(name: "1st", level: n) }
                    if let n = crowd.second { CrowdWord(name: "2nd", level: n) }
                }
            } else if order.crowdFailed {
                if model.retrying { waiting("Loading crowding…") } else {
                    WrapLayout(spacing: 10, lineSpacing: 4) {
                        Text("Crowding couldn’t be loaded").foregroundStyle(.secondary)
                        if order.missing != .failed, order.missing != .pending { again }
                    }
                }
            } else {
                Text("No crowding forecast for this train").foregroundStyle(.secondary)
            }
        }
    }

    private var again: some View { Button("Try again") { round += 1 }.foregroundStyle(Palette.accentInk).fontWeight(.semibold) }

    private func waiting(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
    }
}

/// "2nd moderate", with three bars.
struct CrowdWord: View {
    var name = ""
    let level: Int

    var body: some View {
        HStack(spacing: 5) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(1...3, id: \.self) { n in
                    Capsule().fill(n <= level ? AnyShapeStyle(level == 3 ? Palette.alert : level == 2 ? Palette.warn : Palette.accentInk) : AnyShapeStyle(.quaternary))
                        .frame(width: 4, height: CGFloat(4 + n * 3))
                }
            }
            .accessibilityHidden(true)
            Text(verbatim: name.isEmpty ? "Crowding \(Crowding.word(level))" : "\(name) \(Crowding.word(level))")
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
