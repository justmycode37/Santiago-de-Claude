// LOGIC_TEST
import CoreGraphics
import Testing
@testable import Santiago

struct MapTiltTests {
    @Test func liesFlatOverTheCountryAndTiltedFromNear() {
        #expect(MapTilt.pitch(at: 8) == 0)
        #expect(MapTilt.pitch(at: 11.5) == 0)
        #expect(MapTilt.pitch(at: 14) == 45)
        #expect(MapTilt.pitch(at: 18) == 45)
        #expect(MapTilt.pitch(at: 12.5) < MapTilt.pitch(at: 13.2))
    }

    /// Beside steep land the camera cannot lie as low as it should: it rests there, and does not try again and again.
    @Test func restsAsFarAsTheLandLetsIt() {
        #expect(MapTilt.right(from: 30, to: 45, most: 60) == 45)
        #expect(MapTilt.right(from: 30, to: 45, most: 30) == nil && MapTilt.right(from: 45, to: 45, most: 60) == nil)
        #expect(MapTilt.right(from: 30, to: 45, most: 28.5) == 28.5)
        #expect(MapTilt.right(from: 30, to: 0, most: 60) == 0)
    }

    /// 3D is switched off and a vehicle tapped while the map still lies down: it does not keep half a tilt.
    @Test func goesAlongFlatOnce3DIsOff() {
        #expect(MapTilt.along(in3D: false, has3D: true, well: 0, now: 22) == 0)
        #expect(MapTilt.along(in3D: true, has3D: true, well: 45, now: 22) == 45)
        #expect(MapTilt.along(in3D: false, has3D: false, well: 0, now: 22) == 22)
    }

    /// Every corner of a box that fills the free part of the flat map is inside it on the tilted one.
    @Test(arguments: [15.0, 45, 60]) func boxStaysInView(pitch: Double) {
        let half = CGSize(width: 150, height: 220), focal = 1300.0
        let k = pow(2, MapTilt.room(half: half, pitch: pitch, focal: focal)), a = pitch * .pi / 180
        #expect(k <= 1)
        for (x, y) in [(150.0, 220.0), (150, -220)] {
            let near = 1 - y * k * sin(a) / focal
            #expect(abs(x * k / near) <= 150.01)
            #expect(abs(y * k * cos(a) / near) <= 220.01)
        }
    }
}
