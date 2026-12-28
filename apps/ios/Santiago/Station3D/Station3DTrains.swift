import SwiftUI

/// The trains, trams and buses at the ends of the way: what to do at them, their coaches in a row, how full they are.
struct Station3DTrains: View {
    let store: Station3DStore

    var body: some View {
        let first = store.rides.first { $0.train.isTrain }?.id
        VStack(spacing: 30) {
            ForEach(store.rides) { r in RideCard(store: store, ride: r, say: store.say(r), hasClass: r.id == first) }
        }
        .padding(.top, 12)
    }
}

extension StationRide {
    var symbol: String { switch train.mode { case .tram: "tram"; case .bus: "bus"; default: "train.side.front.car" } }
}

private struct RideCard: View {
    let store: Station3DStore
    let ride: StationRide
    let say: StationRideSay
    let hasClass: Bool

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let head = type
                .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) :
                AnyLayout(HStackLayout(spacing: 12))
            head {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(line: say.name).font(.title3.bold()).lineLimit(type.isAccessibilitySize ? 3 : 1)
                            .minimumScaleFactor(0.8)
                        Text(line: say.place).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if !type.isAccessibilitySize { Spacer(minLength: 0) }
                if hasClass { classes }
            }
            if let berth = say.berth {
                HStack {
                    Text(berth).font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if let label = say
                        .showIt
                    {
                        Button("Show it") { store.bringOut(ride.id) }.buttonStyle(.chip()).accessibilityLabel(label)
                    }
                }
            }
            if ride.train.isTrain, !ride.cars.isEmpty { CoachStrip(
                cars: ride.cars,
                isBoarding: ride.isBoarding,
                margin: 20
            ).padding(.horizontal, -20) }
            VStack(alignment: .leading, spacing: 2) {
                if let l = say.lead { Text(line: l).font(.subheadline.weight(.semibold)) }
                if !say.text.isEmpty { Text(say.text).font(.subheadline).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if let c = ride.shown?.crowd, ride.train.isTrain { crowd(c) }
            if let s = say.source { Text(line: s).font(.caption2).foregroundStyle(Palette.small) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(still ? nil : .snappy, value: say)
    }

    private var classes: some View {
        Picker(
            "Your class",
            selection: Binding(
                get: { store.travelClass },
                set: { Haptics.play(.select); store.choose(travelClass: $0) }
            )
        ) {
            Text("1st", comment: "first class").tag(1).accessibilityLabel("1st class")
            Text("2nd", comment: "second class").tag(2).accessibilityLabel("2nd class")
        }
        .pickerStyle(.segmented)
        .frame(width: type.isAccessibilitySize ? nil : 104)
    }

    private func crowd(_ c: TrainCrowd) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 16) {
                ForEach([1, 2], id: \.self) { k in
                    if let level = c[k] {
                        HStack(spacing: 6) {
                            HStack(spacing: 1) {
                                ForEach(1 ... 3, id: \.self) { i in
                                    Image(systemName: "person.fill")
                                        .foregroundStyle(i <= level ? AnyShapeStyle(.primary) :
                                            AnyShapeStyle(.quaternary))
                                }
                            }
                            .font(.caption2)
                            .accessibilityHidden(true)
                            Text(k == 1 ? "1st: \(StationRideSay.crowd(level))" : "2nd: \(StationRideSay.crowd(level))")
                                .font(.footnote.weight(k == store.travelClass ? .semibold : .regular))
                        }
                    }
                }
            }
            Text(ride.isBoarding ? "expected from here, for the whole train" : "expected on this ride").font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The coaches in a row from sector A on, yours filled.
struct CoachStrip: View {
    let cars: [StationRide.Car]
    var isBoarding = true
    var margin: CGFloat = 0
    @ScaledMetric(relativeTo: .footnote) private var unit: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        // (as many lines under every coach as one of them has, so that the sectors stand in a row)
        let lines = cars.map(\.words.count).max() ?? 0
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 3) {
                    ForEach(cars) { car in
                        VStack(spacing: 3) {
                            CoachCell(
                                car: car,
                                isFirst: car.id == cars.first?.id,
                                isLast: car.id == cars.last?.id,
                                unit: unit
                            )
                            if lines > 0 { words(car.words, lines) }
                            Text(car.startsSector ? car.sector : " ").font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: true, vertical: false) // (a coach is as wide as the words under it)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(StationRide.spoken(car, isBoarding: isBoarding))
                        .id(car.id)
                    }
                }
            }
            .contentMargins(.horizontal, margin, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
            .task(id: cars) {
                guard let i = cars.first(where: \.mine)?.id else { return }
                try? await Task.sleep(for: .milliseconds(300)) // (laid out, the card at rest)
                if Task.isCancelled { return }
                withAnimation(still ? nil : .snappy) { scroll.scrollTo(i, anchor: .center) }
            }
        }
    }

    private func words(_ words: [String], _ lines: Int) -> some View {
        ForEach(0 ..< lines, id: \.self) { i in
            Text(verbatim: i < words.count ? words[i] : " ").font(.caption2.weight(.medium)).lineLimit(1).padding(
                .horizontal,
                2
            )
        }
    }
}

private struct CoachCell: View {
    let car: StationRide.Car
    let isFirst: Bool
    let isLast: Bool
    let unit: CGFloat

    private var coach: TrainCoach? { car.coach }
    private var isShort: Bool { coach.map { $0.kind == .loco } ?? false }
    private var mark: String? {
        guard let c = coach, !c.closed else { return nil }
        return c.wheelchair ? "figure.roll" : c.bike ? "bicycle" : c.family ? "figure.and.child.holdinghands" : nil
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? 13 : 5,
            bottomLeadingRadius: isFirst ? 6 : 5,
            bottomTrailingRadius: isLast ? 6 : 5,
            topTrailingRadius: isLast ? 13 : 5,
            style: .continuous
        )
        HStack(spacing: 3) {
            if let c = coach {
                if c.kind == .restaurant { Image(systemName: "fork.knife") } else if c.kind == .coach,
                                                                                     let k = c
                                                                                         .classes
                {
                    Text(verbatim: k == .both ? "1|2" :
                        "\(k.rawValue)")
                } else if c
                    .kind ==
                    .sleeper
                {
                    Image(systemName: "bed.double")
                }
            }
            if let mark { Image(systemName: mark).font(.system(size: 10 * unit)) }
        }
        .font(.system(size: 13 * unit, weight: .semibold, design: .rounded))
        .foregroundStyle(car.mine ? Palette.onAccent : .primary)
        .frame(minWidth: (isShort ? 26 : 46) * unit, maxWidth: .infinity)
        .frame(height: 30 * unit)
        .background(
            car.mine ? AnyShapeStyle(Palette.accent) : isShort ? AnyShapeStyle(.fill) : AnyShapeStyle(.fill.secondary),
            in: shape
        )
        .overlay { if coach == nil { shape.strokeBorder(
            .secondary.opacity(0.5),
            style: .init(lineWidth: 1, dash: [3, 2])
        ) } }
        .opacity(coach?.closed == true ? 0.35 : 1)
    }
}
