import Foundation

// How a journey's legs find room in a row (`JourneyChainView`), and where a line of views goes on in the next one (`WrapLayout`).

nonisolated enum LineBreaks {
    /// The same widths summed up in another order differ in their last digit, and a layout is given back exactly the sum it asked for: without some
    /// slack the last view would not fit there any more, and stand in a line that has no height.
    static let slack = 0.5

    /// The lines of what stands side by side, as ranges of `widths`: as many in each as have room.
    static func lines(_ widths: [Double], spacing: Double, in width: Double) -> [Range<Int>] {
        var out: [Range<Int>] = [], used = 0.0
        for (i, w) in widths.enumerated() {
            if let last = out.last, used + spacing + w <= width + slack {
                out[out.count - 1] = last.lowerBound ..< (i + 1)
                used += spacing + w
            } else {
                out.append(i ..< (i + 1))
                used = w
            }
        }
        return out
    }
}

nonisolated extension JourneyChain {
    /// The walks whose minutes are left out where the line is too narrow for all: the `count` shortest, of two alike the later one. Never one that
    /// is longer than the traveller wants to walk.
    func quietWalks(_ count: Int) -> Set<Int> {
        let walks = items.enumerated().compactMap { i, item -> (at: Int, minutes: Int)? in
            guard case .walk(let minutes, let over) = item, !over else { return nil }
            return (i, minutes)
        }
        return Set(walks.sorted { ($0.minutes, -$0.at) < ($1.minutes, -$1.at) }.prefix(count).map(\.at))
    }
}
