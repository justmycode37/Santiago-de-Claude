import SwiftUI
import XCTest
@testable import Santiago

/// What lies on the camera's picture stays where the street is, also in a language read from right to left.
final class PictureMarksTests: XCTestCase {
    private let size = CGSize(width: 300, height: 200)

    private func render(_ view: some View, _ direction: LayoutDirection) throws -> CGImage {
        let r = ImageRenderer(content: view.onPicture().frame(width: size.width, height: size.height).background(.black)
            .environment(
                \.layoutDirection,
                direction
            ))
        r.scale = 1
        return try XCTUnwrap(r.cgImage)
    }
    /// How far left and right anything light is drawn.
    private func span(_ image: CGImage) throws -> ClosedRange<Int> {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let c = try XCTUnwrap(CGContext(
            data: &px,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let lit = (0 ..< w).filter { x in (0 ..< h).contains { px[($0 * w + x) * 4 + 1] > 120 } }
        return try XCTUnwrap(lit.first) ... XCTUnwrap(lit.last)
    }

    func testMarksStayOnTheirSideOfTheStreet() throws {
        let box = CGRect(x: 30, y: 60, width: 60, height: 90)
        let vehicle = ARGuidanceStore.VehicleMark(id: 1, box: TextBox(0, 0, 0, 0), kind: .green, text: "")
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let still = try span(render(VehicleOutline(mark: vehicle, frame: box, screen: size), direction))
            XCTAssertEqual(Double(still.lowerBound), 30, accuracy: 4)
            XCTAssertEqual(Double(still.upperBound), 90, accuracy: 4)
            // the camera has turned: the mark goes with the picture
            let moved = try span(render(
                VehicleOutline(mark: vehicle, frame: box, screen: size).offset(x: 50),
                direction
            ))
            XCTAssertEqual(Double(moved.lowerBound), 80, accuracy: 4)
            let ring = try span(render(TapRing().position(x: 60, y: 100), direction))
            XCTAssertEqual(Double(ring.lowerBound + ring.upperBound) / 2, 60, accuracy: 4)
        }
    }

    /// The words of a mark keep clear of the app's buttons and card, which lie at other sides for whoever holds the phone sideways.
    func testLabelsKeepClearOfTheButtons() {
        let label = CGSize(width: 200, height: 30), long = CGSize(width: 800, height: 400)
        func x(_ f: CGRect, _ up: ScreenEdge) -> ClosedRange<Double> {
            let c = MarkLabel.place(
                label,
                over: f,
                in: long,
                up: up,
                card: 390
            ).x; return c - 100 ... c + 100
        }
        let atLeft = CGRect(x: 0, y: 150, width: 90, height: 90), atRight = CGRect(
            x: 700,
            y: 150,
            width: 90,
            height: 90
        )
        XCTAssertGreaterThanOrEqual(x(atLeft, .right).lowerBound, MarkLabel.top)
        XCTAssertLessThanOrEqual(x(atRight, .right).upperBound, 400)
        XCTAssertGreaterThanOrEqual(x(atLeft, .left).lowerBound, 400)
        XCTAssertLessThanOrEqual(x(atRight, .left).upperBound, 800 - MarkLabel.top)
        XCTAssertEqual(
            MarkLabel.place(label, over: atLeft, in: long, up: .right).y,
            129,
            "over it: nothing is at the upper side"
        )
        XCTAssertEqual(
            MarkLabel.place(label, over: CGRect(x: 50, y: 300, width: 90, height: 90), in: CGSize(
                width: 400,
                height: 800
            )),
            CGPoint(x: 150, y: 279)
        )
        XCTAssertEqual(
            MarkLabel.place(label, over: CGRect(x: 50, y: 600, width: 90, height: 90), in: CGSize(
                width: 400,
                height: 800
            ), card: 390),
            CGPoint(x: 150, y: 385),
            "not under the card"
        )
    }

    func testWordsKeepTheirDirection() throws {
        // a white square first, then a dark one: it stands at the side the language begins
        let words = HStack(spacing: 0) { Color.white.frame(width: 20, height: 20); Color.black.frame(
            width: 80,
            height: 20
        ) }.wordsOnPicture().position(x: 150, y: 100)
        XCTAssertEqual(Double(try span(render(words, .leftToRight)).lowerBound), 100, accuracy: 2)
        XCTAssertEqual(Double(try span(render(words, .rightToLeft)).lowerBound), 180, accuracy: 2)
    }
}
