import Foundation

/// Hands out parts of one big block and takes them back: the first gap that fits, neighbours joined again.
nonisolated struct RangeAllocator: Sendable {
    let size: Int, alignment: Int
    /// Sorted, never touching each other.
    private var gaps: [Range<Int>]
    private(set) var used = 0

    init(size: Int, alignment: Int = 256) {
        (self.size, self.alignment) = (size, alignment)
        gaps = size > 0 ? [0 ..< size] : []
    }

    func rounded(_ n: Int) -> Int {
        (max(1, n) + alignment - 1) / alignment * alignment
    }

    /// nil: no gap is big enough.
    mutating func take(_ count: Int) -> Range<Int>? {
        let n = rounded(count)
        guard let i = gaps.firstIndex(where: { $0.count >= n }) else { return nil }
        let out = gaps[i].lowerBound ..< gaps[i].lowerBound + n
        if gaps[i].count == n { gaps.remove(at: i) } else { gaps[i] = out.upperBound ..< gaps[i].upperBound }
        used += n
        return out
    }

    mutating func give(_ r: Range<Int>) {
        guard !r.isEmpty else { return }
        used -= r.count
        var low = 0, high = gaps.count
        while low < high {
            let mid = (low + high) / 2
            if gaps[mid].lowerBound < r.lowerBound { low = mid + 1 } else { high = mid }
        }
        var new = r
        if low < gaps.count,
           gaps[low].lowerBound == new.upperBound { new = new.lowerBound ..< gaps.remove(at: low).upperBound }
        if low > 0,
           gaps[low - 1].upperBound == new.lowerBound { gaps[low - 1] = gaps[low - 1].lowerBound ..< new.upperBound }
        else { gaps.insert(
            new,
            at: low
        ) }
    }
}
