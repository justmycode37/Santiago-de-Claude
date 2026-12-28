#if DEBUG
    import UIKit

    /// How long the frames take while one swipes through the cover of Explore and scrolls the page, and what its photos cost in memory, for the
    /// scene "explore-meter". Written over the page.
    final class ExploreMeter: NSObject {
        private var times: [Double] = [], cpu: [Double] = []
        /// Where the page was at each late frame, and how long the main thread worked on it (ms).
        private var spots: [String] = []
        private var place: () -> CGFloat = { 0 }
        private var last: CFTimeInterval?, worked = 0.0, every = 1 / 60.0, began: CFTimeInterval = 0
        private var move: ((Double) -> Void)?

        /// The app's, and what of it the photos have.
        static var memory: String { "\(WorldWatch.memory() / 1_000_000) MB, photos \(PhotoMemory.bytes / 1_000_000)" }

        /// - Parameter before: the memory before the page was opened
        /// - Parameter behind: opens the map in front of it, and comes back when a warning that the memory is short was given
        func run(before: String, behind: () -> Void) async {
            var lines = ["before \(before)", "open \(Self.memory)"]
            guard let (cover, page) = Self.parts else { return show("no cover") }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            place = { page.contentOffset.y }
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            lines.append(await leg("rest", 2) { _ in })
            let wide = cover.contentSize.width - cover.bounds.width, top = page.contentOffset.y,
                long = page.contentSize.height - page.bounds.height + page.adjustedContentInset.bottom
            lines.append(await leg("cover", 5) { t in cover.contentOffset.x = wide * (0.5 - 0.5 * cos(t * 2.2)) })
            cover.contentOffset.x = 0
            lines
                .append(await leg("page", 6) { t in
                    page.contentOffset.y = top + (long - top) * (0.5 - 0.5 * cos(t * 2.2))
                })
            page.contentOffset.y = top
            link.invalidate()
            lines.append("after \(Self.memory)")
            // (a page left in the moment in which its scroll view was set from outside can stand still half-way, and keep its photos)
            try? await Task.sleep(for: .milliseconds(300))
            behind()
            try? await Task.sleep(for: .seconds(6))
            lines.append("behind the map \(Self.memory)")
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            try? await Task.sleep(for: .seconds(4))
            lines.append("and after a warning \(Self.memory)")
            show(lines.joined(separator: "\n"))
        }

        private func leg(_ name: String, _ seconds: Double, _ move: @escaping (Double) -> Void) async -> String {
            try? await Task.sleep(for: .milliseconds(600))
            (times, cpu, spots, last, began, self.move) = ([], [], [], nil, CACurrentMediaTime(), move)
            try? await Task.sleep(for: .seconds(seconds))
            self.move = nil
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
            return "\(name): \(times.count) frames of \(String(format: "%.1f", every * 1000)) ms, late \(times.count { $0 > every * 1.5 })\n  \(text(times)) · cpu \(text(cpu))" +
                (spots.isEmpty ? "" : "\n  late at \(spots.prefix(24).joined(separator: " "))")
        }

        @objc private func tick(_ l: CADisplayLink) {
            let work = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
            if let last {
                times.append(l.timestamp - last)
                cpu.append(work - worked)
                if l.timestamp - last > l
                    .duration * 1.5 { spots.append("\(Int(place())):\(Int((work - worked) * 1000))") }
            }
            (last, worked, every) = (l.timestamp, work, l.duration)
            move?(CACurrentMediaTime() - began)
        }

        /// The cover's scroll view, and the page's around it.
        private static var parts: (cover: UIScrollView, page: UIScrollView)? {
            guard let window,
                  let cover = scrolls(window)
                      .first(where: { $0.contentSize.width > $0.bounds.width * 1.5 && $0.bounds.height > 380 }),
                  let page = sequence(first: cover.superview, next: { $0?.superview })
                      .compactMap({ $0 as? UIScrollView }).first else { return nil }
            return (cover, page)
        }

        /// The page scrolled so far down, and the cover swiped so far, for a picture of what is between two.
        static func scroll(down: CGFloat, across: CGFloat) {
            guard let (cover, page) = parts else { return }
            cover.contentOffset.x += across
            page.contentOffset.y += down
        }

        private static var window: UIWindow? {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        }
        private static func scrolls(_ v: UIView) -> [UIScrollView] {
            ((v as? UIScrollView).map { [$0] } ?? []) + v
                .subviews.flatMap { scrolls($0) }
        }

        private func show(_ text: String) {
            guard let window = Self.window else { return }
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
