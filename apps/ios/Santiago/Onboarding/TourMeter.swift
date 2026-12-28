#if DEBUG
    import MapLibre
    import os
    import UIKit

    /// What the tour costs next to the map in 3D, for the scene `tour-meter`: the map is turned round once, then the tour goes through all its pages by itself. How long the frames took on
    /// each, how long the main thread worked on them, and the most memory there was, are written in the log and over the app.
    final class TourMeter: NSObject {
        static var now: TourMeter?
        private var name = "", lines: [String] = []
        private var times: [Double] = [], cpu: [Double] = [], memory: UInt64 = 0, graphics = 0
        private var last: CFTimeInterval?, worked = 0.0, every = 1 / 60.0
        private var link: CADisplayLink?
        private var place: (() -> Double)?, drawn = 0
        private weak var app: AppModel?
        /// Only "Say where to.", come to twice.
        private(set) var isSearchOnly = false
        /// What was done on the page, and how long the main thread was at it.
        private var notes: [String] = []
        /// The map's own 3D, if it has any.
        private var world: WorldRenderer? { (app?.map.hostView().world as? WorldMap)?.renderer }
        private let device = MTLCreateSystemDefaultDevice()

        /// - Parameter isFirst: as on the very first start, without the map before it
        static func run(_ app: AppModel, isFirst: Bool = false, isSearchOnly: Bool = false) async {
            let m = TourMeter()
            (now, m.app, m.isSearchOnly) = (m, app, isSearchOnly)
            if isFirst || isSearchOnly { (TourScreen.plays, app.wantsOnboarding) = (true, true); return }
            app.settings.settings.liveVehicles = false
            app.page = .map
            app.map.setCamera(
                center: CLLocationCoordinate2D(latitude: 47.3782, longitude: 8.5392),
                zoom: 15.5,
                heading: 0,
                pitch: 60,
                duration: 0
            )
            try? await Task.sleep(for: .seconds(20))
            m.begin("map")
            for i in 1 ... 4 {
                app.map.setCamera(heading: Double(i) * 90, duration: 2, curve: .linear)
                try? await Task.sleep(for: .seconds(2))
            }
            m.end()
            TourScreen.plays = true
            app.wantsOnboarding = true
        }

        /// - Parameter place: how far the pages are swiped, in pages from the first: where one really is, also from right to left
        func begin(_ page: String, place: (() -> Double)? = nil) {
            end()
            self.place = place
            (drawn, name, times, cpu, last, memory, graphics, notes) = (
                world?.gpu.ring.frame ?? 0,
                page,
                [],
                [],
                nil,
                0,
                0,
                []
            )
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            l.add(to: .main, forMode: .common)
            link = l
        }

        func end() {
            guard let link else { return }
            link.invalidate()
            self.link = nil
            func text(_ list: [Double]) -> String {
                let s = list.sorted().map { $0 * 1000 }
                return s.isEmpty ? "–" : String(
                    format: "%.1f / %.1f / %.1f",
                    s[s.count / 2],
                    s[Int(Double(s.count - 1) * 0.95)],
                    s.last ?? 0
                )
            }
            lines
                .append("\(name): \(times.count) frames, late \(times.count { $0 > every * 1.5 }) · \(text(times)) ms · main \(text(cpu)) · \(memory >> 20) MB, graphics \(graphics >> 20)" +
                    (place.map { String(
                        format: " · at %.2f",
                        $0()
                    ) } ?? "")
                    + longest + (notes.isEmpty ? "" : " · " + notes.joined(separator: ", ")) + " · map: " +
                    (world.map { "\($0.gpu.ring.frame - drawn) frames" } ?? "no 3D") +
                    (app?.map.isAsleep == true ? ", asleep" : ""))
        }

        /// The three longest frames over 33 ms: when each came, how long it was, and how much of it the main thread worked.
        private var longest: String {
            var at = 0.0
            let slow = zip(times, cpu).map { t, c in at += t; return (at: at, t: t, c: c) }.filter { $0.t > 0.033 }
            return " · over 33 ms: \(slow.count)" + slow.sorted { $0.t > $1.t }.prefix(3).map { String(
                format: " [%.0f, main %.0f, by %.2f s]",
                $0.t * 1000,
                $0.c * 1000,
                $0.at
            ) }.joined()
        }

        /// Something the page did on the main thread, by the clock.
        static func note(_ name: String, since start: CFTimeInterval) {
            now?.notes.append(String(
                format: "%@ %.0f ms",
                name,
                (CACurrentMediaTime() - start) * 1000
            ))
        }

        /// The tour is over: what it was.
        func finish() {
            end()
            Self.now = nil
            for l in lines {
                Logger(subsystem: "app.omniroute.santiago", category: "Tour").notice("METER \(l, privacy: .public)")
            }
            guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow })
                .first else { return }
            let label = UILabel()
            label.numberOfLines = 0
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            (label.backgroundColor, label.textColor) = (UIColor(white: 0, alpha: 0.85), .white)
            label.text = "half / 95 of 100 / worst\n" + lines.joined(separator: "\n")
            label.frame = CGRect(
                origin: CGPoint(x: 12, y: 200),
                size: label.sizeThatFits(CGSize(width: window.bounds.width - 24, height: 500))
            )
            window.addSubview(label)
        }

        @objc private func tick(_ l: CADisplayLink) {
            let work = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
            if let last {
                times.append(l.timestamp - last)
                cpu.append(work - worked)
            }
            (last, worked, every) = (l.timestamp, work, l.duration)
            if times.count % 15 == 0 { (memory, graphics) = (
                max(memory, WorldWatch.memory()),
                max(graphics, device?.currentAllocatedSize ?? 0)
            ) }
        }
    }
#endif
