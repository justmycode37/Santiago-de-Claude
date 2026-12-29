import UIKit

/// When the memory is short, what nobody is looking at goes: pictures that can be made or loaded again, and the camera's models once it is closed. (The
/// map, Explore, the vehicles, the stations and the engine see to theirs themselves.)
enum GivesBack {
    /// As long as somebody holds what comes back, it listens.
    static func listen(_ center: NotificationCenter = .default) -> any NSObjectProtocol {
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                PlaceImages.memoryIsShort()
                MapIcon.memoryIsShort()
                EyesRest.memoryIsShort()
            }
        }
    }
}
