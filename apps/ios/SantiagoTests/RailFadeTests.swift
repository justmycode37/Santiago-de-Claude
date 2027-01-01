import SwiftUI
import XCTest
@testable import Santiago

/// The strip beside the steps of a journey (Journey/Views/TimelineRail.swift): as it is drawn. How strong it is where: RailStrengthTests.
final class RailFadeTests: XCTestCase {
    private let aside = RailFade.aside

    private struct Pixel {
        /// 0 to 1; the colours as they are, not times `a`.
        var r, g, b, a: Double
        var isWhite: Bool { a > 0.98 && min(r, g, b) > 0.98 }
    }
    /// The strip's middle from top to bottom, `scale` pixels to a point; or the same `x` points beside it.
    private func column(_ rows: some View, x: Double = 0, scale: Double = 3) throws -> [Pixel] {
        let r = ImageRenderer(content: VStack(spacing: 0) { rows }.frame(width: 200)
            .environment(\.dynamicTypeSize, .large).environment(\.displayScale, scale).environment(
                \.colorScheme,
                .light
            ))
        r.scale = scale
        let image = try XCTUnwrap(r.cgImage), w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let c = try XCTUnwrap(CGContext(
            data: &bytes,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let at = Int((54 + Rail.middle + x) * scale)
        return (0 ..< h).map { y in
            let p = (0 ..< 4).map { Double(bytes[(y * w + at) * 4 + $0]) / 255 }, a = max(p[3], 1 / 255)
            return Pixel(r: p[0] / a, g: p[1] / a, b: p[2] / a, a: p[3])
        }
    }
    private func row(
        _ height: Double,
        ring: RailRing? = nil,
        above: Rail? = .line(.red),
        below: Rail? = .line(.red),
        padding: Double = 0,
        first: Bool = false,
        last: Bool = false,
        _ fade: RailFade
    ) -> some View {
        RailRow(above: above, below: below, padding: padding, ring: ring, isFirst: first,
                isLast: last) {} mark: {} content: { Color.clear.frame(height: height) }.environment(
            \.railFade,
            fade
        )
    }

    /// What was seen: thin bright lines where two weak rows met, and a hard edge at the step looked at. (30.2 pt are whole pixels on no screen.)
    func testAWeakStripHasNoLinesAcrossAndNoHardEdge() throws {
        let away = RailFade(own: aside, above: aside, below: 1), here = RailFade(own: 1, above: aside, below: aside)
        for scale in [2.0, 3] {
            let c = try column(
                Group { row(50, away); row(30.2, away); row(41.3, away); row(60, last: true, away); row(
                    40,
                    first: true,
                    last: true,
                    here
                ) },
                scale: scale
            ).map(\.a)
            let weak = c.dropLast(Int((40 + RailFade.length) * scale) + 2)
            XCTAssertGreaterThan(Double(weak.count), 140 * scale)
            XCTAssertEqual(weak.min()!, aside, accuracy: 0.02, "\(scale)x")
            XCTAssertEqual(weak.max()!, aside, accuracy: 0.02, "\(scale)x")
            XCTAssertTrue(c.suffix(Int(40 * scale)).allSatisfy { $0 > 0.99 }, "in full, without a gap")
            XCTAssertLessThan(zip(c, c.dropFirst()).map { abs($0 - $1) }.max()!, 0.03, "\(scale)x")
        }
        // Two lines beside each other, and the one that swings over the end of the other.
        let fade = RailFade(own: aside, above: aside, below: aside), swing = Rail.swing(from: .orange, to: .red),
            lanes = Rail.lanes(
                from: .orange,
                to: .red
            )
        for x in [0, Rail.second - Rail.middle] {
            let c = try column(
                Group { row(40, above: lanes, below: lanes, fade); row(
                    30,
                    above: swing,
                    below: swing,
                    last: true,
                    fade
                ); row(30, first: true, fade) },
                x: x
            ).map(\.a)
            XCTAssertLessThan(c.max()!, aside + 0.02)
        }
        // An add-on's part has two rows, the trip's own end and the way: the strip fades at the journey only, not between the two.
        let part = TripPart(
            id: "ski",
            symbol: "",
            title: "Ski",
            detail: "",
            place: (Date(timeIntervalSince1970: 1_798_000_000), "Furi")
        ) {}, soft = Int(RailFade.length * 3) + 1
        let start = try column(TripPartRows(part: part, side: .start).environment(
            \.railFade,
            RailFade(own: aside, above: aside, below: 1)
        )).map(\.a)
        XCTAssertGreaterThan(start.last!, 0.97)
        XCTAssertLessThan(start.dropLast(soft).max()!, aside + 0.02)
        let end = try column(TripPartRows(part: part, side: .end).environment(
            \.railFade,
            RailFade(own: aside, above: 1, below: aside)
        )).map(\.a)
        XCTAssertGreaterThan(end.first!, 0.97)
        XCTAssertLessThan(end.dropFirst(soft).max()!, aside + 0.02)
    }

    /// White in the ring where it is looked at, open where not, the same over and under its middle.
    func testTheStripEndsAtARing() throws {
        let inside = (14 * 3 + 1) ..< (26 * 3 - 1)
        for (above, below) in [(Rail.line(.red), nil), (.line(.red), .line(.red)), (
            .line(.gray),
            .line(.red)
        )] as [(Rail?, Rail?)] {
            let full = try column(row(40, ring: .stop(.red), above: above, below: below, padding: 9, RailFade()))
            XCTAssertTrue(full[inside].allSatisfy(\.isWhite))
            let weak = try column(row(
                40,
                ring: .stop(.red),
                above: above,
                below: below,
                padding: 9,
                RailFade(own: aside, above: aside, below: aside)
            ))
            XCTAssertLessThan(weak[inside].map(\.a).max()!, 0.02)
        }
        // The next stop on a vehicle's page: an open ring in full on a strip that is grey over it and red under it. Neither is seen in it or under its line.
        let c = try column(row(
            40,
            ring: RailRing(edge: .black, width: 3),
            above: .line(.gray),
            below: .line(.red),
            padding: 9,
            RailFade()
        ))
        XCTAssertLessThan(c[(14 * 3 + 1) ..< (26 * 3 - 1)].map(\.a).max()!, 0.02)
        for line in [(11 * 3 + 1) ..< (14 * 3 - 1), (26 * 3 + 1) ..< (29 * 3 - 1)] {
            for p in c[line] {
                XCTAssertGreaterThan(p.a, 0.98)
                XCTAssertLessThan(max(p.r, p.g, p.b), 0.02, "black, nothing of the strip")
            }
        }
        XCTAssertGreaterThan(c.last!.r, 0.8)
        XCTAssertLessThan(c.last!.b, 0.5, "the strip goes on under it")
        // From the strip into the ring's line: no gap, nothing twice. (The mark's middle is 20 pt down: 9, and half a line of 22; the ring goes 9 pt from there.)
        for own in [1, aside] {
            for x in [0.0, 4] { // (beside the middle the ring's edge goes through the pixels)
                let c = try column(
                    row(40, ring: .stop(.red), below: nil, padding: 9, RailFade(own: own, above: own, below: own)),
                    x: x
                ).map(\.a)
                for (n, v) in c[0 ..< (14 * 3 - 1)].enumerated() { XCTAssertEqual(
                    v,
                    own,
                    accuracy: 0.03,
                    "pixel \(n) at \(x)"
                ) }
                XCTAssertEqual(c.last!, 0)
            }
        }
    }

    /// The strip is set aside, the words are not: "Walking directions" in petrol was half as strong and hard to read, while iOS drew the black ones in full.
    func testWhatCanBeReadStaysInFull() throws {
        let away = RailFade(own: aside, above: aside, below: aside)
        let rows = RailRow(above: .line(.red), below: .line(.red), padding: 0) {
            Color.black.frame(width: 50, height: 40)
        } mark: {} content: { Color.black.frame(height: 40) }.environment(
            \.railFade,
            away
        )
        for (x, strength) in [(30 - 54 - Rail.middle, 1), (0, aside), (Rail.width - Rail.middle + 20, 1)] {
            for p in try column(rows, x: x) { XCTAssertEqual(p.a, strength, accuracy: 0.02, "at \(x)") }
        }
    }
}
