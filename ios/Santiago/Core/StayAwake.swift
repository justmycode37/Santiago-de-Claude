import UIKit

/// Keeps the screen on for as long as anybody asks: following a trip and the AR camera can both want it, and the first one to end must
/// not switch it off for the other.
enum StayAwake {
    private static var owners: Set<ObjectIdentifier> = []

    static func set(_ on: Bool, for owner: AnyObject) {
        if on { owners.insert(ObjectIdentifier(owner)) } else { owners.remove(ObjectIdentifier(owner)) }
        UIApplication.shared.isIdleTimerDisabled = !owners.isEmpty
    }
}
