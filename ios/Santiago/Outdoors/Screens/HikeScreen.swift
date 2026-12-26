import SwiftUI

/// A hike: its figures (while you walk it, what is left of them), its height profile, and the way to its start (src/extensions/hiking/index.ts
/// `showCard`).
struct HikeScreen: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search
    @State private var deleting: Hike?

    private var store: HikeStore { outdoors.hikes }

    var body: some View {
        ScrollView {
            if let hike = store.shown, hike.id == id { content(hike).sheetFits() }
        }
        .scrollIndicators(.hidden)
        .sheetHead {
            SheetHeader(Text("Hikes"), back: SheetBack("All hikes", inset: 10) { app.close(.hike(id)) }, onClose: { app.close(.hikes) })
        }
        .accessibilityAction(.escape) { app.close(.hike(id)) }
        .deletesHike($deleting, from: store) { app.close(.hike(id)) }
        .task(id: store.underway == nil) {
            // (the arrival moves without a fix too, and a phone that lies still may send none by itself)
            while store.underway != nil, (try? await Task.sleep(for: .seconds(30))) != nil {
                if store.look(at: AppClock.now) { app.location.renew() }
            }
        }
    }

    private func content(_ hike: Hike) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 12) {
                    if hike.row.sign != nil { HikeSign(row: hike.row, isBig: true) }
                    Text(verbatim: hike.name).type(22, 700, line: 28).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                }
                if !hike.stretch.isEmpty { Text(verbatim: hike.stretch).type(14, line: 19).foregroundStyle(Palette.ink2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
            .contextMenu { ShareLink(item: GpxDocument(hike: hike), preview: SharePreview(hike.name)) { Label("Export as GPX", systemImage: "square.and.arrow.up") } }
            HikeFigures(hike: hike, store: store)
            if let now = store.underway { HikeNowLine(now: now).padding(.top, 4).padding(.horizontal, 16) }
            if let profile = store.profile {
                HikeProfileView(profile: profile, here: store.underway?.at.flatMap(profile.sample), touched: Binding { store.touched } set: { store.touched = $0 })
                    .padding(.leading, 58).padding(.trailing, 16).padding(.top, 10).padding(.bottom, 2)
            }
            CardActions {
                Button { search.plan(to: store.start(of: hike)) } label: { CardActionTitle("Directions", icon: WebIcon.Card.go) }
                    .buttonStyle(.cardAction(isMain: true)).accessibilityLabel("Directions to the start")
                Button { Haptics.play(.swap); store.reverse() } label: { CardActionTitle("Reverse", icon: WebIcon.Hike.swap) }
                    .buttonStyle(.cardAction).accessibilityLabel("Walk it the other way")
                if hike.isYours {
                    Button { deleting = hike } label: { CardActionTitle("Delete", icon: WebIcon.Hike.trash) }.buttonStyle(.cardAction).accessibilityLabel("Delete this hike")
                }
            }
            CardCredit(text: Text(verbatim: hike.isYours ? Wanderland.ownNote : Wanderland.attribution))
        }
    }
}

/// How far you are along a hike, in a line: "2.3 km from the start · 1 h 20 min to go".
private struct HikeNowLine: View {
    let now: HikeNow

    var body: some View {
        text.type(14, line: 19).foregroundStyle(Palette.ink2)
    }

    private var text: Text {
        switch now {
        case .waiting: Text("Waiting for GPS…")
        case .off: Text("Off the trail")
        case .unsure: Text("Walk on a little to see how far is left.")
        case .arrived(let atEnd, _): atEnd ? Text("You have reached the end.") : Text("You have reached the start.")
        case .underway(let a):
            Text(line: [a.isOff ? String(localized: "Off the trail") : nil,
                        a.isToEnd ? String(localized: "\(SportText.hikeKm(a.gone)) from the start") : String(localized: "\(SportText.hikeKm(a.gone)) from the end"),
                        a.minutes.map { String(localized: "\(Hike.duration($0)) to go") }].compactMap(\.self).joined(separator: " · "))
        }
    }
}

/// How long and how high (`.hk-stats`): the whole hike, or what is left of it.
private struct HikeFigures: View {
    let hike: Hike, store: HikeStore

    private var all: [(value: String, label: LocalizedStringKey)] {
        let none = store.heights == .loading ? "…" : "–"
        func metres(_ m: Int?) -> String { m.map { "\($0) m" } ?? none }
        if let ahead = store.underway?.ahead {
            return [(SportText.hikeKm(ahead.km), "Still to go"), (metres(ahead.up), "Still up"), (metres(ahead.down), "Still down"),
                    (ahead.arrival.map { SwissTime.clock($0) } ?? none, ahead.isToEnd ? "Arrival" : "At the start")]
        }
        return [(SportText.hikeKm(hike.km), "Distance"), (metres(store.climb?.up), "Up"), (metres(store.climb?.down), "Down"), (store.minutes.map(Hike.duration) ?? none, "Walking time")]
    }

    var body: some View { CardFigures(all: all) }
}

/// The hike's heights along its way (`.hk-profile`), and where you are on it. A finger on it reads the height there, and the map shows the
/// point.
struct HikeProfileView: View {
    let profile: HikeProfile
    /// You, while you walk it.
    var here: HikeProfile.Sample?
    @Binding var touched: HikeProfile.Sample?
    private static let ink = Color(hex: 0xC55A82), height: CGFloat = 64

    var body: some View {
        let shape = Scale(profile)
        GeometryReader { space in
            let size = space.size
            Curve(profile: profile).equatable()
            if let here { dot(Palette.you).position(shape.point(km: here.km, height: here.height, in: size)) }
            if let touched { finger(touched, shape.point(km: touched.km, height: touched.height, in: size), size) }
            Color.clear.contentShape(Rectangle().inset(by: -8)).gesture(DragGesture(minimumDistance: 8).onChanged { v in
                touched = profile.nearest(km: min(1, max(0, v.location.x / max(size.width, 1))) * shape.km)
            }.onEnded { _ in touched = nil })
        }
        .frame(height: Self.height)
        .environment(\.layoutDirection, .leftToRight)
        .overlay(alignment: .topLeading) { mark(profile.high).alignmentGuide(.leading) { $0.width + 8 }.offset(y: -2) }
        .overlay(alignment: .bottomLeading) { mark(profile.low).alignmentGuide(.leading) { $0.width + 8 } }
        .onDisappear { touched = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: profile.label))
        .accessibilityValue(Text(verbatim: touched.map { "\(SportText.hikeKm($0.km)), \(Self.metres($0.height))" } ?? ""))
        .accessibilityAdjustableAction { direction in
            let step = max(shape.km / 20, 0.01), at = touched?.km ?? 0
            touched = profile.nearest(km: min(shape.km, max(0, direction == .increment ? at + step : at - step)))
        }
        .haptic(.select, trigger: touched == nil) { !$1 }
    }

    private static func metres(_ h: Double) -> String { "\(Int(h.rounded())) m" }

    /// The highest and the lowest point, beside the curve.
    private func mark(_ h: Double) -> some View { Text(verbatim: Self.metres(h)).type(11, line: 14).foregroundStyle(Palette.ink3).fixedSize() }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).overlay { Circle().strokeBorder(.white, lineWidth: 2.5) }.frame(width: 14, height: 14).shadow(color: .black.opacity(0.3), radius: 2, y: 1)
    }

    /// The point under the finger, and over it how far and how high it is.
    @ViewBuilder private func finger(_ s: HikeProfile.Sample, _ at: CGPoint, _ size: CGSize) -> some View {
        dot(Self.ink).position(at)
        Text(line: "\(SportText.hikeKm(s.km)) · \(Self.metres(s.height))").type(12, 600, line: 16).monospacedDigit().foregroundStyle(Palette.ink).fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .surface(Palette.surface, in: Capsule(style: .circular))
            .position(x: min(size.width - 50, max(50, at.x)), y: -14)
    }

    /// Where a height is drawn: 3 points free above and below, and 50 m at the least from the bottom to the top.
    fileprivate struct Scale {
        let km: Double, low: Double, span: Double
        init(_ p: HikeProfile) { (km, low, span) = (max(p.samples.last?.km ?? 0, 0.01), p.low, max(p.high - p.low, 50)) }
        func point(km at: Double, height h: Double, in size: CGSize) -> CGPoint {
            CGPoint(x: at / km * size.width, y: size.height - (h - low) / span * (size.height - 6) - 3)
        }
    }

    /// Some 300 points: drawn once, not for every move of a finger.
    private struct Curve: View, Equatable {
        let profile: HikeProfile

        var body: some View {
            Canvas { context, size in
                let shape = Scale(profile)
                // (a part each: where one ends and the next begins higher up, nobody climbed)
                for part in profile.parts where part.count > 1 {
                    let points = part.map { shape.point(km: $0.km, height: $0.height, in: size) }
                    var line = Path(), area = Path()
                    line.addLines(points)
                    area.addLines([CGPoint(x: points[0].x, y: size.height)] + points + [CGPoint(x: points[points.count - 1].x, y: size.height)])
                    context.fill(area, with: .color(HikeProfileView.ink.opacity(0.16)))
                    context.stroke(line, with: .color(HikeProfileView.ink), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                }
            }
        }
    }
}
