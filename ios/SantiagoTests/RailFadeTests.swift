import SwiftUI
import XCTest
@testable import Santiago

/// The strip beside the steps of a journey (Journey/Views/TimelineRail.swift): how strong it is where.
final class RailFadeTests: XCTestCase {
    private let aside = RailFade.aside

    func testTheTwoSidesOfAnEdgeAreOfOneStrength() {
        for own in [1, aside, 0.8] {
            for next in [1, aside, 0.6] { // (also on the way from one to the other)
                let over = RailStrength(RailFade(own: own, above: aside, below: next), isFirst: false, isLast: true)
                let under = RailStrength(RailFade(own: next, above: own, below: aside), isFirst: true, isLast: false)
                XCTAssertEqual(over.at(60, height: 60, over: 60, under: 60), under.at(0, height: 80, over: 80, under: 80), accuracy: 1e-9)
            }
        }
    }

    func testItFadesWithinTheStepAsideOnly() {
        let looked = RailStrength(RailFade(own: 1, above: aside, below: aside), isFirst: true, isLast: true)
        XCTAssertTrue(looked.isFull)
        XCTAssertEqual(looked.at(0, height: 60, over: 60, under: 60), 1)
        let a = RailStrength(RailFade(own: aside, above: 1, below: aside), isFirst: true, isLast: true)
        let down = stride(from: 0.0, through: 100, by: 1).map { a.at($0, height: 100, over: 100, under: 100) }
        XCTAssertEqual(down.first!, 1)
        XCTAssertEqual(down[Int(RailFade.length)], aside, accuracy: 1e-9)
        XCTAssertEqual(down.last!, aside)
        XCTAssertTrue(zip(down, down.dropFirst()).allSatisfy { $0 >= $1 && $0 - $1 < 0.03 }, "softly")
        // the rows between, and one that is all there is of a step between two looked at
        XCTAssertEqual(RailStrength(RailFade(own: aside, above: 1, below: 1), isFirst: false, isLast: false), RailStrength(own: aside, top: aside, bottom: aside))
        let short = RailStrength(own: aside, top: 1, bottom: 1)
        XCTAssertTrue(stride(from: 0.0, through: 20, by: 1).allSatisfy { (aside...1).contains(short.at($0, height: 20, over: 20, under: 20)) })
    }

    func testARingIsOfOneStrength() {
        let s = RailStrength(own: aside, top: 1, bottom: aside)
        XCTAssertEqual(s.at(12, height: 60, over: 12, under: 20), aside, accuracy: 1e-9)
        let stops = s.stops(height: 60, over: 12, under: 20)
        XCTAssertEqual([stops.first?.y, stops.last?.y], [0, 60])
        XCTAssertTrue(zip(stops, stops.dropFirst()).allSatisfy { $0.y <= $1.y })
    }

    // MARK: As it is drawn

    /// The strip's middle from top to bottom, how much it covers (0 to 1), three to a point; and the same `x` points beside it.
    private func column(_ rows: some View, x: Double = 0) throws -> [Double] {
        let r = ImageRenderer(content: VStack(spacing: 0) { rows }.frame(width: 200).environment(\.dynamicTypeSize, .large))
        r.scale = 3
        let image = try XCTUnwrap(r.cgImage), w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let c = try XCTUnwrap(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let at = Int((54 + Rail.middle + x) * 3)
        return (0..<h).map { Double(bytes[($0 * w + at) * 4 + 3]) / 255 }
    }
    private func row(_ height: Double, ring: RailRing? = nil, above: Rail? = .line(.red), below: Rail? = .line(.red), first: Bool = false, last: Bool = false, _ fade: RailFade) -> some View {
        RailRow(above: above, below: below, padding: 0, ring: ring, isFirst: first, isLast: last) {} mark: {} content: { Color.clear.frame(height: height) }.environment(\.railFade, fade)
    }

    /// What was seen: thin bright lines where two weak rows met, and a hard edge at the step looked at.
    func testAWeakStripHasNoLinesAcrossAndNoHardEdge() throws {
        let away = RailFade(own: aside, above: aside, below: 1), here = RailFade(own: 1, above: aside, below: aside)
        let c = try column(Group { row(50, away); row(30.0 + 1.0 / 3, away); row(60, last: true, away); row(40, first: true, last: true, here) })
        let weak = c.prefix(Int((140 - RailFade.length) * 3) - 2)
        XCTAssertEqual(weak.min()!, aside, accuracy: 0.02)
        XCTAssertEqual(weak.max()!, aside, accuracy: 0.02)
        XCTAssertTrue(c.suffix(120).allSatisfy { $0 > 0.99 }, "in full, without a gap")
        XCTAssertLessThan(zip(c, c.dropFirst()).map { abs($0 - $1) }.max()!, 0.03)
    }

    /// Nothing of the strip under a ring: what is in it is the same over and under its middle, and its line is as strong as the strip.
    func testNothingLiesUnderARing() throws {
        for own in [1, aside] {
            let fade = RailFade(own: own, above: own, below: own), ring = RailRing.stop(.red)
            let c = try column(row(40, ring: ring, below: nil, fade)), at = 11 * 3 // (the mark's middle, of a line of 22 pt)
            let inside = c[(at - 15)...(at + 14)]
            XCTAssertEqual(inside.min()!, inside.max()!, accuracy: 0.02)
            XCTAssertEqual(inside.first!, own == 1 ? 1 : 0, accuracy: 0.02, "white where it is looked at, open where not")
            // from the strip into the ring's line: no gap, nothing twice
            for v in c[6...(at - 20)] { XCTAssertEqual(v, own, accuracy: 0.03) }
            XCTAssertEqual(c.last!, 0)
        }
    }

    /// Two lines beside each other, and the one that swings over the end of the other.
    func testTheLanesAreWeakAsOne() throws {
        let fade = RailFade(own: aside, above: aside, below: aside), swing = Rail.swing(from: .orange, to: .red), lanes = Rail.lanes(from: .orange, to: .red)
        for x in [0, Rail.second - Rail.middle] {
            let c = try column(Group { row(40, above: lanes, below: lanes, fade); row(30, above: swing, below: swing, last: true, fade); row(30, first: true, fade) }, x: x)
            XCTAssertLessThan(c.max()!, aside + 0.02)
        }
    }
}
