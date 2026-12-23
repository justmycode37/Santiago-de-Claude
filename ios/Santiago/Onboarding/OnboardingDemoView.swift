import MapKit
import SwiftUI

/// The demo of the introduction: a short journey in Bern played by itself on a tilted map — the walk across Hirschengraben to
/// the tram, the ride of one stop, the walk to the main station. A card at the top says what the app tells you at that
/// moment. Holding a finger on the picture runs it twice as fast; with "reduce motion" nothing moves by itself and each press of
/// the button shows the next act as a still picture (docs/onboarding.md).
struct OnboardingDemoView: View {
    var player: DemoPlayer

    var body: some View {
        let f = player.frame
        ZStack(alignment: .top) {
            Map(position: .constant(.camera(MapCamera(centerCoordinate: f.center, distance: f.distance, heading: f.heading, pitch: 54))),
                interactionModes: []) {
                // the ride: tram 9's track, in rose with a white edge
                MapPolyline(coordinates: DemoRoute.track.coordinates(from: DemoRoute.rideStart - 30, to: DemoRoute.rideEnd + 26))
                    .stroke(.white, style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: DemoRoute.track.coordinates(from: DemoRoute.rideStart - 30, to: DemoRoute.rideEnd + 26))
                    .stroke(Palette.rose, style: StrokeStyle(lineWidth: 6.5, lineCap: .round, lineJoin: .round))
                // the walks: sun, with a dark edge, as the journey map draws them
                ForEach([0, 1], id: \.self) { i in
                    let line = i == 0 ? DemoRoute.walk1 : DemoRoute.walk3
                    MapPolyline(coordinates: line.coordinates(step: 3))
                        .stroke(Color(hex: 0x14161A), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: line.coordinates(step: 3))
                        .stroke(Palette.walk, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                }
                stop("Hirschengraben", DemoRoute.coordinate(DemoRoute.track.at(DemoRoute.rideStart)))
                stop("Bern, Bahnhof", DemoRoute.coordinate(DemoRoute.track.at(DemoRoute.rideEnd)))
                stop("Main entrance", DemoRoute.coordinate(DemoRoute.walk3Points.last!))
                Annotation("", coordinate: f.you, anchor: .center) { Puck(tram: f.asTram) }
            }
            .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
            .allowsHitTesting(false)

            card(f.card)
                .padding(.horizontal, 16).padding(.top, 12)
                .animation(.easeInOut(duration: 0.25), value: f.card)

            if f.planVisible {
                PlanGlance().transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.5), value: f.planVisible)
        .contentShape(Rectangle())
        // a finger held on the picture runs the journey twice as fast
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in player.rate = 2 }.onEnded { _ in player.rate = 1 })
        .task(id: player.reduceMotion) {
            guard !player.reduceMotion else { return }
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                let now = ContinuousClock.now
                let dt = last.duration(to: now)
                last = now
                player.advance(by: Double(dt.components.seconds) + Double(dt.components.attoseconds) * 1e-18)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func stop(_ name: String, _ c: CLLocationCoordinate2D) -> some MapContent {
        Annotation(name, coordinate: c, anchor: .center) {
            Circle().fill(.white).frame(width: 14, height: 14).overlay(Circle().strokeBorder(Palette.navy, lineWidth: 3.5))
        }
        .annotationTitles(.visible)
    }

    private func card(_ c: DemoCard) -> some View {
        let (symbol, title, sub, color): (String, LocalizedStringKey, LocalizedStringKey, MapColor) = {
            switch c {
            case .walkToTram: return ("figure.walk", "Walk to tram platform B", "Across Hirschengraben, 40 m. Tram 9 comes in 1 min", .sun)
            case .waiting: return ("clock", "Waiting for tram 9", "Bern, Hirschengraben, platform B", .navy)
            case .onTram: return ("tram.fill", "You’re on tram 9", "The app noticed that you got on. Next stop: Bern, Bahnhof", .rose)
            case .getOff: return ("mappin.and.ellipse", "Bern, Bahnhof: get off here", "Then a short walk to the main entrance of the station", .navy)
            case .walkToStation: return ("figure.walk", "Walk to the main entrance", "Across Bahnhofplatz and under the Baldachin, 100 m", .sun)
            case .arrived: return ("mappin.and.ellipse", "You have arrived", "Bern main station, main entrance", .navy)
            }
        }()
        return HStack(spacing: 12) {
            SettingIcon(symbol: symbol, color: color, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(sub).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .accessibilityElement(children: .combine)
    }
}

/// You on the map: a blue dot walking, or tram 9's badge riding.
private struct Puck: View {
    let tram: Bool

    var body: some View {
        ZStack {
            if tram {
                HStack(spacing: 3) {
                    Image(systemName: "tram.fill").font(.system(size: 13, weight: .bold))
                    Text("9").font(.system(size: 14, weight: .heavy))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Palette.rose, in: Capsule())
                .overlay(Capsule().strokeBorder(.white, lineWidth: 2.5))
            } else {
                Circle().fill(Palette.accent).frame(width: 18, height: 18).overlay(Circle().strokeBorder(.white, lineWidth: 3))
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
    }
}

/// The trip at a glance, over the map while the demo begins.
private struct PlanGlance: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your trip").font(.caption.weight(.semibold)).foregroundStyle(Palette.accentInk)
            Text("Hirschengraben to Bern main station").font(.title2.bold())
            leg("figure.walk", .sun, "Walk to the tram", "Across Hirschengraben to platform B, 40 m")
            leg("tram.fill", .rose, "Tram 9", "One stop to Bern, Bahnhof")
            leg("figure.walk", .sun, "Walk to the station", "Under the Baldachin to the main entrance, 100 m")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(.background)
    }

    private func leg(_ symbol: String, _ color: MapColor, _ title: LocalizedStringKey, _ sub: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            SettingIcon(symbol: symbol, color: color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(sub).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// Where the demo is: its clock (running, or stepped act by act with "reduce motion"), kept by the introduction so its bottom
/// bar can follow.
@Observable
final class DemoPlayer {
    private(set) var elapsed = 0.0
    var rate = 1.0
    /// Reduce motion: the act shown as a still, -1 before the first.
    private(set) var still = -1
    var reduceMotion = false

    var time: Double { reduceMotion ? (still < 0 ? 0 : DemoTimeline.stills[min(still, DemoTimeline.stills.count - 1)]) : elapsed }
    var frame: DemoFrame { DemoTimeline.frame(at: time) }
    /// The journey is at its end: the button says "Continue".
    var finished: Bool { reduceMotion ? still >= DemoTimeline.stills.count - 1 : elapsed >= DemoTimeline.end }

    func advance(by dt: Double) { elapsed = min(elapsed + dt * rate, DemoTimeline.end + 1) }

    /// Reduce motion: on to the next act as a still picture; false when there is none.
    func next() -> Bool {
        guard reduceMotion, still < DemoTimeline.stills.count - 1 else { return false }
        still += 1
        return true
    }
}
