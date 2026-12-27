import SwiftUI
import XCTest
@testable import Santiago

/// Rows and heads as wide and high as they are drawn, with the letters of the iPhone.
@MainActor
final class RowTests: XCTestCase {
    private func size(_ v: some View, width: CGFloat = 2000, _ type: DynamicTypeSize = .large) -> CGSize {
        UIHostingController(rootView: v.environment(\.dynamicTypeSize, type)).sizeThatFits(in: CGSize(width: width, height: 2000))
    }

    /// "Leave in 48 min" beside "Remind me" stays on one line, in every language, on the narrowest iPhone too: the platform stands under it, and the delay goes there where
    /// there is no room for it either.
    func testHowSoonItIsStaysOnOneLineBesideRemindMe() {
        let said: [(text: String, bells: [String])] = [("Leave in 48 min", ["Remind me", "Reminder set"]), ("Leave now", ["Remind me"]),
                                                                     ("Losgehen in 48 min", ["Erinnern", "Erinnerung gesetzt"]), ("Partir dans 48 min", ["Me rappeler", "Rappel activé"]),
                                                                     ("Parti tra 48 min", ["Ricordamelo", "Promemoria attivo"])]
        let stop = Town.stop(1, "a", "Bern", Town.at(0, 0), at: 1_800_000_000)
        var platform = QuayInfo(JourneyRide(legs: [Town.ride("S44", stop, stop, mode: .rail).ride]), arrival: false)
        (platform.label, platform.sectors) = ("13", "A–C")
        for s in said {
            for bell in s.bells {
                for late in [0, 3, 12] {
                    let row = FirstActionRow(action: .init(text: s.text, state: late > 0 ? .late : .plain, late: late, platform: platform), hasBell: true) {
                        Button(bell) {}.buttonStyle(.chip(on: false, haptic: nil)).fixedSize()
                    }
                    let room = size(row).height
                    XCTAssertGreaterThan(room, 40, "two lines")
                    // (late, with the reminder set, on the narrowest: the delay has a line of its own; two lines of words would be higher)
                    for width in [335.0, 353, 362] { XCTAssertLessThan(size(row, width: width).height, late > 0 ? 70 : room + 4, "\(s.text) +\(late) \(bell) \(width)") }
                }
            }
        }
        // (with the largest letters but those for accessibility the button goes under it, and no word breaks)
        let row = FirstActionRow(action: .init(text: "Losgehen in 48 min", state: .plain, late: 0, platform: platform), hasBell: true) { Button("Erinnerung gesetzt") {}.buttonStyle(.chip(on: true, haptic: nil)).fixedSize() }
        XCTAssertLessThan(size(row, width: 335, .xxxLarge).height, 125)
        // (without the button all of it is one line, as far as there is room)
        let alone = FirstActionRow(action: .init(text: "Leave in 5 min", state: .late, late: 3, platform: platform), hasBell: false) { EmptyView() }
        XCTAssertLessThan(size(alone, width: 335).height, 30)
    }

    /// The symbol before a row's words has room for itself as the letters grow; at the accessibility sizes the words have the row.
    func testARowsSymbolHasRoom() {
        for symbol in ["calendar", "figure.skiing.downhill", "figure.hiking", "tram.fill"] {
            for type in DynamicTypeSize.allCases {
                let image = Image(systemName: symbol).font(.title3), row = size(HStack(spacing: 0) { image.rowSymbol() }, type).width
                if type.isAccessibilitySize { XCTAssertEqual(row, 0) } else { XCTAssertGreaterThanOrEqual(row, size(image, type).width - 2, "\(symbol) \(type)") }
            }
        }
    }
}
