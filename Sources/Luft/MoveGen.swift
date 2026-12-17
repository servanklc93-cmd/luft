extension Position {
    /// Writes every legal move, or with `tacticalOnly` the captures and queen promotions.
    ///
    /// Legality is worked out up front. A checker restricts moves to capturing it or
    /// stepping in between, and a pinned piece stays on the line between king and pinner.
    func generate(_ list: inout MoveList, tacticalOnly: Bool = false) {
        let us = sideToMove, them = us ^ 1
        let own = color(us), enemy = color(them), occ = own | enemy
        let king = self.king(us)
        let checkers = attackers(of: king, occ) & enemy
        let wanted = tacticalOnly ? enemy : ~own

        var targets = T.king[king] & wanted
        while targets != 0 {
            let to = targets.popFirst()
            // without the king on the board: it can't hide behind itself
            if !isAttacked(to, by: them, occ & ~bit(king)) {
                list.add(Move(king, to, enemy & bit(to) != 0 ? Move.Kind.capture : Move.Kind.quiet))
            }
        }
        if checkers.hasMany { return }
        let allowed = checkers == 0 ? ~0 : T.between[king &* 64 &+ checkers.first] | checkers

        var pinned: Bitboard = 0
        let diagonal = (sets[Piece.bishop] | sets[Piece.queen]) & enemy
        let straight = (sets[Piece.rook] | sets[Piece.queen]) & enemy
        var snipers = bishopAttacks(king, enemy) & diagonal | rookAttacks(king, enemy) & straight
        while snipers != 0 {
            let blockers = T.between[king &* 64 &+ snipers.popFirst()] & occ
            if !blockers.hasMany { pinned |= blockers & own }
        }

        for piece in Piece.knight...Piece.queen {
            var movers = sets[piece] & own
            while movers != 0 {
                let from = movers.popFirst()
                var to: Bitboard
                switch piece {
                case Piece.knight: to = T.knight[from]
                case Piece.bishop: to = bishopAttacks(from, occ)
                case Piece.rook: to = rookAttacks(from, occ)
                default: to = queenAttacks(from, occ)
                }
                to &= wanted & allowed
                if pinned & bit(from) != 0 { to &= T.through[king &* 64 &+ from] }
                while to != 0 {
                    let t = to.popFirst()
                    list.add(Move(from, t, enemy & bit(t) != 0 ? Move.Kind.capture : Move.Kind.quiet))
                }
            }
        }

        let forward = us == Color.white ? 8 : -8
        let lastRank = us == Color.white ? rank1 << 56 : rank1
        let startRank = us == Color.white ? 1 : 6
        var pawns = sets[Piece.pawn] & own
        while pawns != 0 {
            let from = pawns.popFirst()
            let line = pinned & bit(from) != 0 ? T.through[king &* 64 &+ from] : ~0
            var captures = T.pawn[us &* 64 &+ from] & enemy & allowed & line
            while captures != 0 {
                let to = captures.popFirst()
                if bit(to) & lastRank != 0 {
                    for p in stride(from: 3, through: tacticalOnly ? 3 : 0, by: -1) { list.add(Move(from, to, Move.Kind.promotionCapture + p)) }
                } else {
                    list.add(Move(from, to, Move.Kind.capture))
                }
            }
            let one = from &+ forward
            if occ & bit(one) == 0 {
                if bit(one) & allowed & line != 0 {
                    if bit(one) & lastRank != 0 {
                        for p in stride(from: 3, through: tacticalOnly ? 3 : 0, by: -1) { list.add(Move(from, one, Move.Kind.promotion + p)) }
                    } else if !tacticalOnly {
                        list.add(Move(from, one, Move.Kind.quiet))
                    }
                }
                if !tacticalOnly && from &>> 3 == startRank {
                    let two = one &+ forward
                    if bit(two) & ~occ & allowed & line != 0 { list.add(Move(from, two, Move.Kind.doublePush)) }
                }
            }
        }

        if enPassant != 64 {
            let to = Int(enPassant)
            var pawns = T.pawn[them &* 64 &+ to] & pieces(Piece.pawn, us)
            while pawns != 0 {
                let from = pawns.popFirst()
                if enPassantIsLegal(from, to) { list.add(Move(from, to, Move.Kind.enPassant)) }
            }
        }

        if !tacticalOnly && checkers == 0 {
            let rights = castling &>> UInt8(us &* 2)
            // the king walks over f and g, or d and c; b only has to be empty
            if rights & 1 != 0 && occ & (bit(king &+ 1) | bit(king &+ 2)) == 0
                && !isAttacked(king &+ 1, by: them, occ) && !isAttacked(king &+ 2, by: them, occ) {
                list.add(Move(king, king &+ 2, Move.Kind.castleShort))
            }
            if rights & 2 != 0 && occ & (bit(king &- 1) | bit(king &- 2) | bit(king &- 3)) == 0
                && !isAttacked(king &- 1, by: them, occ) && !isAttacked(king &- 2, by: them, occ) {
                list.add(Move(king, king &- 2, Move.Kind.castleLong))
            }
        }
    }

    public var legalMoves: [Move] {
        withUnsafeTemporaryAllocation(of: Move.self, capacity: MoveList.capacity) { buffer in
            var list = MoveList(buffer.baseAddress!)
            generate(&list)
            return (0..<list.count).map { list.base[$0] }
        }
    }

    /// The legal move written this way in UCI notation.
    public func move(uci: String) -> Move? { legalMoves.first { $0.uci == uci } }

    /// Counts the positions after exactly `depth` moves, the standard check of a move generator.
    public func perft(_ depth: Int) -> Int {
        if depth == 0 { return 1 }
        return withUnsafeTemporaryAllocation(of: Move.self, capacity: MoveList.capacity) { buffer in
            var list = MoveList(buffer.baseAddress!)
            generate(&list)
            if depth == 1 { return list.count }
            var total = 0
            for i in 0..<list.count {
                var next = self
                next.make(list.base[i])
                total += next.perft(depth - 1)
            }
            return total
        }
    }
}
