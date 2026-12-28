import Charts
import SwiftUI

/// A hike: how long and how high, its height profile to run a finger along, and the way to its start.
struct HikeScreen: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var deleting: Hike?

    private var store: HikeStore { outdoors.hikes }

    var body: some View {
        let hike = store.shown?.id == id ? store.shown : nil, row = hike?.row ?? store.found.first { $0.id == id }
        OutdoorCard(
            main: hike.map { h in OutdoorMain("Directions") { search.plan(to: store.start(of: h)) } },
            onClose: { app.close(.hike(id)) }
        ) {
            HStack(alignment: .top, spacing: 0) {
                if let row, row.sign != nil { HikeSign(row: row).padding(.leading, 20).padding(.top, 24).padding(
                    .trailing,
                    -8
                ) }
                SheetHeader(
                    Text(verbatim: row?.name ?? String(localized: "Hike")),
                    subtitle: row.flatMap { $0.stretch.isEmpty ? nil : Text(verbatim: $0.stretch) },
                    onClose: { app.close(.hike(id)) }
                ) {
                    if let hike {
                        ShareLink(item: GpxDocument(hike: hike), preview: SharePreview(hike.name)) {
                            RoundButtonLabel("square.and.arrow.up")
                        }
                        .buttonStyle(.plain)
                        .padding(-5)
                        .accessibilityLabel("Export as GPX")
                    }
                }
            }
        } content: {
            if let hike { content(hike) } else { waiting }
        }
        .task(id: id) { if store.shown?.id != id { store.open(id) } }
        .deletesHike($deleting, from: store) { app.close(.hike(id)) }
    }

    @ViewBuilder private var waiting: some View {
        if store.failed == id {
            SheetNote("Could not load that route from swisstopo.", symbol: "wifi.exclamationmark") {
                Button("Try again") { store.open(id) }.buttonStyle(.feltBordered)
            }
        } else {
            HStack(spacing: 10) { ProgressView(); Text("Loading the route…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity).padding(
                    .vertical,
                    40
                )
        }
    }

    @ViewBuilder
    private func content(_ hike: Hike) -> some View {
        let isLoading = store.heights == .loading, now = store.underway
        VStack(alignment: .leading, spacing: 10) {
            OutdoorFacts(facts: now?.ahead.map { ahead($0, isLoading) } ?? whole(hike, isLoading))
            if let now { HikeNowLine(now: now) }
        }
        .task(id: now == nil) {
            // (a phone that lies still may send no fix by itself)
            while store.underway != nil, (try? await Task.sleep(for: .seconds(30))) != nil {
                if store.look(at: AppClock.now) { app.location.renew() }
            }
        }
        if let profile = store.profile {
            HikeProfileChart(
                profile: profile,
                here: now?.at.flatMap(profile.sample),
                touched: Binding { store.touched } set: { store.touched = $0 }
            )
        } else if isLoading {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.fill.quaternary).frame(height: 150)
                .accessibilityHidden(true)
        }
        WrapLayout(spacing: 8, lineSpacing: 8) {
            Button("Reverse") { Haptics.play(.swap); withAnimation(still ? nil : .default) { store.reverse() } }
                .buttonStyle(.chip())
            if hike.isYours { Button("Delete") { deleting = hike }.buttonStyle(.chip()) }
        }
        OutdoorAttribution(text: hike.isYours ? Wanderland.ownNote : Wanderland.attribution)
    }

    private static let none = "–"

    private func whole(_ hike: Hike, _ isLoading: Bool) -> [OutdoorFacts.Fact] {
        let c = store.climb
        return [
            .init(id: "km", label: "Distance", value: SportText.hikeKm(hike.km)),
            .init(id: "up", label: "Up", value: c.map { "\($0.up) m" } ?? Self.none, isLoading: isLoading),
            .init(id: "down", label: "Down", value: c.map { "\($0.down) m" } ?? Self.none, isLoading: isLoading),
            .init(
                id: "time",
                label: "Walking time",
                value: store.minutes.map(Hike.duration) ?? Self.none,
                isLoading: isLoading
            ),
        ]
    }

    private func ahead(_ a: HikeNow.Ahead, _ isLoading: Bool) -> [OutdoorFacts.Fact] {
        [
            .init(id: "km", label: "Still to go", value: SportText.hikeKm(a.km)),
            .init(id: "up", label: "Still up", value: a.up.map { "\($0) m" } ?? Self.none, isLoading: isLoading),
            .init(id: "down", label: "Still down", value: a.down.map { "\($0) m" } ?? Self.none, isLoading: isLoading),
            .init(
                id: "time",
                label: a.isToEnd ? "Arrival" : "At the start",
                value: a.arrival.map(SwissTime.clock) ?? Self.none,
                isLoading: isLoading
            ),
        ]
    }
}

/// How far you are along a hike, in a line: "2.3 km from the start · 1 h 20 min to go".
struct HikeNowLine: View {
    let now: HikeNow

    var body: some View {
        text.font(.subheadline).foregroundStyle(.secondary).monospacedDigit().fixedSize(
            horizontal: false,
            vertical: true
        )
    }

    private var text: Text {
        switch now {
        case .waiting: Text("Waiting for GPS…")
        case .off: Text("Off the trail")
        case .unsure: Text("Walk on a little to see how far is left.")
        case .arrived(let atEnd, _): atEnd ? Text("You have reached the end.") : Text("You have reached the start.")
        case .underway(let a):
            Text(line: [a.isOff ? String(localized: "Off the trail") : nil,
                        a
                            .isToEnd ? String(localized: "\(SportText.hikeKm(a.gone)) from the start") :
                            String(localized: "\(SportText.hikeKm(a.gone)) from the end"),
                        a.minutes.map { String(localized: "\(Hike.duration($0)) to go") }].compactMap(\.self)
                    .joined(separator: " · "))
        }
    }
}

/// The hike's heights along its way. A finger on it reads the height there, and the map shows the point.
struct HikeProfileChart: View {
    let profile: HikeProfile
    /// You, while you walk it.
    var here: HikeProfile.Sample?
    @Binding var touched: HikeProfile.Sample?
    @ScaledMetric(relativeTo: .caption) private var height = 150.0
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            readout
            HikeProfileCurve(profile: profile)
                .overlayPreferenceValue(HikePlotFrame.self) { plot in
                    GeometryReader { space in
                        // (the frame counts from the left, a position from where the text begins)
                        let x = direction == .rightToLeft ? space.size.width - plot.midX : plot.midX
                        HikeProfileFinger(profile: profile, here: here, touched: $touched).frame(
                            width: plot.width,
                            height: plot.height
                        ).position(x: x, y: plot.midY)
                    }
                }
                .frame(height: min(height, 220))
                .onDisappear { touched = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: profile.label))
        .accessibilityValue(touched
            .map { Text(verbatim: "\(SportText.hikeKm($0.km)), \(Self.metres($0.height))") } ?? Text(verbatim: ""))
        .accessibilityAdjustableAction { direction in
            let end = profile.samples.last?.km ?? 0, step = max(end / 20, 0.01), at = touched?.km ?? 0
            touched = profile.nearest(km: min(end, max(0, direction == .increment ? at + step : at - step)))
        }
        .haptic(.select, trigger: touched == nil) { !$1 }
    }

    private static func metres(_ h: Double) -> String {
        "\(Int(h.rounded())) m"
    }

    /// "1240–2010 m", or what is under the finger. In a place of its own: a label at the finger would lie under it.
    private var readout: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let touched { Text("At \(SportText.hikeKm(touched.km))") } else { Text("Height") }
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(verbatim: touched
                .map { Self.metres($0.height) } ?? "\(Int(profile.low.rounded()))–\(Self.metres(profile.high))")
                .font(.headline)
        }
        .monospacedDigit()
    }
}

private extension HikeProfile {
    /// What both charts show: the whole way, and a little room under and over it.
    var kmShown: ClosedRange<Double> { 0 ... max(samples.last?.km ?? 0, 0.01) }
    var heightsShown: ClosedRange<Double> {
        let low = low, span = max(high - low, 50)
        return (low - span * 0.08) ... (low + span * 1.04)
    }
}

/// Where in its view the curve is drawn, beside the axes.
private nonisolated struct HikePlotFrame: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

/// The curve and its axes, some 600 marks: drawn again for another hike, not for every move of the finger. So the profile is all it
/// holds: with a binding (read or not) or a closure it would be drawn again each time.
private struct HikeProfileCurve: View {
    let profile: HikeProfile

    var body: some View {
        // (a part each: where one ends and the next begins higher up, nobody climbed)
        let samples = profile.parts.enumerated().flatMap { n, part in part.map { (part: n, at: $0) } }
        let all = Array(samples.enumerated()), end = profile.samples.last?.km ?? 0
        let heights = profile.heightsShown, ink = Palette.accent
        Chart {
            ForEach(all, id: \.offset) { _, s in
                AreaMark(
                    x: .value("Distance", s.at.km),
                    yStart: .value("Lowest", heights.lowerBound),
                    yEnd: .value("Height", s.at.height),
                    series: .value(Text(verbatim: ""), s.part)
                )
                .foregroundStyle(LinearGradient(
                    colors: [ink.opacity(0.32), ink.opacity(0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                ))
            }
            ForEach(all, id: \.offset) { _, s in
                LineMark(
                    x: .value("Distance", s.at.km),
                    y: .value("Height", s.at.height),
                    series: .value(Text(verbatim: ""), s.part)
                )
                .foregroundStyle(ink)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .chartXScale(domain: profile.kmShown)
        .chartYScale(domain: heights)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { v in
                // (the last one ends at its place: beside it there is no room for large text)
                let km = v.as(Double.self) ?? 0
                AxisValueLabel(anchor: v.index == 0 ? .topLeading : km > end * 0.8 ? .topTrailing : .top) {
                    Text(verbatim: String(format: "%g km", km)).fixedSize()
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(Palette.line)
                // (beside the mark where you are, also at the end of the trail)
                AxisValueLabel(horizontalSpacing: 12) { if let m = v.as(Double.self) { Text(verbatim: "\(Int(m)) m") } }
            }
        }
        .chartOverlay { chart in
            GeometryReader { space in
                Color.clear.preference(key: HikePlotFrame.self, value: chart.plotFrame.map { space[$0] } ?? .zero)
            }
        }
    }
}

/// Over the curve, on the same scales: marks where you are, takes the finger and marks the point under it.
private struct HikeProfileFinger: View {
    let profile: HikeProfile
    let here: HikeProfile.Sample?
    @Binding var touched: HikeProfile.Sample?
    @State private var km: Double?

    var body: some View {
        Chart {
            if let here {
                PointMark(x: .value("Distance", here.km), y: .value("Height", here.height)).symbolSize(190)
                    .foregroundStyle(Palette.sheet)
                PointMark(x: .value("Distance", here.km), y: .value("Height", here.height)).symbolSize(100)
                    .foregroundStyle(Palette.accent)
            }
            if let touched {
                RuleMark(x: .value("Distance", touched.km)).foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Distance", touched.km), y: .value("Height", touched.height)).symbolSize(150)
                    .foregroundStyle(Palette.sheet)
                PointMark(x: .value("Distance", touched.km), y: .value("Height", touched.height)).symbolSize(70)
                    .foregroundStyle(Palette.accent)
            }
        }
        .chartXScale(domain: profile.kmShown)
        .chartYScale(domain: profile.heightsShown)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartXSelection(value: $km)
        .onChange(of: km) { _, km in touched = km.flatMap(profile.nearest) }
    }
}
