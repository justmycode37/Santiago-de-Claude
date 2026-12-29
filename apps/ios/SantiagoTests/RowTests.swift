import SwiftUI
import XCTest
@testable import Santiago

/// Rows and heads as wide and high as they are drawn, with the letters of the iPhone.
@MainActor
final class RowTests: XCTestCase {
    private func size(_ v: some View, width: CGFloat = 2000, _ type: DynamicTypeSize = .large) -> CGSize {
        UIHostingController(rootView: v.environment(\.dynamicTypeSize, type)).sizeThatFits(in: CGSize(
            width: width,
            height: 2000
        ))
    }

    /// "Leave in 48 min" beside "Remind me" stays on one line, in every language, on the narrowest iPhone too: the platform stands under it, and the delay goes there where
    /// there is no room for it either.
    func testHowSoonItIsStaysOnOneLineBesideRemindMe() {
        let said: [(text: String, bells: [String])] = [
            ("Leave in 48 min", ["Remind me", "Reminder set"]),
            ("Leave now", ["Remind me"]),
            ("Losgehen in 48 min", ["Erinnern", "Erinnerung gesetzt"]),
            ("Partir dans 48 min", ["Me rappeler", "Rappel activé"]),
            ("Parti tra 48 min", ["Ricordamelo", "Promemoria attivo"])
        ]
        let stop = Town.stop(1, "a", "Bern", Town.at(0, 0), at: 1_800_000_000)
        var platform = QuayInfo(JourneyRide(legs: [Town.ride("S44", stop, stop, mode: .rail).ride]), arrival: false)
        (platform.label, platform.sectors) = ("13", "A–C")
        for s in said {
            for bell in s.bells {
                for late in [0, 3, 12] {
                    let row = FirstActionRow(
                        action: .init(text: s.text, state: late > 0 ? .late : .plain, late: late, platform: platform),
                        hasBell: true
                    ) {
                        Button(bell) {}.buttonStyle(.chip(on: false, haptic: nil)).fixedSize()
                    }
                    let room = size(row).height
                    XCTAssertGreaterThan(room, 40, "two lines")
                    // (late, with the reminder set, on the narrowest: the delay has a line of its own; two lines of words would be higher)
                    for width in [335.0, 353, 362] { XCTAssertLessThan(
                        size(row, width: width).height,
                        late > 0 ? 70 : room + 4,
                        "\(s.text) +\(late) \(bell) \(width)"
                    ) }
                }
            }
        }
        // (with the largest letters but those for accessibility the button goes under it, and no word breaks)
        let row = FirstActionRow(
            action: .init(text: "Losgehen in 48 min", state: .plain, late: 0, platform: platform),
            hasBell: true
        ) { Button("Erinnerung gesetzt") {}.buttonStyle(.chip(on: true, haptic: nil)).fixedSize() }
        XCTAssertLessThan(size(row, width: 335, .xxxLarge).height, 125)
        // (without the button all of it is one line, as far as there is room)
        let alone = FirstActionRow(
            action: .init(text: "Leave in 5 min", state: .late, late: 3, platform: platform),
            hasBell: false
        ) { EmptyView() }
        XCTAssertLessThan(size(alone, width: 335).height, 30)
    }

    /// The symbol before a row's words has room for itself as the letters grow; at the accessibility sizes the words have the row.
    func testARowsSymbolHasRoom() {
        for symbol in ["calendar", "figure.skiing.downhill", "figure.hiking", "tram.fill"] {
            for type in DynamicTypeSize.allCases {
                let image = Image(systemName: symbol).font(.title3), row = size(
                    HStack(spacing: 0) { image.rowSymbol() },
                    type
                ).width
                if type.isAccessibilitySize { XCTAssertEqual(row, 0) } else { XCTAssertGreaterThanOrEqual(
                    row,
                    size(image, type).width - 2,
                    "\(symbol) \(type)"
                ) }
            }
        }
        for type in DynamicTypeSize.allCases {
            let found = size(HStack(spacing: 0) { SearchIconView(icon: SearchIcon(symbol: "tram.fill")) }, type).width
            if type.isAccessibilitySize { XCTAssertEqual(found, 0) } else { XCTAssertGreaterThanOrEqual(found, 30) }
        }
    }

    /// No row has a symbol column of its own, as wide as at the normal text size whatever the letters are: `rowSymbol()` is there for it.
    func testNoRowHasAFixedSymbolColumn() throws {
        // (the cards on Now, which have their symbol over the words with very large text)
        let allowed = [
            "NowPage.swift: Image(symbol: symbol).font(.system(size: 21)).frame(width: 30).accessibilityHidden(true)"
        ]
        let folder = RepoFiles.root.appendingPathComponent("apps/ios/Santiago"),
            files = try XCTUnwrap(FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: nil
            ))
        var found: [String] = [], read = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            read += 1
            for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
                where line.contains("Image(") && line
                .contains(#/Image\((systemName|symbol): .*\.frame\(width: [0-9]+\)\.accessibilityHidden\(true\)/#)
            {
                found.append("\(url.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertGreaterThan(read, 200)
        XCTAssertEqual(found.sorted(), allowed)
    }

    /// The filled button at a page's foot says all of its name with large text: on two lines where one is too short.
    func testTheMainButtonsNameIsNotCut() {
        for name in ["Das nächste Fahrzeug in Ihre Richtung verfolgen", "Anderen Weg suchen"] as [LocalizedStringKey] {
            let bar = { (title: LocalizedStringKey) in FootBar(title: title, stacks: true) { RoundGlassButton(
                "ellipsis",
                label: "More"
            ) {} } }
            for type in [DynamicTypeSize.xxxLarge, .accessibility2] {
                let one = size(bar("Los"), width: 375, type).height, all = size(bar(name), width: 375, type).height
                let free = size(Text(name).font(.body.weight(.semibold)), type).width * 0.6
                if free > 375 - 40 - 60 { XCTAssertGreaterThan(all, one + 10, "\(type)") }
                else { XCTAssertGreaterThanOrEqual(
                    all,
                    one
                ) }
            }
            // (beside others on a small iPhone it is not small print either)
            XCTAssertGreaterThan(
                size(bar(name), width: 220, .large).height,
                size(bar("Los"), width: 220, .large).height + 3
            )
        }
    }

    /// "Done" has room beside "…" with the largest letters too; a long name still has its own line over it.
    func testAShortMainButtonStaysBesideTheRoundOnes() {
        let bar = { (title: LocalizedStringKey) in FootBar(title: title, stacks: true) { RoundGlassButton(
            "ellipsis",
            label: "More"
        ) {} } }
        for type in [DynamicTypeSize.xxxLarge, .accessibility2] {
            let alone = size(FootBar(title: "Fertig") { EmptyView() }, width: 375, type).height
            XCTAssertEqual(size(bar("Fertig"), width: 375, type).height, alone, accuracy: 6, "\(type)")
            XCTAssertGreaterThan(
                size(bar("Das nächste Fahrzeug in Ihre Richtung verfolgen"), width: 375, type).height,
                alone + 40,
                "\(type)"
            )
        }
    }

    /// Round a name on three lines and more the ends of a capsule would run into the words.
    func testAButtonOfManyLinesIsNoCapsule() {
        for type in [DynamicTypeSize.large, .xxxLarge, .accessibility3, .accessibility5] {
            let line = size(Text(verbatim: "X").font(.body), type).height
            func isBlock(_ text: String) -> Bool {
                MainButton.isBlock(
                    height: size(Button {} label: { Text(verbatim: text) }.mainButton(), type).height,
                    line: line
                )
            }
            XCTAssertFalse(isBlock("A"), "\(type)")
            XCTAssertFalse(isBlock("A\nB"), "\(type)")
            XCTAssertTrue(isBlock("A\nB\nC"), "\(type)")
            XCTAssertTrue(isBlock("A\nB\nC\nD"), "\(type)")
        }
    }

    /// Its shape does not change its height: else it could go to and fro between the two for ever.
    func testAMainButtonIsAsHighInEitherShape() {
        for type in [DynamicTypeSize.large, .xxxLarge, .accessibility3, .accessibility5] {
            for text in ["A", "A\nB", "A\nB\nC"] {
                let height = { (shape: ButtonBorderShape) in
                    self.size(
                        Button {} label: { Text(verbatim: text) }.buttonStyle(.feltProminent).buttonBorderShape(shape)
                            .controlSize(.large),
                        type
                    ).height
                }
                XCTAssertEqual(
                    height(.capsule),
                    height(.roundedRectangle(radius: MainButton.radius)),
                    accuracy: 0.1,
                    "\(type) \(text)"
                )
            }
        }
    }

    /// As it is drawn: near its corner there is the button around three lines, and the ground around the end of a capsule.
    func testAButtonOfThreeLinesIsDrawnAsABlock() async throws {
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.overrideUserInterfaceStyle = .light
        window.isHidden = false
        defer { window.isHidden = true }
        /// How far the picture is from white there.
        func ink(_ x: CGFloat, _ y: CGFloat) -> Double {
            let format = UIGraphicsImageRendererFormat()
            (format.scale, format.preferredRange) = (1, .standard)
            let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in
                window.drawHierarchy(
                    in: window.bounds.offsetBy(dx: -x, dy: -y),
                    afterScreenUpdates: true
                )
            }
            guard let cg = image.cgImage else { return 0 }
            var p = [UInt8](repeating: 0, count: 4)
            CGContext(
                data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return 1 - Double(p[0]) / 255
        }
        for (text, isBlock) in [("A\nB\nC\nD", true), ("A\nB", false)] {
            let button = Button {} label: { Text(verbatim: text).frame(width: 220) }.mainButton()
                .environment(\.dynamicTypeSize, .accessibility3)
            let wide = size(button)
            window.rootViewController = UIHostingController(rootView: ZStack(alignment: .topLeading) {
                Color.white
                button.fixedSize().offset(x: 40, y: 200)
            }.ignoresSafeArea())
            // (13 pt from either side: within a corner of 28, outside of the end of a capsule so high)
            let isIn = isBlock ? 13.0 : 7
            await eventually("\(text): drawn, with the right corner") {
                ink(40 + wide.width / 2, 212) > 0.4 && (ink(40 + isIn, 200 + isIn) > 0.4) == isBlock
            }
        }
    }

    /// What the journeys say is as wide as what the search says, one over the other.
    func testBothNoticesAreOfOneWidth() {
        let bar = { (isWide: Bool) in JourneyNoticeBar(text: "Gespeichert", isWide: isWide) {} }
        XCTAssertLessThan(size(bar(false), width: 343).width, 200)
        XCTAssertEqual(size(bar(true), width: 343).width, 343, accuracy: 1)
        XCTAssertEqual(size(bar(false), width: 343, .accessibility1).width, 343, accuracy: 1)
    }

    /// Two notices at once stay on a small iPhone's screen with the largest letters, and keep them where they have room.
    func testTwoNoticesStayOnTheScreen() {
        let text = "Diese Verbindung ist vorbei und kann nicht mehr gespeichert werden."
        let both = VStack(spacing: 8) { ForEach(0 ..< 2, id: \.self) { _ in JourneyNoticeBar(text: text) {} } }
        func height(_ v: some View, _ type: DynamicTypeSize, in room: CGFloat) -> CGFloat {
            UIHostingController(rootView: v.environment(\.dynamicTypeSize, type))
                .sizeThatFits(in: CGSize(width: 343, height: room)).height
        }
        let whole = height(both, .accessibility5, in: 2000)
        XCTAssertGreaterThan(whole, 500)
        XCTAssertLessThanOrEqual(height(RoomyNotices { both }, .accessibility5, in: 500), 500)
        XCTAssertEqual(height(RoomyNotices { both }, .accessibility5, in: 2000), whole, accuracy: 1)
    }

    /// The arrow in a saved journey's title never has a line to itself.
    func testTheArrowOfATitleIsNotAlone() {
        func plain(_ names: [String], _ width: CGFloat) -> CGFloat {
            size(Text(verbatim: "\(names[0]) →\u{A0}\(names[1])").font(.headline).lineLimit(4), width: width, .xxxLarge)
                .height
        }
        func title(_ names: [String], _ width: CGFloat) -> CGFloat {
            size(TwoEnds(names: names).font(.headline), width: width, .xxxLarge).height
        }
        let line = size(Text(verbatim: "Bern").font(.headline), .xxxLarge).height
        // (as wide as the longer name alone: the arrow has no room before it)
        for names in [["Bern", "Herzogenbuchsee"], ["Thun", "Oberdiessbach"]] {
            let width = size(Text(verbatim: names[1]).font(.headline), .xxxLarge).width.rounded(.up) + 4
            XCTAssertGreaterThan(plain(names, width), line * 2.5, "alone on the second of three")
            XCTAssertLessThan(title(names, width), line * 2.5, "\(names)")
        }
        // (where the second name has room beside it all stays as it is)
        XCTAssertEqual(title(["Bern", "Zürich HB"], 150), plain(["Bern", "Zürich HB"], 150), accuracy: 1)
        // (both too long for it: smaller letters)
        let long = ["Niederweningen", "Oberdiessbach"],
            width = size(Text(verbatim: long[0]).font(.headline), .xxxLarge).width.rounded(.up) + 4
        XCTAssertLessThan(title(long, width), line * 2.1)
    }

    /// In the small widget a long destination is not much smaller than its line: with large letters the line gives way first.
    func testADestinationIsAsLargeAsItsLine() throws {
        let badge = try XCTUnwrap(BoardShown.sample(now: .now, words: .own).first).badge(.own)
        func height(_ to: String, _ type: DynamicTypeSize) -> CGFloat {
            size(BoardGoes(badge: badge, to: to), width: 134, type).height
        }
        for type in [DynamicTypeSize.large, .xxxLarge, .accessibility1] {
            XCTAssertEqual(height("Zug", type), size(TripBadge(badge: badge), type).height, accuracy: 1, "\(type)")
        }
        XCTAssertEqual(height("Rapperswil", .large), size(TripBadge(badge: badge)).height, accuracy: 1)
        let small = size(TripBadge(badge: badge, isCompact: true), .xxxLarge)
        XCTAssertEqual(height("Rapperswil", .xxxLarge), small.height, accuracy: 1)
        let name = size(FittedLine(text: "Rapperswil", size: 16, isTall: true), width: 134 - 5 - small.width, .xxxLarge)
        XCTAssertGreaterThan(name.height, (small.height - 2) * 0.85)
        // (a short one is as large as it can be, not only as small as it may be)
        func picture(_ v: some View) -> Data? {
            ImageRenderer(content: v.frame(width: 134, alignment: .leading).environment(\.dynamicTypeSize, .xxxLarge))
                .uiImage?.pngData()
        }
        let short = try XCTUnwrap(picture(BoardGoes(badge: badge, to: "Zug")))
        XCTAssertEqual(short, picture(HStack(spacing: 7) {
            TripBadge(badge: badge)
            FittedLine(text: "Zug", size: 16, isTall: true).foregroundStyle(EnvironmentValues().tripInk.ink)
        }))
    }

    /// An empty search field asks in one word where the whole question would be cut.
    func testWhatASearchFieldAsksIsNeverCut() throws {
        let whole: LocalizedStringKey = "Stop, place or address"
        let long = size(Text(whole)).width, short = size(Text("Search")).width
        XCTAssertGreaterThan(long, short + 40)
        XCTAssertEqual(size(FieldPrompt(whole), width: long + 2).width, long, accuracy: 1)
        XCTAssertEqual(size(FieldPrompt(whole), width: long - 10).width, short, accuracy: 1)
    }

    /// The labels over a hike's figures are all of one size, as small as the longest of them has to be, and none is cut.
    func testTheLabelsOfFiguresAreOfOneSize() {
        XCTAssertEqual(OutdoorFacts.labels(longest: 60, all: 362, least: 74), 1, "all have room")
        let share = OutdoorFacts.labels(longest: 92, all: 362, least: 74)
        XCTAssertLessThan(share, 1)
        XCTAssertLessThanOrEqual(92 * share, (362 - 3 * 12) / 4)
        for longest in stride(from: 40.0, through: 220, by: 6) as StrideThrough<CGFloat> {
            for all in [303.0, 362, 400] as [CGFloat] {
                let least = max(74, longest * OutdoorFacts.smallestLabel),
                    columns = ((all + 12) / (least + 12)).rounded(.down)
                XCTAssertLessThanOrEqual(
                    longest * OutdoorFacts.labels(longest: longest, all: all, least: least),
                    (all + 12) / columns - 12 + 0.01,
                    "\(longest) in \(all)"
                )
            }
        }
    }

    /// The same with real letters, which are further apart the smaller they are: each has room in its column, at the least size it may take.
    func testNoLabelOfTheFiguresIsCut() {
        let labels = [
            "Distance",
            "Temps de marche",
            "Tempo di marcia",
            "Gehzeit",
            "Höchster Punkt",
            "Dislivello",
            "Montée"
        ]
        for type in [DynamicTypeSize.small, .large, .xLarge, .xxxLarge] {
            for text in labels {
                for all in [303.0, 335, 362, 400] as [CGFloat] {
                    let longest = size(Text(verbatim: text).font(.caption), type).width,
                        least = max(74, longest * OutdoorFacts.smallestLabel),
                        columns = ((all + 12) / (least + 12)).rounded(.down),
                        share = OutdoorFacts.labels(longest: longest, all: all, least: least)
                    let drawn = size(
                        Text(verbatim: text).font(Font.caption.scaled(by: share * OutdoorFacts.labelGives)),
                        type
                    ).width
                    XCTAssertLessThanOrEqual(drawn, (all + 12) / columns - 12, "\(text), \(type), \(all)")
                }
            }
        }
    }

    /// Lines on two rows: the delay stands under them, not between the arrow and the line after it.
    func testTheDelayStandsUnderLinesOnTwoRows() {
        let text = "Bus 107 → Bus 108", alone = size(Text(verbatim: text)).width, delay = size(DelayText(minutes: 3))
        XCTAssertGreaterThan(size(RiddenLines(text: text, late: 3)).width, alone + delay.width, "one row has room")
        for width in [alone + 8, alone - 8] {
            let lines = size(PartsText(text).fixedSize(horizontal: false, vertical: true), width: width).height
            let all = size(RiddenLines(text: text, late: 3), width: width).height
            XCTAssertEqual(all, lines + 3 + delay.height, accuracy: 1, "\(width)")
        }
    }

    /// The ground of a platform's sign is never narrower than what stands on it, and beside the minutes a long one gets smaller until both have room in the small widget.
    func testALongPlatformIsNotCutInAWidget() {
        for sign in ["2", "5E-H", "41/42", "12A-C"] {
            let plate = TripSign(sign: sign, size: 18), whole = size(plate).width
            XCTAssertEqual(size(plate, width: 20).width, whole, accuracy: 0.5, sign)
            let row = ClockAndSign(sign: sign) {
                Text(verbatim: "24 min").font(.system(size: 28)).lineLimit(1).minimumScaleFactor(0.75)
            }
            XCTAssertLessThanOrEqual(size(row, width: 134).width, 134.5, sign)
        }
        // (a usual one keeps its size, and the clock gives way: they are as high together as the sign alone)
        for sign in ["7", "12"] {
            let row = ClockAndSign(sign: sign) { Color.clear.frame(minWidth: 40, idealWidth: 120).frame(height: 1) }
            XCTAssertEqual(size(row, width: 110).height, size(TripSign(sign: sign, size: 24)).height, accuracy: 0.5)
        }
    }

    /// The hints in a widget without times are read to their end in the small one, with the largest letters it takes.
    func testAHintInASmallWidgetIsReadToItsEnd() {
        for text in ["Öffnen Sie in Santiago die Abfahrten einer Haltestelle. Dann stehen sie hier.",
                     "Speichern Sie in Santiago eine Verbindung. Dann steht sie hier."]
        {
            for letters in [15.0, 17, 21, 25] {
                let hint = Text(verbatim: text).font(.system(size: letters * WidgetSays.least(letters)))
                XCTAssertLessThan(size(hint, width: 122).height, 86, "\(letters) \(text)")
            }
        }
    }

    /// What is chosen is read in full with very large text, under the title.
    func testAChoiceIsReadInFull() {
        let row = { (chosen: String) in
            ChoicePicker(selection: .constant(0), chosen: Text(verbatim: chosen)) { Text(verbatim: chosen).tag(0)
            } title: { Text(verbatim: "Abo") }
        }
        let short = size(row("GA"), width: 300, .accessibility5).height
        XCTAssertGreaterThan(
            size(row("Halbtax-Abonnement für Jugendliche"), width: 300, .accessibility5).height,
            short + 50
        )
        XCTAssertGreaterThanOrEqual(
            short,
            size(Text(verbatim: "Abo"), .accessibility5).height + size(Text(verbatim: "GA"), .accessibility5).height,
            "under the title"
        )
    }

    /// With very large text where a ride goes to has the card's width: no name of one word in pieces beside the badge.
    func testWhereARideGoesHasTheWholeWidth() {
        let line = Town.ride(
            "IC 8",
            Town.stop(1, "a", "Bern", Town.at(0, 0), at: 1_800_000_000),
            Town.stop(2, "b", "Thun", Town.at(0, 0), at: 1_800_000_900),
            mode: .rail
        ).ride.line
        let word = size(Text(verbatim: "Romanshorn").font(.body.weight(.medium)), .accessibility5)
        let one = size(
            LineTo(line: ShownLine(line, to: "Bern"), headsign: "Bern"),
            width: word.width + 10,
            .accessibility5
        ).height
        XCTAssertEqual(
            size(LineTo(line: ShownLine(line, to: "Romanshorn"), headsign: "Romanshorn"), width: word.width + 10,
                 .accessibility5).height,
            one,
            accuracy: 1
        )
    }

    /// A text that has to be there whole is drawn as wide as it was measured, not beyond its card.
    func testAWholeTextStaysInItsWidth() throws {
        let text = "Votre position permet d’afficher les arrêts proches et d’y faire commencer les trajets. Vous pouvez aussi saisir un départ vous-même."
        for width in stride(from: 200, through: 300, by: 10) as StrideThrough<CGFloat> {
            let words = Text(verbatim: text).font(.system(size: 15)).foregroundStyle(.black).wholeText()
            let picture =
                try XCTUnwrap(ImageRenderer(content: words.frame(width: width, alignment: .leading).padding(40)
                            .background(.white)).cgImage)
            XCTAssertEqual(CGFloat(picture.width), width + 80, accuracy: 1)
            XCTAssertFalse(try hasInk(picture, from: Int(width) + 42), "\(width)")
            XCTAssertTrue(try hasInk(picture, from: Int(width) - 20), "\(width)")
        }
    }

    private func hasInk(_ picture: CGImage, from x: Int) throws -> Bool {
        let w = picture.width, h = picture.height
        var grey = [UInt8](repeating: 255, count: w * h)
        let drawn = grey.withUnsafeMutableBytes { b in
            CGContext(
                data: b.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )?
                .draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h)) != nil
        }
        XCTAssertTrue(drawn)
        return (0 ..< h).contains { y in (x ..< w).contains { grey[y * w + $0] < 200 } }
    }
}
