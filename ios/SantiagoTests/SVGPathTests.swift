import CoreGraphics
import Testing
@testable import Santiago

struct SVGPathTests {
    private func box(_ d: String) -> CGRect { SVGPath.path(d).boundingBoxOfPath }
    private func isNear(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.maxX - b.maxX) < 0.01 && abs(a.maxY - b.maxY) < 0.01 }

    @Test func linesAndTheirShortForms() {
        #expect(isNear(box("M3 3h12v9H3z"), CGRect(x: 3, y: 3, width: 12, height: 9)))
        #expect(isNear(box("m2-5 4 0 0 10-4 0z"), CGRect(x: 2, y: -5, width: 4, height: 10)), "without spaces, and lines after the first point")
        // after a closed part the next one begins where that began
        #expect(SVGPath.path("M4 4h2v2zl3 0").currentPoint == CGPoint(x: 7, y: 4))
    }

    @Test func arcsGoRoundTheRightWay() {
        // a whole ring of two halves, and the roof of a portal
        #expect(isNear(box("M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18z"), CGRect(x: 3, y: 3, width: 18, height: 18)))
        #expect(isNear(box("M3 12V8A5 5 0 0 1 13 8V12"), CGRect(x: 3, y: 3, width: 10, height: 9)))
        #expect(isNear(box("M0 0a5 5 0 0110 0"), CGRect(x: 0, y: -5, width: 10, height: 5)), "its flags run into the next number")
        #expect(isNear(box("M0 0a1 1 0 0 1 10 0"), CGRect(x: 0, y: -5, width: 10, height: 5)), "too small a radius grows")
    }

    @Test func curvesThatGoOnSmoothly() {
        let p = SVGPath.path("M0 0c0 4 4 4 4 0s4-4 4 0")
        #expect(p.currentPoint == CGPoint(x: 8, y: 0) && abs(p.boundingBoxOfPath.minY + 3) < 0.01 && abs(p.boundingBoxOfPath.maxY - 3) < 0.01)
    }

    @Test func whatIsNoPathEndsThere() {
        #expect(SVGPath.path("").isEmpty)
        #expect(SVGPath.path("M1 1L5 x9").currentPoint.x <= 5)
    }

    /// Every sign of a place is one that can be drawn, inside its field of 24.
    @Test @MainActor func allGlyphsOfTheMapAreDrawn() {
        let field = CGRect(x: 0, y: 0, width: 24, height: 24)
        for (name, icon) in WebIcon.Glyph.named { for p in icon.parts { #expect(field.contains(p.path.boundingRect) && p.path.boundingRect.width > 0, "\(name)") } }
        for kind in SearchKind.allCases { for p in kind.icon.parts { #expect(field.contains(p.path.boundingRect), "\(kind)") } }
    }
}
