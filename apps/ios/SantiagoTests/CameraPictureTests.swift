import CoreImage
import SwiftUI
import UIKit
import XCTest
@testable import Santiago

/// The sensor's picture is turned upright for the readers, however the phone is held.
final class CameraPictureTests: XCTestCase {
    /// What the sensor sees with the phone upright: its long side lies down, the scene's top is at the picture's left.
    func testPicturesStandUpright() throws {
        // the left tenth of a lying picture is red: that is the top once it stands
        let whole = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))
        let sensor = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 100))
            .composited(over: whole)
        let frame = CameraFrame(
            picture: sensor.oriented(ScreenEdge.top.orientation),
            at: 0,
            pose: CameraPose(heading: nil, pitch: 0),
            field: (40, 60)
        )
        XCTAssertEqual(frame.size, CGSize(width: 100, height: 200))
        XCTAssertEqual(frame.picture.extent.origin, .zero)
        XCTAssertTrue(try isRed(frame.picture, x: 50, fromTop: 5))
        XCTAssertFalse(try isRed(frame.picture, x: 50, fromTop: 190))
        let lying = CameraFrame(
            picture: sensor.oriented(ScreenEdge.left.orientation),
            at: 0,
            pose: CameraPose(heading: nil, pitch: 0),
            field: (40, 60)
        )
        XCTAssertTrue(try isRed(lying.picture, x: 195, fromTop: 50), "turned round")
    }

    func testPicturesDoNotPileUp() {
        let g = FrameGate()
        XCTAssertTrue(g.enter())
        XCTAssertFalse(g.enter(), "one is in work")
        XCTAssertFalse(g.enter())
        g.leave()
        XCTAssertTrue(g.enter())
    }

    func testTheCameraRunsOnlyWhereItIsSeen() {
        XCTAssertTrue(CameraState.runs(behindPhoto: false, .active))
        XCTAssertFalse(CameraState.runs(behindPhoto: true, .active))
        XCTAssertFalse(CameraState.runs(behindPhoto: false, .inactive))
        XCTAssertFalse(CameraState.runs(behindPhoto: false, .background))
    }

    private func isRed(_ p: CIImage, x: Double, fromTop y: Double) throws -> Bool {
        var px = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(
            p,
            toBitmap: &px,
            rowBytes: 4,
            bounds: CGRect(x: x, y: p.extent.height - y - 1, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
        return px[0] > 200 && px[2] < 50
    }

    func testAPickedPhotoIsMadeSmaller() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let big = UIGraphicsImageRenderer(size: CGSize(width: 5000, height: 2500), format: format)
            .jpegData(withCompressionQuality: 0.5) { c in
                UIColor.gray.setFill()
                c.fill(CGRect(x: 0, y: 0, width: 5000, height: 2500))
            }
        let opened = await PickedPhoto.open(big), photo = try XCTUnwrap(opened)
        XCTAssertEqual([photo.width, photo.height], [3000, 1500])
        let none = await PickedPhoto.open(Data([1, 2, 3]))
        XCTAssertNil(none)
    }
}
