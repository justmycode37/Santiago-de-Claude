// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

nonisolated final class FormatTests: XCTestCase {
    func testSwissTimeHandlesCETAndCEST() {
        // 2026-01-15 12:30:00 UTC -> 13:30 CET (UTC+1)
        let winter = Date(timeIntervalSince1970: 1_768_480_200)
        XCTAssertEqual(SwissTime.clock(winter), "13:30")
        XCTAssertEqual(SwissTime.day(winter), "15.01.2026")

        // 2026-07-15 12:30:00 UTC -> 14:30 CEST (UTC+2)
        let summer = Date(timeIntervalSince1970: 1_784_118_600)
        XCTAssertEqual(SwissTime.clock(summer), "14:30")
        XCTAssertEqual(SwissTime.day(summer), "15.07.2026")

        XCTAssertEqual(SwissTime.clock(UInt32(0)), "")
    }

    func testDurationAndDistanceFormatting() {
        XCTAssertEqual(TransitFormat.duration(seconds: 0), "< 1 min")
        XCTAssertEqual(TransitFormat.duration(seconds: 45), "< 1 min")
        XCTAssertEqual(TransitFormat.duration(seconds: 300), "5 min")
        XCTAssertEqual(TransitFormat.duration(seconds: 3600), "1 h")
        XCTAssertEqual(TransitFormat.duration(seconds: 5100), "1 h 25 min")

        XCTAssertEqual(TransitFormat.distance(meters: 85), "85 m")
        XCTAssertEqual(TransitFormat.distance(meters: 999), "999 m")
        XCTAssertEqual(TransitFormat.distance(meters: 1450), "1.5 km")
        XCTAssertEqual(TransitFormat.distance(meters: 12_400), "12 km")
    }

    func testDelayAndCountdownFormatting() {
        XCTAssertNil(TransitFormat.delay(seconds: nil))
        XCTAssertNil(TransitFormat.delay(seconds: 20))
        XCTAssertEqual(TransitFormat.delay(seconds: 180), "+3'")
        XCTAssertEqual(TransitFormat.delay(seconds: -60), "-1'")

        let i18n = I18n(language: .en)
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        XCTAssertEqual(TransitFormat.countdown(departure: 1_767_000_000, now: now, i18n: i18n), "leaving now")
        XCTAssertEqual(TransitFormat.countdown(departure: 1_767_000_300, now: now, i18n: i18n), "in 5 min")
        XCTAssertEqual(TransitFormat.countdown(departure: 1_766_999_880, now: now, i18n: i18n), "left 2 min ago")
    }

    func testPlatformFormatting() {
        let i18n = I18n(
            language: .de,
            catalogs: [.de: ["Platform": "Gleis", "Pier": "Steg", "Bay": "Kante", "Stop": "Halt"]]
        )
        let track = QuayInfo(label: "7", sectors: "A–C", noun: .track)
        XCTAssertEqual(TransitFormat.platform(track, i18n: i18n), "Gleis 7 A–C")

        let pier = QuayInfo(label: "2", noun: .pier)
        XCTAssertEqual(TransitFormat.platform(pier, i18n: i18n), "Steg 2")

        let empty = QuayInfo(label: "", noun: .track)
        XCTAssertNil(TransitFormat.platform(empty, i18n: i18n))
    }

    func testPolylineEncodeAndDecodePrecision5And7() {
        let points = [
            GeoPoint(lat: 46.94881, lon: 7.43912),
            GeoPoint(lat: 47.05017, lon: 8.30931),
            GeoPoint(lat: 47.37786, lon: 8.54019),
        ]

        for precision in [PolylineCodec.hopPrecision, PolylineCodec.standardPrecision] {
            let encoded = PolylineCodec.encode(points, precision: precision)
            XCTAssertFalse(encoded.isEmpty)
            let decoded = PolylineCodec.decode(encoded, precision: precision)
            XCTAssertEqual(decoded.count, points.count)
            let tolerance = precision == 5 ? 1e-4 : 1e-6
            for (expected, actual) in zip(points, decoded) {
                XCTAssertEqual(actual.lat, expected.lat, accuracy: tolerance)
                XCTAssertEqual(actual.lon, expected.lon, accuracy: tolerance)
            }
        }
    }

    func testPolylineDecodeHandlesMalformedAndOverflowSafely() {
        XCTAssertTrue(PolylineCodec.decode("").isEmpty)
        XCTAssertTrue(PolylineCodec.decode("!!!").isEmpty)
        XCTAssertTrue(PolylineCodec.decode(String(repeating: "~", count: 40)).isEmpty)
    }

    func testLineColorsSupportsSimpleExplicitTextHeadsignAndWildcard() {
        let json = """
        {
          "schweizerische bundesbahnen sbb": {
            "IC8": "1A8FCE",
            "S7": "FCBF10 000000",
            "S1": "00AB4E@Baar;Luzern;Zug|87C87A@Basel SBB;Frick"
          },
          "postauto ag": {
            "*": "FFCC00"
          }
        }
        """
        let colors = LineColors(jsonData: Data(json.utf8))
        XCTAssertEqual(colors.operatorCount, 2)

        let ic8 = colors.resolve(operatorName: "Schweizerische Bundesbahnen SBB", lineName: "IC 8", mode: .rail)
        XCTAssertEqual(ic8.backgroundRGB, 0x1A8FCE)
        XCTAssertEqual(ic8.textRGB, 0xFFFFFF)

        let s7 = colors.resolve(operatorName: "Schweizerische Bundesbahnen SBB", lineName: "S7", mode: .rail)
        XCTAssertEqual(s7.backgroundRGB, 0xFCBF10)
        XCTAssertEqual(s7.textRGB, 0x000000)

        let s1Basel = colors.resolve(
            operatorName: "Schweizerische Bundesbahnen SBB",
            lineName: "S1",
            headsign: "Basel SBB",
            mode: .rail
        )
        XCTAssertEqual(s1Basel.backgroundRGB, 0x87C87A)

        let s1Zug = colors.resolve(
            operatorName: "Schweizerische Bundesbahnen SBB",
            lineName: "S1",
            headsign: "Zug",
            mode: .rail
        )
        XCTAssertEqual(s1Zug.backgroundRGB, 0x00AB4E)

        let postAuto = colors.resolve(operatorName: "PostAuto AG", lineName: "123", mode: .bus)
        XCTAssertEqual(postAuto.backgroundRGB, 0xFFCC00)
        XCTAssertEqual(postAuto.textRGB, 0x111111)

        let fallback = colors.resolve(operatorName: "Unknown Operator", lineName: "X1", mode: .tram)
        XCTAssertEqual(fallback.backgroundRGB, TransitMode.tram.fallbackColorRGB)
    }
}
