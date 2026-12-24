import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// The picture of the last start's ground (`pictureShift` of the web app).
struct StartPictureTests {
    private static let bern = CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4474)
    private static func picture(at: CGPoint = CGPoint(x: 200, y: 437), taken: Date = .init(timeIntervalSince1970: 0)) -> StartPicture {
        StartPicture(latitude: bern.latitude, longitude: bern.longitude, at: at, zoom: 15, size: CGSize(width: 400, height: 874), style: "light", taken: taken)
    }

    @Test func whereTheMapOpensThereAgainItLiesAsItWas() {
        #expect(Self.picture().shift(to: Self.bern) == .zero)
    }

    @Test func aPlaceNearbyMovesIt() throws {
        // (100 m to the east are 30.7 points at zoom 15 and 46.9° north)
        let by = try #require(Self.picture().shift(to: LiveGeo.offset(Self.bern, east: 100, north: 0)))
        #expect(abs(by.dx + 100 / MapZoom.metresPerPoint(zoom: 15, latitude: 46.948)) <= 1 && by.dy == 0)
        #expect(Self.picture().shift(to: LiveGeo.offset(Self.bern, east: 2000, north: 0)) == nil)
    }

    @Test func anotherScreenZoomOrGroundIsNotItsOwn() {
        let p = Self.picture(), size = CGSize(width: 400, height: 874)
        #expect(p.fits(size, zoom: 15, style: "light"))
        #expect(!p.fits(size, zoom: 13, style: "light") && !p.fits(size, zoom: 15, style: "dark") && !p.fits(CGSize(width: 874, height: 400), zoom: 15, style: "light"))
    }

    @Test func aWeekLaterItIsTakenAgain() {
        #expect(Self.picture().isAsGood(as: Self.picture(taken: .init(timeIntervalSince1970: 86_400))))
        #expect(!Self.picture().isAsGood(as: Self.picture(taken: .init(timeIntervalSince1970: 8 * 86_400))))
    }
}
