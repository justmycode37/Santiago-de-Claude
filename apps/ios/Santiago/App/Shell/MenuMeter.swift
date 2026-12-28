#if DEBUG
    import OSLog
    import UIKit

    /// How long the frames take while the side menu goes in and out over a page, for the scene "menu-meter": at rest, with a finger that goes
    /// to and fro, and with the button. Written over the page and to the log (category "Meter").
    final class MenuMeter: NSObject {
        private let menu: MenuState
        private var times: [Double] = [], cpu: [Double] = []
        private var last: CFTimeInterval?, worked = 0.0, every = 1 / 60.0, began: CFTimeInterval = 0
        /// The finger goes to and fro.
        private var isMoving = false

        init(_ menu: MenuState) {
            self.menu = menu
        }

        func run(_ name: String) async {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            var lines = [name]
            lines.append(await leg("rest") { try? await Task.sleep(for: .seconds(2)) })
            lines.append(await leg("finger") {
                menu.fingerDown()
                isMoving = true
                try? await Task.sleep(for: .seconds(4))
                isMoving = false
                menu.fingerUp(speed: -2000, isRightToLeft: false)
            })
            lines.append(await leg("button") {
                for _ in 0 ..< 3 {
                    menu.open()
                    try? await Task.sleep(for: .milliseconds(500))
                    menu.close()
                    try? await Task.sleep(for: .milliseconds(500))
                }
            })
            link.invalidate()
            for line in lines {
                Logger(subsystem: "app.omniroute.santiago", category: "Meter").notice("\(line, privacy: .public)")
            }
            show(lines.joined(separator: "\n"))
        }

        private func leg(_ name: String, _ body: () async -> Void) async -> String {
            try? await Task.sleep(for: .milliseconds(600))
            (times, cpu, last, began) = ([], [], nil, CACurrentMediaTime())
            await body()
            func text(_ list: [Double]) -> String {
                let s = list.sorted().map { $0 * 1000 }
                guard !s.isEmpty else { return "–" }
                return String(
                    format: "%.1f · p95 %.1f · worst %.1f",
                    s.reduce(0, +) / Double(s.count),
                    s[Int(Double(s.count - 1) * 0.95)],
                    s.last ?? 0
                )
            }
            let late = times.count { $0 > every * 1.5 }
            return "\(name): \(times.count) frames of \(String(format: "%.1f", every * 1000)) ms, late \(late)\n  \(text(times)) · cpu \(text(cpu))"
        }

        @objc private func tick(_ l: CADisplayLink) {
            let work = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
            if let last { times.append(l.timestamp - last); cpu.append(work - worked) }
            (last, worked, every) = (l.timestamp, work, l.duration)
            guard isMoving else { return }
            let t = (CACurrentMediaTime() - began).truncatingRemainder(dividingBy: 1.4) / 0.7
            menu.finger(moved: MenuProgress.width * (t < 1 ? t : 2 - t), isRightToLeft: false)
        }

        private func show(_ text: String) {
            guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow })
                .first else { return }
            let label = UILabel()
            label.numberOfLines = 0
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            label.backgroundColor = UIColor(white: 0, alpha: 0.85)
            label.textColor = .white
            label.text = text
            label.frame = CGRect(
                origin: CGPoint(x: 12, y: 200),
                size: label.sizeThatFits(CGSize(width: window.bounds.width - 24, height: 500))
            )
            window.addSubview(label)
        }
    }
#endif
