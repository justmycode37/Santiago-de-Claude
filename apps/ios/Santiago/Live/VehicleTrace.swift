#if DEBUG
    import CoreLocation
    import UIKit

    /// How calmly the map goes with a vehicle, in numbers (`dev.sh shot vehicle-trace out.png --wait 45 -- -santiago.trace /path/file.csv`): a train near Bern
    /// is tapped, followed while its card goes down and up, and left alone while it does so again. For every frame the file has the seconds, what
    /// happens, where on the screen the train is drawn, a place on the ground is, and the sheet's height; `scripts/vehicle-trace.mjs` reads it.
    final class VehicleTrace: NSObject {
        private let app: AppModel, vehicles: LiveVehiclesStore, id: String
        private var rows = ["t,phase,vehicleX,vehicleY,groundX,groundY,sheet"], phase = "tap", link: CADisplayLink?,
                    began = CACurrentMediaTime()
        private var ground: (at: CLLocationCoordinate2D, phase: String)?

        private init(_ app: AppModel, _ vehicles: LiveVehiclesStore, _ id: String) {
            (self.app, self.vehicles, self.id) = (
                app,
                vehicles,
                id
            )
        }

        /// The fastest train on its way there that does not arrive meanwhile.
        static func run(_ app: AppModel, _ vehicles: LiveVehiclesStore) async {
            app.settings.settings.liveVehicles = true
            app.map.show(CLLocationCoordinate2D(latitude: 46.9620, longitude: 7.4700), zoom: 14.2, animated: false)
            func trains() -> [MapVehicle] {
                vehicles.vehicles
                    .filter {
                        $0.live && $0.make.rail && $0.hop.mode == .rail && !$0.hop.standing && $0.hop.arr - vehicles
                            .engineNow() > 45
                    }
            }
            for _ in 0 ..< 160 where trains().isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard let v = trains().max(by: { ($0.hop.way?.motion?.cruise ?? 0) < ($1.hop.way?.motion?.cruise ?? 0) })
            else { return }
            // (it stands somewhat off the middle, as where one taps)
            if let c = vehicles.coordinate(of: v.id) { app.map.show(
                LiveGeo.offset(c, east: 90, north: 60),
                zoom: 16,
                animated: false
            ) }
            try? await Task.sleep(for: .seconds(2))
            await VehicleTrace(app, vehicles, v.id).run()
        }

        private func run() async {
            let l = CADisplayLink(target: self, selector: #selector(frame))
            l.add(to: .main, forMode: .common)
            link = l
            func wait(_ seconds: Double) async {
                try? await Task.sleep(for: .seconds(seconds))
            }
            vehicles.vehicleTapped(id)
            await wait(4)
            vehicles.follow(id)
            phase = "start"; await wait(2.5)
            phase = "follow"; await wait(8)
            phase = "follow-down"; app.detent = .peek; await wait(3)
            phase = "follow-up"; app.detent = .half; await wait(3)
            vehicles.stopFollowing()
            phase = "stop"; await wait(1.5)
            phase = "still-down"; app.detent = .peek; await wait(3)
            phase = "still-up"; app.detent = .half; await wait(3)
            l.invalidate()
            if let to = UserDefaults.standard
                .string(forKey: "santiago.trace")
            { try? rows.joined(separator: "\n").write(
                toFile: to,
                atomically: true,
                encoding: .utf8
            ) }
            vehicles.follow(id)
        }

        @objc private func frame() {
            guard let layer = app.map.layers.lazy.compactMap({ $0 as? VehicleLayer }).first else { return }
            if ground?.phase != phase { ground = (app.map.debugMiddle, phase) }
            let v = layer.debugPlace(id), g = app.map.debugPoint(ground!.at)
            func s(_ x: CGFloat?) -> String {
                x.map { String(format: "%.2f", $0) } ?? ""
            }
            rows.append([
                String(format: "%.4f", CACurrentMediaTime() - began),
                phase,
                s(v?.x),
                s(v?.y),
                s(g?.x),
                s(g?.y),
                s(app.sheetHeight)
            ].joined(separator: ","))
        }
    }
#endif
