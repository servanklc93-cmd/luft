/// Remembers searched positions by key, so that a position reached by another order of
/// moves need not be searched again. Entries are two words: the key, and everything else.
final class TranspositionTable {
    enum Bound { static let none = 0, upper = 1, lower = 2, exact = 3 }

    struct Entry {
        var move = Move.none
        var score = 0, eval = 0, depth = 0, bound = Bound.none
    }

    private var words: UnsafeMutablePointer<UInt64>
    private var mask: Int
    private var generation = 0

    init(megabytes: Int) {
        var entries = 1024
        while entries * 2 * 16 <= max(1, megabytes) << 20 { entries *= 2 }
        words = .allocate(capacity: entries * 2)
        words.initialize(repeating: 0, count: entries * 2)
        mask = entries - 1
    }

    deinit { words.deallocate() }

    func clear() {
        words.update(repeating: 0, count: (mask + 1) * 2)
        generation = 0
    }

    func newSearch() { generation = (generation + 1) & 63 }

    // data: move 16 | score 16 | eval 16 | depth 8 | bound 2 | generation 6

    @inline(__always) func probe(_ key: UInt64) -> Entry? {
        let i = Int(truncatingIfNeeded: key) & mask
        guard words[2 &* i] == key else { return nil }
        let d = words[2 &* i &+ 1]
        let bound = Int(d >> 56 & 3)
        if bound == Bound.none { return nil }
        return Entry(move: Move(raw: UInt16(truncatingIfNeeded: d)),
                     score: Int(Int16(truncatingIfNeeded: d >> 16)),
                     eval: Int(Int16(truncatingIfNeeded: d >> 32)),
                     depth: Int(UInt8(truncatingIfNeeded: d >> 48)), bound: bound)
    }

    @inline(__always) func store(_ key: UInt64, _ e: Entry) {
        let i = Int(truncatingIfNeeded: key) & mask
        let oldKey = words[2 &* i], old = words[2 &* i &+ 1]
        var move = e.move
        if oldKey == key {
            if move == .none { move = Move(raw: UInt16(truncatingIfNeeded: old)) }
            // keep a much deeper result of the same search
            if e.bound != Bound.exact && Int(old >> 58) == generation && e.depth + 3 < Int(old >> 48 & 255) { return }
        }
        var d = UInt64(move.raw)
        d |= UInt64(UInt16(bitPattern: Int16(truncatingIfNeeded: e.score))) << 16
        d |= UInt64(UInt16(bitPattern: Int16(truncatingIfNeeded: e.eval))) << 32
        d |= UInt64(UInt8(truncatingIfNeeded: max(0, e.depth))) << 48
        d |= UInt64(e.bound) << 56 | UInt64(generation) << 58
        words[2 &* i] = key
        words[2 &* i &+ 1] = d
    }

    /// Used entries of this search, in thousandths.
    var fill: Int {
        var n = 0
        for i in 0..<1000 where words[2 * i + 1] >> 56 & 3 != 0 && Int(words[2 * i + 1] >> 58) == generation { n += 1 }
        return n
    }
}
