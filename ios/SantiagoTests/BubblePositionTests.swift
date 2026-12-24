// LOGIC_TEST
import CoreGraphics
import Testing
@testable import Santiago

/// Where a card on the map stands, as MapLibre places the web's popup.
struct BubblePositionTests {
    private let map = CGSize(width: 402, height: 874), card = CGSize(width: 320, height: 200)

    @Test func overItsPlaceElseUnderIt() {
        #expect(BubblePosition.corner(of: card, at: CGPoint(x: 201, y: 500), in: map) == CGPoint(x: 41, y: 284))
        #expect(BubblePosition.corner(of: card, at: CGPoint(x: 201, y: 150), in: map).y == 166, "no room over it")
        #expect(BubblePosition.corner(of: card, at: CGPoint(x: 201, y: 800), in: map).y == 584)
    }

    @Test func besideItAtTheEdges() {
        #expect(BubblePosition.corner(of: card, at: CGPoint(x: 100, y: 400), in: map) == CGPoint(x: 116, y: 300))
        #expect(BubblePosition.corner(of: card, at: CGPoint(x: 300, y: 400), in: map) == CGPoint(x: -36, y: 300))
        #expect(BubblePosition.corner(of: card, at: CGPoint(x: 100, y: 100), in: map) == CGPoint(x: 111, y: 111), "in a corner aslant")
    }

    @Test func theMapGoesOnUntilItIsSeen() {
        let free = CGRect(x: 0, y: 118, width: 402, height: 400)
        func pan(_ x: CGFloat, _ y: CGFloat) -> CGVector { BubblePosition.pan(CGRect(origin: CGPoint(x: x, y: y), size: card), into: free) }
        #expect(pan(41, 200) == .zero)
        #expect(pan(116, 100) == CGVector(dx: 42, dy: -26))
        #expect(pan(-36, 350) == CGVector(dx: -44, dy: 40))
        #expect(BubblePosition.pan(CGRect(x: 41, y: 200, width: 320, height: 390), into: free).dy == 74, "too tall for it: its head is seen")
    }
}
