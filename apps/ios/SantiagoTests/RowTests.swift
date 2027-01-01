import SwiftUI
import XCTest
@testable import Santiago

/// Rows and heads as wide and high as they are drawn. On a Mac text has one size, whatever is asked for: of very large letters these tests say something only on
/// an iPhone (docs/no-simulator.md).
@MainActor
final class RowTests: XCTestCase {
    private func size(_ v: some View, width: CGFloat = 2000, _ type: DynamicTypeSize = .large) -> CGSize {
        UIHostingController(rootView: v.environment(\.dynamicTypeSize, type)).sizeThatFits(in: CGSize(
            width: width,
            height: 2000
        ))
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

    /// What the journeys say is as wide as what the search says, one over the other.
    func testBothNoticesAreOfOneWidth() {
        let bar = { (isWide: Bool) in JourneyNoticeBar(text: "Gespeichert", isWide: isWide) {} }
        XCTAssertLessThan(size(bar(false), width: 343).width, 200)
        XCTAssertEqual(size(bar(true), width: 343).width, 343, accuracy: 1)
        XCTAssertEqual(size(bar(false), width: 343, .accessibility1).width, 343, accuracy: 1)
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
            XCTAssertLessThanOrEqual(size(row, width: 134).width, 135, sign) // (a Mac has whole points)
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
