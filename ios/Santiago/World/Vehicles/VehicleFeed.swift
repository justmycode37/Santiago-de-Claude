import CoreGraphics
import CoreLocation
import Foundation
import QuartzCore

/// The app's vehicles (`VehicleSource`) for the world: the same ones, lying the same way on their tracks as `VehicleLayer` has
/// them, but worked out half a second ahead and away from the main thread.
final class VehicleFeed: WorldVehicles {
    private weak var source: (any VehicleSource)?
    private let ways = Ways()
    /// How its words are drawn.
    var theme: MapTheme { didSet { if theme != oldValue { arts = [:] } } }
    /// What a picture's name stands for: made anew with each answer.
    private var arts: [String: (MapTheme) -> (UIImage, CGSize)] = [:]

    init(_ source: any VehicleSource, theme: MapTheme) { (self.source, self.theme) = (source, theme) }

    var isOn: Bool { source.map { !$0.vehicles.isEmpty } ?? false }

    func strength(at zoom: Double) -> Double {
        guard let source else { return 0 }
        return source.showsAtAnyZoom || source.focusedVehicle != nil ? 1 : VehicleLook.strength(zoom)
    }

    /// All that the other thread needs to know.
    private struct Ask: Sendable {
        var list: [MapVehicle], engine: Double, clock: Double
        var round: CLLocationCoordinate2D, reach: Double, isNear: Bool, hasSigns: Bool
        var focus: String?, open: String?, isStale: Bool
        var tunnels: RailTunnels?, mark: (@Sendable (CLLocationCoordinate2D, String) -> CLLocationCoordinate2D?)?
    }

    func vehicles(at time: Double, round: CLLocationCoordinate2D, reach: Double, isNear: Bool, hasSigns: Bool) async -> [WorldVehicle] {
        guard let source else { return [] }
        let list = source.vehicles
        if arts.count > 1500 { arts = [:] }
        for v in list { name(v) }
        let ask = Ask(list: list, engine: source.engineNow() + time - CACurrentMediaTime(), clock: time, round: round, reach: reach, isNear: isNear, hasSigns: hasSigns,
                      focus: source.focusedVehicle, open: source.openVehicle, isStale: source.isStale, tunnels: source.layout.tunnels, mark: source.layout.bodies.stopMark)
        return await ways.work(ask)
    }

    // MARK: Its pictures

    private nonisolated static func dot(_ v: MapVehicle) -> String { "dot|\(LineColors.color(for: v.line).bg)" }
    private nonisolated static func badge(_ v: MapVehicle) -> String { "badge|\(v.line.hashValue)|\(v.extra)" }
    private nonisolated static func sign(_ v: MapVehicle) -> String { v.headsign.isEmpty ? "" : "sign|\(v.headsign)" }

    private func name(_ v: MapVehicle) {
        let dot = Self.dot(v), badge = Self.badge(v), sign = Self.sign(v)
        func icon(_ i: MapIcon) -> (MapTheme) -> (UIImage, CGSize) { { t in (i.image(t), CGSize(width: i.size.width + 2 * i.bleed, height: i.size.height + 2 * i.bleed)) } }
        if arts[dot] == nil { arts[dot] = { t in let c = LineColors.color(for: v.line); return icon(MapIcon.vehicleDot(t.dark ? c.darkLine : c.bg))(t) } }
        if arts[badge] == nil { arts[badge] = icon(MapIcon.vehicle(v.line, extra: v.extra)) }
        if !sign.isEmpty, arts[sign] == nil {
            arts[sign] = { t in
                let image = MapNameStyle(size: 11, ink: 0x444444, darkInk: 0xE5E5E5, maxWidth: 160).image("→ \(v.headsign)", t)
                return (image, image.size)
            }
        }
    }

    func picture(_ name: String, dark: Bool) -> (image: CGImage, size: CGSize)? {
        guard let (image, size) = arts[name]?(theme), let c = image.cgImage else { return nil }
        return (c, size)
    }

    // MARK: Away from the main thread

    private actor Ways {
        private let layout = VehicleLayout()

        func work(_ a: Ask) -> [WorldVehicle] {
            layout.tunnels = a.tunnels
            // (known once they are read, and the same from then on: setting them forgets all ways)
            if layout.bodies.stopMark == nil, let mark = a.mark { layout.bodies.stopMark = mark }
            layout.keep(Set(a.list.map(\.id)))
            layout.step(a.list, at: a.engine, clock: a.clock) { LiveGeo.distM($0, a.round) < a.reach * 2 }
            if !a.isNear {
                return a.list.compactMap { v in
                    guard let s = layout.shown[v.id], LiveGeo.distM(s.coordinate, a.round) < a.reach else { return nil }
                    return self.vehicle(v, s, [], [], s.speed, a)
                }
            }
            return layout.place(a.list, clock: a.clock) { c, long in
                let d = LiveGeo.distM(c, a.round)
                return d < a.reach + long ? .yes : d < a.reach * 2 ? .near : .no
            }.map { vehicle($0.vehicle, $0.shown, $0.cars ?? [], $0.tunnel, $0.speed, a) }
        }

        private func vehicle(_ v: MapVehicle, _ s: VehicleMotion.Shown, _ cars: [(CLLocationCoordinate2D, CLLocationCoordinate2D)], _ under: [Bool], _ speed: Double, _ a: Ask) -> WorldVehicle {
            let c = LineColors.color(for: v.line), isAside = a.focus != nil && a.focus != v.id, isChosen = a.focus == v.id || a.open == v.id, isPale = a.isStale || !v.live
            var w = WorldVehicle(id: v.id, place: s.coordinate)
            w.cars = cars.enumerated().map { WorldVehicle.Car(rear: $1.0, front: $1.1, isUnder: $0 < under.count && under[$0]) }
            // (its badge stands over the middle of what is seen of it)
            if !cars.isEmpty { let m = cars[cars.count / 2]; w.place = Self.between(cars.count % 2 == 1 ? m.0 : cars[cars.count / 2 - 1].1, cars.count % 2 == 1 ? m.1 : m.0) }
            (w.width, w.height) = (v.make.width, Self.height(v.hop.mode))
            (w.cabAtFront, w.cabAtRear) = (true, v.make.cabs > 1)
            (w.colour, w.darkColour) = (c.bg, c.darkLine)
            w.alpha = isAside ? 0.3 : isPale ? 0.55 : 1
            // (from near, those beside the one that is followed have no badge)
            w.wordsAlpha = isAside ? (a.isNear ? 0 : 0.3) : isPale ? (a.isNear ? 0.7 : 0.45) : 1
            (w.speed, w.isChosen, w.steepest, w.onRails) = (speed, isChosen, Self.steepest(v.hop.mode), Self.onRails(v.hop.mode))
            (w.dot, w.badge, w.sign) = (VehicleFeed.dot(v), VehicleFeed.badge(v), a.hasSigns ? VehicleFeed.sign(v) : "")
            return w
        }

        private static func between(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
        }

        private static func onRails(_ m: Kante_V1_Mode) -> Bool {
            switch m {
            case .rail, .tram, .metro, .rack, .funicular: true
            default: false
            }
        }

        private static func steepest(_ m: Kante_V1_Mode) -> Double {
            switch m {
            case .rail: 0.04
            case .tram, .metro: 0.1
            case .rack: 0.3
            case .funicular, .cableway: 1.2
            case .boat: 0
            default: 0.15
            }
        }

        /// Metres from the ground to the roof, as they are built: double-deckers are not known as such.
        private static func height(_ m: Kante_V1_Mode) -> Double {
            switch m {
            case .rail: 4.2
            case .tram, .metro, .rack: 3.6
            case .funicular: 3.4
            case .cableway: 2.6
            case .boat: 6
            default: 3.1
            }
        }
    }
}
