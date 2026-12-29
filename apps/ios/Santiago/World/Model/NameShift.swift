/// Whose names are seen while 3D comes and goes: the flat map's stay until the world's own stand, and the world's until the flat map's are back. So there is no moment
/// without names, and both are seen only while one takes the other's place.
nonisolated struct NameShift: Sendable {
    /// How strongly the world's are drawn, 0…1.
    private(set) var share = 0.0
    /// The world's stand: the flat map's may go.
    private(set) var isOurs = false
    private var isWanted = false, flatStands = true
    /// They are the world's, or are not to be: nothing changes in front of whoever comes to see the map.
    private(set) var isDone = true

    /// - Parameters:
    ///   - isWanted: the world is all that is seen, and tilted far enough for the flat map's names not to be right any more
    ///   - hasNames: all of its own are there. (Asked once: later they are the world's wherever the map goes.)
    ///   - step: how much the share changes in this frame at most
    /// - Returns: whether another frame has to follow
    mutating func frame(isWanted wanted: Bool, hasNames: Bool, step: Double) -> Bool {
        isWanted = wanted && (isWanted || hasNames)
        let goal = isWanted || !flatStands ? 1.0 : 0.0
        share = share < goal ? min(goal, share + step) : max(goal, share - step)
        if !isWanted { isOurs = false } else if share == 1 { (isOurs, flatStands) = (true, false) }
        isDone = isOurs == wanted
        return share != goal
    }

    /// The flat map, asked for its names again, has drawn a frame with all that belongs to it.
    mutating func flatIsThere() {
        if !isOurs { flatStands = true }
    }
}
