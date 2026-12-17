/// A set of squares: bit 0 is a1, bit 7 is h1, bit 63 is h8.
public typealias Bitboard = UInt64

extension UInt64 {
    /// The lowest square of a set that must not be empty.
    @inlinable var first: Int { trailingZeroBitCount }

    /// Removes the lowest square and returns it.
    @inlinable mutating func popFirst() -> Int {
        let s = trailingZeroBitCount
        self &= self &- 1
        return s
    }

    @inlinable var count: Int { nonzeroBitCount }
    @inlinable var hasMany: Bool { self & (self &- 1) != 0 }
}

@inlinable func bit(_ square: Int) -> Bitboard { 1 &<< UInt64(truncatingIfNeeded: square) }

let fileA: Bitboard = 0x0101_0101_0101_0101
let rank1: Bitboard = 0xFF

/// Lookup tables. They are filled once, never change and live as long as the program.
struct Tables: @unchecked Sendable {
    /// Four masks per square: file, diagonal, anti-diagonal (each without the square), unused.
    let lines: UnsafeMutablePointer<Bitboard>
    /// Attacks along a rank, by file and the six inner squares of the rank.
    let rank: UnsafeMutablePointer<UInt8>
    let knight, king: UnsafeMutablePointer<Bitboard>
    /// Pawn captures, by color * 64 + square.
    let pawn: UnsafeMutablePointer<Bitboard>
    /// Squares strictly between two squares on a common line, and that whole line.
    let between, through: UnsafeMutablePointer<Bitboard>
    /// Squares ahead of a pawn on its own and the two neighboring files, by color * 64 + square.
    let passedMask: UnsafeMutablePointer<Bitboard>

    init() {
        func make<T>(_ n: Int, _ zero: T) -> UnsafeMutablePointer<T> {
            let p = UnsafeMutablePointer<T>.allocate(capacity: n)
            p.initialize(repeating: zero, count: n)
            return p
        }
        lines = make(64 * 4, 0)
        rank = make(8 * 64, 0)
        knight = make(64, 0)
        king = make(64, 0)
        pawn = make(128, 0)
        between = make(64 * 64, 0)
        through = make(64 * 64, 0)
        passedMask = make(128, 0)

        func step(_ s: Int, _ df: Int, _ dr: Int) -> Int? {
            let f = s % 8 + df, r = s / 8 + dr
            return f >= 0 && f < 8 && r >= 0 && r < 8 ? r * 8 + f : nil
        }
        func ray(_ s: Int, _ df: Int, _ dr: Int) -> [Int] {
            var out: [Int] = [], at = s
            while let next = step(at, df, dr) { out.append(next); at = next }
            return out
        }
        func set(_ squares: [Int]) -> Bitboard { squares.reduce(0) { $0 | bit($1) } }

        for s in 0..<64 {
            lines[s * 4] = set(ray(s, 0, 1) + ray(s, 0, -1))
            lines[s * 4 + 1] = set(ray(s, 1, 1) + ray(s, -1, -1))
            lines[s * 4 + 2] = set(ray(s, -1, 1) + ray(s, 1, -1))
            for (a, b) in [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)] {
                if let t = step(s, a, b) { knight[s] |= bit(t) }
            }
            for a in -1...1 { for b in -1...1 where a != 0 || b != 0 {
                if let t = step(s, a, b) { king[s] |= bit(t) }
                // walking away from s, everything passed so far lies between
                let squares = ray(s, a, b), whole = set(squares + ray(s, -a, -b)) | bit(s)
                var passed: Bitboard = 0
                for t in squares {
                    between[s * 64 + t] = passed
                    through[s * 64 + t] = whole
                    passed |= bit(t)
                }
            } }
            for a in [-1, 1] {
                if let t = step(s, a, 1) { pawn[s] |= bit(t) }
                if let t = step(s, a, -1) { pawn[64 + s] |= bit(t) }
            }
            for a in -1...1 {
                for r in 0..<8 {
                    guard let t = step(s, a, r - s / 8) else { continue }
                    if r > s / 8 { passedMask[s] |= bit(t) }
                    if r < s / 8 { passedMask[64 + s] |= bit(t) }
                }
            }
        }
        for f in 0..<8 {
            for inner in 0..<64 {
                let occupied = inner << 1
                var attacks = 0
                for d in [-1, 1] {
                    var t = f + d
                    while t >= 0 && t < 8 {
                        attacks |= 1 << t
                        if occupied >> t & 1 == 1 { break }
                        t += d
                    }
                }
                rank[f * 64 + inner] = UInt8(attacks)
            }
        }
    }
}

let T = Tables()

/// Attacks along a file or diagonal, by "hyperbola quintessence": subtracting the slider
/// from the occupied squares of its line borrows up to the first blocker, and doing the
/// same on the board turned upside down finds the blocker on the other side.
@inline(__always) private func line(_ s: Int, _ occupied: Bitboard, _ mask: Bitboard) -> Bitboard {
    let o = occupied & mask
    let up = o &- bit(s)
    let down = o.byteSwapped &- bit(s).byteSwapped
    return (up ^ down.byteSwapped) & mask
}

@inline(__always) func bishopAttacks(_ s: Int, _ occupied: Bitboard) -> Bitboard {
    line(s, occupied, T.lines[s &* 4 &+ 1]) | line(s, occupied, T.lines[s &* 4 &+ 2])
}

@inline(__always) func rookAttacks(_ s: Int, _ occupied: Bitboard) -> Bitboard {
    let shift = UInt64(s & 56)
    let inner = Int(truncatingIfNeeded: occupied &>> (shift &+ 1)) & 63
    let alongRank = Bitboard(T.rank[(s & 7) &* 64 &+ inner]) &<< shift
    return alongRank | line(s, occupied, T.lines[s &* 4])
}

@inline(__always) func queenAttacks(_ s: Int, _ occupied: Bitboard) -> Bitboard {
    bishopAttacks(s, occupied) | rookAttacks(s, occupied)
}
