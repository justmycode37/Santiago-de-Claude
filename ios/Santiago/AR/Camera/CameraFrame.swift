import CoreImage
import ImageIO
import SwiftUI

/// A camera picture handed to the readers, upright.
nonisolated struct CameraFrame: @unchecked Sendable {
    let picture: CIImage
    /// When it was taken, seconds since 1970.
    let at: Double
    let pose: CameraPose
    /// What the picture shows across and down, degrees.
    let field: (h: Double, v: Double)

    var size: CGSize { picture.extent.size }

    init(picture: CIImage, at: Double, pose: CameraPose, field: (h: Double, v: Double)) {
        // (the readers count from the picture's corner)
        self.picture = picture.extent.origin == .zero ? picture : picture.transformed(by: .init(translationX: -picture.extent.minX, y: -picture.extent.minY))
        self.at = at; self.pose = pose; self.field = field
    }
}

/// What the camera is doing, for the line at the top.
enum CameraState: Equatable {
    case starting, live
    /// Another app has it, or a call.
    case busy
    /// ARKit cannot follow the phone's movement well; what helps.
    case limited(String)
    case failed

    /// Whether the camera, ARKit and the compass run at all: not behind a photo, and only while the app is in front.
    nonisolated static func runs(behindPhoto: Bool, _ phase: ScenePhase) -> Bool { !behindPhoto && phase == .active }
}
