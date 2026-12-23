import Foundation
import Observation

/// Which add-ons are got ("installed") and which of those are switched on, kept on the device. Other features ask it:
/// `addons.isEnabled(.ar)`. Same shape as the web app's `app-extensions` key: `{ "v": 1, "on": { "<id>": true|false } }`.
@Observable
final class Addons {
    static let key = "santiago.addons.v1"

    /// id → on. An id that is present is installed; its value says whether it is switched on.
    private(set) var on: [String: Bool]
    private let defaults: UserDefaults

    /// - Parameter existingDevice: the first start on a device that had been used before the add-ons (the introduction
    ///   was done) gets all of them, so nobody loses a feature; a new device gets none until it picks them.
    init(defaults: UserDefaults = .standard, existingDevice: Bool? = nil) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = Self.parse(data) {
            on = saved
        } else {
            let existing = existingDevice ?? defaults.bool(forKey: "santiago.onboarded")
            on = existing ? Dictionary(uniqueKeysWithValues: Addon.allCases.map { ($0.rawValue, true) }) : [:]
            save() // even when empty: the first start's choice sticks, as host.ts keeps it
        }
    }

    /// The saved state, or nil when it cannot be read. Unknown ids (a newer build's add-on) are dropped.
    nonisolated static func parse(_ data: Data) -> [String: Bool]? {
        struct Saved: Decodable { var on: [String: Bool]? }
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data), let on = saved.on else { return nil }
        let known = Set(Addon.allCases.map(\.rawValue))
        return on.filter { known.contains($0.key) }
    }

    func isInstalled(_ addon: Addon) -> Bool { on[addon.rawValue] != nil }
    func isEnabled(_ addon: Addon) -> Bool { on[addon.rawValue] == true }

    var installed: [Addon] { Addon.allCases.filter(isInstalled) }
    var available: [Addon] { Addon.allCases.filter { !isInstalled($0) } }
    /// How many are on, without those this device cannot have.
    var enabledCount: Int { Addon.allCases.count { isEnabled($0) && $0.problem == nil } }

    /// "Add": install and switch on.
    func install(_ addon: Addon) { on[addon.rawValue] = true; save() }

    func setEnabled(_ addon: Addon, _ enabled: Bool) {
        guard isInstalled(addon) else { return }
        on[addon.rawValue] = enabled
        save()
    }

    /// "Remove": its saved data stays on the device.
    func remove(_ addon: Addon) { on[addon.rawValue] = nil; save() }

    private func save() {
        struct Saved: Encodable { var v = 1; var on: [String: Bool] }
        if let data = try? JSONEncoder().encode(Saved(on: on)) { defaults.set(data, forKey: Self.key) }
    }
}
