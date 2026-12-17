/// The evaluation is a linear function: it counts features of the position and multiplies
/// each with a learned weight. There are two weights per feature, for the middlegame and
/// for the endgame, blended by how many pieces are left. No number in it was set by hand;
/// `luft-lab learn` found them from games the engine played against itself.
public enum Feature {
    /// Piece type * 64 + square, seen from the owner's side. Includes the piece's worth.
    static let square = 0
    /// Safe squares the piece can move to.
    static let knightMobility = 384, bishopMobility = 393, rookMobility = 407, queenMobility = 422
    static let bishopPair = 450
    /// Pawns, by rank from their owner's side.
    static let passed = 451, passedFree = 459, guarded = 467, isolated = 475, doubled = 483
    /// Distance of either king to the square ahead of a passed pawn.
    static let passedOwnKing = 491, passedEnemyKing = 499
    static let rookOpenFile = 507, rookHalfOpenFile = 508
    /// Attacks on the squares around the enemy king: by piece type, then by their number.
    static let kingAttacker = 509, kingAttacks = 513
    /// Pawns right in front of the king, then files near it without own pawns.
    static let shield = 529, kingOpenFiles = 533
    /// Enemy piece types a pawn, a minor piece or a rook attacks.
    static let pawnThreat = 537, minorThreat = 543, rookThreat = 549
    static let tempo = 555
    public static let count = 556
}

/// Receives the features of a position: either to add up their weights or to list them
/// for training. Both go through the same code, so they can't disagree.
protocol FeatureSink {
    mutating func add(_ feature: Int, _ color: Int, _ n: Int)
}

/// Middlegame and endgame value.
public typealias Weight = SIMD2<Int32>

struct ScoreSink: FeatureSink {
    let weights: UnsafePointer<Weight>
    var total = Weight.zero

    @inline(__always) mutating func add(_ feature: Int, _ color: Int, _ n: Int) {
        total &+= weights[feature] &* Int32(truncatingIfNeeded: color == 0 ? n : -n)
    }
}

/// Lists the features of a position: which, and how many more White has than Black.
public struct TraceSink: FeatureSink {
    public var entries: [(feature: Int, count: Int)] = []

    mutating func add(_ feature: Int, _ color: Int, _ n: Int) {
        if n == 0 { return }
        let signed = color == 0 ? n : -n
        if let i = entries.firstIndex(where: { $0.feature == feature }) {
            entries[i].count += signed
            if entries[i].count == 0 { entries.swapAt(i, entries.count - 1); entries.removeLast() }
        } else {
            entries.append((feature, signed))
        }
    }
}

@inline(__always) private func distance(_ a: Int, _ b: Int) -> Int {
    max(abs(a & 7 - b & 7), abs(a &>> 3 - b &>> 3))
}

extension Position {
    /// 24 with all pieces on the board, 0 with only pawns left.
    public var phase: Int {
        min(24, (sets[Piece.knight] | sets[Piece.bishop]).count + 2 * sets[Piece.rook].count + 4 * sets[Piece.queen].count)
    }

    @inline(__always) func collect<S: FeatureSink>(_ sink: inout S) {
        let occ = occupied
        let allPawns = sets[Piece.pawn]
        let pawns = (allPawns & color(0), allPawns & color(1))
        let notA = ~fileA, notH = ~(fileA << 7)
        let pawnAttacks = ((pawns.0 & notA) << 7 | (pawns.0 & notH) << 9, (pawns.1 & notA) >> 9 | (pawns.1 & notH) >> 7)

        for us in 0...1 {
            let flip = us == 0 ? 0 : 56
            let own = color(us), enemy = color(us ^ 1)
            let ownPawns = us == 0 ? pawns.0 : pawns.1, enemyPawns = us == 0 ? pawns.1 : pawns.0
            let ownPawnAttacks = us == 0 ? pawnAttacks.0 : pawnAttacks.1
            let enemyPawnAttacks = us == 0 ? pawnAttacks.1 : pawnAttacks.0
            let king = self.king(us), enemyKing = self.king(us ^ 1)
            let ring = T.king[enemyKing] | bit(enemyKing)
            let free = ~(own & (allPawns | sets[Piece.king])) & ~enemyPawnAttacks

            var set = ownPawns
            while set != 0 {
                let s = set.popFirst(), rank = (s ^ flip) &>> 3
                sink.add(Feature.square &+ (s ^ flip), us, 1)
                let file = fileA &<< UInt64(s & 7)
                let beside = (file & notA) >> 1 | (file & notH) << 1
                if ownPawnAttacks & bit(s) != 0 { sink.add(Feature.guarded &+ rank, us, 1) }
                if ownPawns & beside == 0 { sink.add(Feature.isolated &+ rank, us, 1) }
                let ahead = T.passedMask[us &* 64 &+ s]
                if ownPawns & ahead & file != 0 {
                    sink.add(Feature.doubled &+ rank, us, 1)
                } else if enemyPawns & ahead == 0 {
                    sink.add(Feature.passed &+ rank, us, 1)
                    let next = us == 0 ? s &+ 8 : s &- 8
                    if occ & bit(next) == 0 { sink.add(Feature.passedFree &+ rank, us, 1) }
                    if rank >= 3 {
                        sink.add(Feature.passedOwnKing &+ distance(king, next), us, 1)
                        sink.add(Feature.passedEnemyKing &+ distance(enemyKing, next), us, 1)
                    }
                }
            }
            for piece in Piece.knight...Piece.queen {
                let n = (ownPawnAttacks & enemy & sets[piece]).count
                if n != 0 { sink.add(Feature.pawnThreat &+ piece, us, n) }
            }

            var attackedRing = 0
            for piece in Piece.knight...Piece.queen {
                var set = sets[piece] & own
                if piece == Piece.bishop && set.hasMany { sink.add(Feature.bishopPair, us, 1) }
                while set != 0 {
                    let s = set.popFirst()
                    sink.add(Feature.square &+ piece &* 64 &+ (s ^ flip), us, 1)
                    let attacks: Bitboard
                    switch piece {
                    case Piece.knight:
                        attacks = T.knight[s]
                        sink.add(Feature.knightMobility &+ (attacks & free).count, us, 1)
                    case Piece.bishop:
                        // looks through queens: a bishop behind its queen still works
                        attacks = bishopAttacks(s, occ & ~(own & sets[Piece.queen]))
                        sink.add(Feature.bishopMobility &+ (attacks & free).count, us, 1)
                    case Piece.rook:
                        attacks = rookAttacks(s, occ & ~(own & (sets[Piece.queen] | sets[Piece.rook])))
                        sink.add(Feature.rookMobility &+ (attacks & free).count, us, 1)
                        let file = fileA &<< UInt64(s & 7)
                        if file & allPawns == 0 {
                            sink.add(Feature.rookOpenFile, us, 1)
                        } else if file & ownPawns == 0 {
                            sink.add(Feature.rookHalfOpenFile, us, 1)
                        }
                    default:
                        attacks = queenAttacks(s, occ)
                        sink.add(Feature.queenMobility &+ min(27, (attacks & free).count), us, 1)
                    }
                    let onRing = (attacks & ring).count
                    if onRing != 0 {
                        attackedRing &+= onRing
                        sink.add(Feature.kingAttacker &+ piece &- 1, us, 1)
                    }
                    if piece != Piece.queen {
                        let base = piece == Piece.rook ? Feature.rookThreat : Feature.minorThreat
                        var hit = attacks & enemy & (piece == Piece.rook ? ~enemyPawnAttacks | sets[Piece.queen] : ~0) & ~sets[Piece.king]
                        while hit != 0 { sink.add(base &+ pieceType(at: hit.popFirst()), us, 1) }
                    }
                }
            }
            sink.add(Feature.kingAttacks &+ min(15, attackedRing), us, 1)

            sink.add(Feature.square &+ Piece.king &* 64 &+ (king ^ flip), us, 1)
            let upward: Bitboard = ~0 &<< UInt64(king & 56) // this rank and all above
            let front = T.king[king] & (us == 0 ? upward &<< 8 : ~upward)
            sink.add(Feature.shield &+ min(3, (front & ownPawns).count), us, 1)
            var open = 0
            for f in max(0, king & 7 - 1)...min(7, king & 7 + 1) where ownPawns & fileA &<< UInt64(f) == 0 { open += 1 }
            sink.add(Feature.kingOpenFiles &+ open, us, 1)
        }
        sink.add(Feature.tempo, sideToMove, 1)
    }

    /// The features of this position, for training.
    public var features: [(feature: Int, count: Int)] {
        var sink = TraceSink()
        collect(&sink)
        return sink.entries
    }

    /// The value of the position for the side to move, in centipawns.
    func evaluate(_ weights: UnsafePointer<Weight>) -> Int {
        var sink = ScoreSink(weights: weights)
        collect(&sink)
        let phase = self.phase
        var score = (Int(sink.total.x) * phase + Int(sink.total.y) * (24 - phase)) / 24

        // Without pawns, being up a single minor piece or less wins nothing.
        let ahead = score > 0 ? 0 : 1
        if pieces(Piece.pawn, ahead) == 0 {
            func force(_ c: Int) -> Int {
                3 * (pieces(Piece.knight, c) | pieces(Piece.bishop, c)).count + 5 * pieces(Piece.rook, c).count + 9 * pieces(Piece.queen, c).count
            }
            let own = force(ahead)
            let onlyKnights = own == 6 && pieces(Piece.knight, ahead).count == 2
            if own - force(ahead ^ 1) <= 3 || onlyKnights { score /= 8 }
        }
        return sideToMove == Color.white ? score : -score
    }
}

/// Weights in memory the search can read without overhead.
public final class Network: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Weight>

    /// Takes middlegame and endgame values in turn, or zeros if there are none.
    public init(_ values: [Int16] = learnedWeights) {
        pointer = .allocate(capacity: Feature.count)
        pointer.initialize(repeating: .zero, count: Feature.count)
        for i in 0..<min(Feature.count, values.count / 2) { pointer[i] = Weight(Int32(values[2 * i]), Int32(values[2 * i + 1])) }
    }

    deinit { pointer.deallocate() }
}
