#if DEBUG
    import ActivityKit
    import SwiftUI

    /// The followed journey as it stands on the Lock Screen and in the Dynamic Island, in every state, for pictures (`OutsideScenes`): a made-up
    /// morning from Münchenbuchsee to Uster.
    struct TripSample {
        var name: String
        var now: TripNow
        var isStale = false

        private static func line(_ category: String, _ number: String, _ op: String) -> ShownLine {
            ShownLine(
                category: category,
                number: number,
                operator: op
            )
        }
        private static let s3 = line("S", "3", "BLS AG (bls)"), ic = line("IC", "8", "Schweizerische Bundesbahnen SBB"),
                           s15 = line(
                               "S",
                               "15",
                               "Schweizerische Bundesbahnen SBB"
                           )
        /// Minutes after setting out at 07:42.
        private static let rides: [(ShownLine, Double, Double)] = [(s3, 11, 27), (ic, 39, 124), (s15, 140, 162)]

        nonisolated private static func text(_ m: Double) -> String {
            let t = 7 * 60 + 42 + Int(m); return String(
                format: "%02d:%02d",
                (t + 1440) / 60 % 24,
                (t + 1440) % 60
            )
        }
        fileprivate static let last = "Uster"
        /// `at`: minutes after 07:42
        private static func trip(
            _ at: Double,
            _ tone: TripNow.Tone,
            _ symbol: String,
            _ verb: String? = nil,
            _ how: String? = nil,
            _ place: String? = nil,
            sign: String? = nil,
            _ line: ShownLine? = nil,
            _ detail: String? = nil,
            isThen: Bool? = nil,
            warning: String? = nil,
            level: TripNow.Level = .late,
            until: Double? = nil,
            _ clock: TripNow.Clock? = nil,
            late: Int = 0,
            haste: TripNow.Level? = nil,
            isNow: Bool? = nil,
            isAhead: Bool = false,
            short: String? = nil,
            title: String = ""
        ) -> TripNow {
            let at0 = at, start = Date.now.addingTimeInterval(-at * 60), at = start.timeIntervalSince1970
            let bar = TripLine(
                departure: at,
                arrival: at + 162 * 60,
                rides: rides.map { ($0.0, at + $0.1 * 60, at + $0.2 * 60) }
            )
            let isLast = clock == .arrival && place == last, late = late > 0 ? SwissTime.shortDelay(late) : nil
            return TripNow(
                tone: tone,
                symbol: symbol,
                title: title,
                verb: verb,
                verbShort: short,
                how: how,
                place: place,
                sign: sign,
                badge: line.map { TripNow.Badge($0) },
                detail: detail,
                isThen: isThen,
                warning: warning,
                warningLevel: level,
                until: isAhead ? nil : until.map { start.addingTimeInterval($0 * 60) },
                clock: clock,
                untilText: until.map(text),
                untilLabel: until.map(text)
                    .flatMap { t in
                        clock == .departure ? String(localized: "Leaves \(t)") : clock == .arrival ?
                            "\(String(localized: "Arrival")) \(t)" : nil
                    },
                untilLate: late,
                haste: haste,
                start: start,
                end: start.addingTimeInterval(162 * 60),
                legs: TripNow.legs(bar),
                arrival: isLast ? text(until ?? 162) : text(162),
                late: isLast ? late : nil,
                isNow: isNow,
                asOf: .now,
                asOfText: String(localized: "As of \(text(at0))"),
                isAhead: isAhead
            )
        }

        static var all: [TripSample] {
            let walk = String(localized: "Walk"), on = String(localized: "Get on"), off = String(localized: "Get off"),
                change = String(localized: "Change here"), platform = String(localized: "Platform"), foot = "figure.walk"
            func pl(_ s: String) -> String {
                String(localized: "Platform \(s)")
            }
            let level = String(localized: "level \("−3")"), stops2 = String(localized: "\(2) stops"),
                next = String(localized: "Next stop"), leaves = text(11), changes = text(140),
                then = "\(pl("41/42")) · \(changes) · \(level)",
                exit = "figure.walk.departure", wrong = "exclamationmark.triangle"
            func to(_ s: String) -> String {
                String(localized: "to \(s)")
            }
            let via = "Stettbach", before = "\(leaves) · \(pl("2")) · \(to("Belp"))", here = "Münchenbuchsee", hb = "Zürich HB"
            let ride = trip(98.3, .ride, "tram.fill", off, stops2, hb, s15, then, isThen: true, until: 124, .arrival)
            return [
                TripSample(
                    name: "hours",
                    now: trip(-474, .walk, foot, walk, "800 m", here, s3, before, until: 0, .leave)
                ),
                TripSample(
                    name: "before",
                    now: trip(-25.5, .walk, foot, walk, "800 m", here, s3, before, until: 0, .leave)
                ),
                TripSample(
                    name: "walk",
                    now: trip(
                        3.3,
                        .walk,
                        foot,
                        walk,
                        "350 m",
                        platform,
                        sign: "2",
                        s3,
                        to("Belp"),
                        until: 11,
                        .departure
                    )
                ),
                TripSample(
                    name: "tight",
                    now: trip(
                        7.2,
                        .walk,
                        foot,
                        walk,
                        "250 m",
                        platform,
                        sign: "2",
                        s3,
                        warning: TripNow.afterColon(String(localized: "Hurry: less than 1 min to spare")),
                        level: .tight,
                        until: 11,
                        .departure,
                        haste: .tight
                    )
                ),
                TripSample(
                    name: "wait",
                    now: trip(
                        9.3,
                        .ride,
                        "tram.fill",
                        on,
                        nil,
                        platform,
                        sign: "2",
                        s3,
                        to("Belp"),
                        until: 14,
                        .departure,
                        late: 3
                    )
                ),
                TripSample(name: "ride", now: ride),
                TripSample(
                    name: "soon",
                    now: trip(
                        120,
                        .getOff,
                        exit,
                        off,
                        next,
                        hb,
                        s15,
                        "\(pl("11 → 41/42")) · \(changes) · \(level)",
                        isThen: true,
                        until: 124,
                        .arrival
                    )
                ),
                TripSample(
                    name: "now",
                    now: trip(
                        123.2,
                        .getOff,
                        exit,
                        String(localized: "Get off now"),
                        nil,
                        hb,
                        s15,
                        "\(pl("11 → 41/42")) · \(changes) · \(level)",
                        isThen: true,
                        until: 124,
                        .arrival,
                        isNow: true,
                        short: off
                    )
                ),
                TripSample(
                    name: "change",
                    now: trip(
                        126.6,
                        .walk,
                        foot,
                        change,
                        "\(level) · 240 m",
                        platform,
                        sign: "41/42",
                        s15,
                        to("Rapperswil"),
                        until: 140,
                        .departure
                    )
                ),
                TripSample(
                    name: "moved",
                    now: trip(
                        127.6,
                        .walk,
                        foot,
                        change,
                        "\(level) · 180 m",
                        platform,
                        sign: "43/44",
                        s15,
                        warning: String(localized: "Changed, was \("41/42")"),
                        until: 140,
                        .departure
                    )
                ),
                TripSample(
                    name: "last",
                    now: trip(
                        148.4,
                        .ride,
                        "tram.fill",
                        off,
                        String(localized: "\(4) stops"),
                        last,
                        s15,
                        String(localized: "Next stop \(via)"),
                        until: 165,
                        .arrival,
                        late: 3
                    )
                ),
                TripSample(
                    name: "long",
                    now: trip(
                        148.4,
                        .ride,
                        "bus.fill",
                        off,
                        String(localized: "\(4) stops"),
                        "Bern, Bümpliz Unterführung",
                        nil,
                        "350 m",
                        isThen: true,
                        until: 161,
                        .arrival
                    )
                ),
                TripSample(
                    name: "missed",
                    now: trip(
                        16,
                        .trouble,
                        wrong,
                        nil,
                        nil,
                        nil,
                        s3,
                        String(localized: "It left at \(leaves)"),
                        title: String(localized: "Missed \(s3.label)?")
                    )
                ),
                TripSample(
                    name: "cancelled",
                    now: trip(
                        5,
                        .trouble,
                        wrong,
                        nil,
                        nil,
                        nil,
                        s3,
                        "\(leaves) · \(here)",
                        title: String(localized: "\(s3.label) is cancelled")
                    )
                ),
                TripSample(
                    name: "notime",
                    now: trip(
                        83,
                        .trouble,
                        wrong,
                        nil,
                        nil,
                        nil,
                        s15,
                        String(localized: "It leaves at \(changes)"),
                        title: String(localized: "Not enough time to change at \(hb)")
                    )
                ),
                TripSample(name: "stale", now: ride, isStale: true),
                TripSample(
                    name: "ahead",
                    now: trip(
                        98.3,
                        .ride,
                        "tram.fill",
                        on,
                        nil,
                        platform,
                        sign: "41/42",
                        s15,
                        to("Rapperswil"),
                        until: 140,
                        .departure,
                        isAhead: true
                    )
                ),
                TripSample(
                    name: "arrived",
                    now: trip(161.5, .arrived, "flag.checkered", String(localized: "You have arrived"), nil, last)
                ),
            ]
        }

        /// Asks iOS for a real one, as it looks on the real Lock Screen (SantiagoUITests/LiveActivityLookTests).
        static func start(_ name: String) async {
            for a in Activity<TripActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            guard let s = all.first(where: { $0.name == name }) else { return }
            _ = try? Activity.request(
                attributes: TripActivityAttributes(words: .own(destination: last)),
                content: ActivityContent(state: s.now, staleDate: s.isStale ? .now + 4 : nil)
            )
        }
    }

    /// All of them on a warm wallpaper: outside-trip:0 the first five …
    struct TripWall: View {
        let page: Int
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let words = TripNowWords.own(destination: TripSample.last), isDark = scheme == .dark
            VStack(spacing: 8) {
                ForEach(TripSample.all.dropFirst(page * 5).prefix(5), id: \.name) { s in
                    TripLockCard(now: s.now, words: words, isStale: s.isStale)
                        .background(TripGround.color, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                }
            }
            .padding(.horizontal, 13.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinearGradient(
                colors: isDark ? [Color(hex: 0x3A3128), Color(hex: 0x16120E)] : [
                    Color(hex: 0xD6C6B3),
                    Color(hex: 0xDACAB7),
                    Color(hex: 0xD1C3B1)
                ],
                startPoint: .top,
                endPoint: .bottom
            ).ignoresSafeArea())
        }
    }
#endif
