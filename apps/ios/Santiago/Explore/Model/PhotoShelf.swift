import Foundation

/// Which photos that are not in the app can be had just now.
nonisolated struct PhotoShelf: Equatable, Sendable {
    /// Not to be had (offline, Low Data Mode).
    private(set) var missing: Set<String> = []
    /// On this device.
    private(set) var there: Set<String> = []
    /// Could not be had when they were last asked for, and have not come since: another try does not make them any likelier.
    private(set) var doubtful: Set<String> = []
    /// Another number: whoever waits for a photo asks again.
    private(set) var turn = 0
    /// One was not asked for, as the door is closed for a while (`PhotoDoor`): it is not missing, and comes with the next turn.
    private var hasLeftSome = false
    /// Another number once all were forgotten: what was on its way by then does not count.
    private(set) var era = 0

    init(there: Set<String> = []) {
        self.there = there
    }

    mutating func came(_ file: String, era: Int) {
        if era == self.era { there.insert(file); doubtful.remove(file) }
    }

    mutating func failed(_ file: String, isClosed: Bool, era: Int) {
        guard era == self.era else { return }
        there.remove(file)
        if isClosed { hasLeftSome = true } else { missing.insert(file); doubtful.insert(file) }
    }

    /// As far as one can say before it is asked for.
    func canBeHad(_ photo: ExplorePhoto,
                  isOnline: Bool) -> Bool
    {
        photo.isBundled || there
            .contains(photo.file) || (isOnline && !doubtful.contains(photo.file))
    }

    mutating func gone(_ files: Set<String>) {
        there.subtract(files)
    }

    /// Another try for those that could not be had.
    mutating func retry() {
        guard !missing.isEmpty || hasLeftSome else { return }
        (missing, hasLeftSome) = ([], false)
        turn += 1
    }

    mutating func forget() {
        (missing, there, doubtful, hasLeftSome) = ([], [], [], false)
        era += 1
    }
}

/// Which photos are made. The app keeps its three pages alive, and each of Explore's photos is some megabytes: until the page is opened only the one
/// it opens with, and none any more once the memory was short while another page was in front.
nonisolated struct PhotoStage: Equatable, Sendable {
    private enum Making { case first, all, none }
    private var making = Making.first
    private var isInFront = false

    mutating func turn(inFront: Bool) {
        isInFront = inFront
        if inFront { making = .all }
    }

    mutating func memoryIsShort() {
        if !isInFront { making = .none }
    }

    func makes(first: Bool) -> Bool {
        making == .all || (making == .first && first)
    }
    var makesNone: Bool { making == .none }
}
