// LOGIC_TEST
import CoreGraphics
import Testing
@testable import Santiago

/// Where a card of the map stands: the numbers are MapLibre's own for a popup of 320 × 200 on a map of 402 × 874 (`gap` 16).
struct MapCardSpotTests {
    private let card = CGSize(width: 320, height: 200), map = CGSize(width: 402, height: 874)
    private func corner(_ x: CGFloat, _ y: CGFloat) -> CGPoint { MapCardSpot.corner(of: card, at: CGPoint(x: x, y: y), gap: 16, in: map) }

    @Test func standsOverItsPlace() { #expect(corner(201, 500) == CGPoint(x: 41, y: 284)) }
    @Test func standsUnderItWhereThereIsNoRoom() { #expect(corner(201, 100) == CGPoint(x: 41, y: 116)) }
    @Test func standsBesideItAtTheEdges() {
        #expect(corner(100, 400) == CGPoint(x: 116, y: 300))
        #expect(corner(300, 400) == CGPoint(x: -36, y: 300))
    }
    @Test func keepsItsDistanceAtACorner() { #expect(corner(100, 100) == CGPoint(x: 111, y: 111)) }

    @Test func theMapGoesAsFarAsItTakes() {
        let free = CGRect(x: 8, y: 100, width: 386, height: 600)
        #expect(MapCardSpot.pan(CGRect(x: 41, y: 284, width: 320, height: 200), into: free) == .zero)
        #expect(MapCardSpot.pan(CGRect(x: -36, y: 300, width: 320, height: 200), into: free) == CGVector(dx: -44, dy: 0))
        #expect(MapCardSpot.pan(CGRect(x: 116, y: 600, width: 320, height: 200), into: free) == CGVector(dx: 42, dy: 100))
        // (higher than there is room: its top is seen)
        #expect(MapCardSpot.pan(CGRect(x: 41, y: 200, width: 320, height: 800), into: free) == CGVector(dx: 0, dy: 100))
    }
}
