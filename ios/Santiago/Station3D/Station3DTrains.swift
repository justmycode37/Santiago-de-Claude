import SwiftUI

/// The trains, trams and buses at the ends of the way: what to do at them, their coaches in a row, how full they are.
struct Station3DTrains: View {
    let store: Station3DStore

    var body: some View {
        let first = store.rides.first { $0.train.isTrain }?.id
        VStack(spacing: 10) {
            ForEach(store.rides) { r in RideCard(store: store, ride: r, say: store.say(r), hasClass: r.id == first) }
        }
        .padding(.top, 2)
    }
}

extension StationRide {
    var symbol: String { switch train.mode { case .tram: "tram.fill"; case .bus: "bus.fill"; default: "train.side.front.car" } }
}

private struct RideCard: View {
    let store: Station3DStore
    let ride: StationRide
    let say: StationRideSay
    let hasClass: Bool

    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let head = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            head {
                HStack(spacing: 12) {
                    Image(systemName: ride.symbol)
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(ride.isBoarding ? Palette.navy : Color(hex: 0x1B7F4B), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(say.name).font(.headline).lineLimit(type.isAccessibilitySize ? 3 : 1).minimumScaleFactor(0.8)
                        Text(say.place).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if !type.isAccessibilitySize { Spacer(minLength: 0) }
                if hasClass { classes }
            }
            if let berth = say.berth {
                HStack {
                    Text(berth).font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if let label = say.showIt { Button("Show it") { store.bringOut(ride.id) }.buttonStyle(.chip()).accessibilityLabel(label) }
                }
            }
            if ride.train.isTrain, !ride.cars.isEmpty { CoachStrip(ride: ride).padding(.horizontal, -14) }
            VStack(alignment: .leading, spacing: 2) {
                if let l = say.lead { Text(l).font(.subheadline.weight(.semibold)) }
                if !say.text.isEmpty { Text(say.text).font(.subheadline).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if let c = ride.shown?.crowd, ride.train.isTrain { crowd(c) }
            if let s = say.source { Text(s).font(.caption2).foregroundStyle(.tertiary) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .animation(.snappy, value: say)
    }

    private var classes: some View {
        Picker("Your class", selection: Binding(get: { store.travelClass }, set: { store.choose(travelClass: $0) })) {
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
                                ForEach(1...3, id: \.self) { i in
                                    Image(systemName: "person.fill").foregroundStyle(i <= level ? (level == 3 ? AnyShapeStyle(Palette.warn) : AnyShapeStyle(.primary)) : AnyShapeStyle(.quaternary))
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
            Text(ride.isBoarding ? "expected from here, for the whole train" : "expected on this ride").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The coaches in a row from sector A on, yours filled.
private struct CoachStrip: View {
    let ride: StationRide
    @ScaledMetric(relativeTo: .footnote) private var unit: CGFloat = 1

    var body: some View {
        let cars = ride.cars
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 3) {
                    ForEach(cars) { car in
                        VStack(spacing: 3) {
                            CoachCell(car: car, isFirst: car.id == cars.first?.id, isLast: car.id == cars.last?.id, isBoarding: ride.isBoarding, unit: unit)
                            Text(car.startsSector ? car.sector : " ").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(ride.spoken(car))
                        .id(car.id)
                    }
                }
            }
            .contentMargins(.horizontal, 14, for: .scrollContent)
            .task(id: ride.target) {
                guard let i = ride.target.first else { return }
                try? await Task.sleep(for: .milliseconds(60)) // (laid out)
                withAnimation(.snappy) { scroll.scrollTo(i, anchor: .center) }
            }
        }
    }
}

private struct CoachCell: View {
    let car: StationRide.Car
    let isFirst: Bool
    let isLast: Bool
    let isBoarding: Bool
    let unit: CGFloat

    private var coach: TrainCoach? { car.coach }
    private var isShort: Bool { coach.map { $0.kind == .loco } ?? false }
    private var mark: String? {
        guard let c = coach, !c.closed else { return nil }
        return c.wheelchair ? "figure.roll" : c.bike ? "bicycle" : c.family ? "figure.and.child.holdinghands" : nil
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: isFirst ? 13 : 5, bottomLeadingRadius: isFirst ? 6 : 5, bottomTrailingRadius: isLast ? 6 : 5, topTrailingRadius: isLast ? 13 : 5, style: .continuous)
        HStack(spacing: 3) {
            if let c = coach {
                if c.kind == .restaurant { Image(systemName: "fork.knife") } else if c.kind == .coach, let k = c.classes { Text(verbatim: k == .both ? "1|2" : "\(k.rawValue)") } else if c.kind == .sleeper { Image(systemName: "bed.double.fill") }
            }
            if let mark { Image(systemName: mark).font(.system(size: 10 * unit)) }
        }
        .font(.system(size: 13 * unit, weight: .bold, design: .rounded))
        .foregroundStyle(car.mine ? (isBoarding ? Color(hex: 0x344D77) : .white) : .primary)
        .frame(width: (isShort ? 26 : 46) * unit, height: 30 * unit)
        .background(car.mine ? AnyShapeStyle(isBoarding ? Palette.sun : Color(hex: 0x1B7F4B)) : isShort ? AnyShapeStyle(.fill) : AnyShapeStyle(.fill.secondary), in: shape)
        .overlay(alignment: .top) {
            // (as on the coaches: first class has a yellow band)
            if let k = coach?.classes, k != .second, !car.mine { Palette.sun.frame(height: 4) }
        }
        .clipShape(shape)
        .overlay { if coach == nil { shape.strokeBorder(.secondary.opacity(0.5), style: .init(lineWidth: 1, dash: [3, 2])) } }
        .opacity(coach?.closed == true ? 0.35 : 1)
    }
}
