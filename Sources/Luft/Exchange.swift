/// What pieces are worth when they are traded on one square. Only the order of captures
/// and the pruning of losing ones use this; it never enters the evaluation.
private let exchangeValue: SIMD8<Int32> = [100, 300, 300, 500, 900, 20000, 0, 0]

extension Position {
    @inline(__always) static func value(_ piece: Int) -> Int { Int(exchangeValue[piece]) }

    /// Whether the trade a move starts on its target square gains at least `threshold`,
    /// when both sides keep recapturing with their least valuable piece.
    func exchange(_ m: Move, gains threshold: Int) -> Bool {
        let from = m.from, to = m.to
        if m.isCastle { return threshold <= 0 }
        var next = pieceType(at: from)
        var balance = m.isEnPassant ? 100 : Position.value(pieceType(at: to))
        if m.isPromotion {
            next = m.promotion
            balance += Position.value(next) - 100
        }
        balance -= threshold
        if balance < 0 { return false }
        balance -= Position.value(next)
        if balance >= 0 { return true }

        var occ = occupied & ~bit(from) | bit(to)
        if m.isEnPassant { occ &= ~bit(to ^ 8) }
        let diagonal = sets[Piece.bishop] | sets[Piece.queen], straight = sets[Piece.rook] | sets[Piece.queen]
        var all = attackers(of: to, occ)
        var side = sideToMove ^ 1
        while true {
            all &= occ
            let own = all & color(side)
            if own == 0 { break }
            var piece = Piece.pawn
            while own & sets[piece] == 0 { piece &+= 1 }
            side ^= 1
            balance = -balance - 1 - Position.value(piece)
            if balance >= 0 {
                // a king can't recapture into a defended square
                if piece == Piece.king && all & color(side) != 0 { side ^= 1 }
                break
            }
            occ &= ~bit((own & sets[piece]).first)
            if piece == Piece.pawn || piece == Piece.bishop || piece == Piece.queen { all |= bishopAttacks(to, occ) & diagonal }
            if piece == Piece.rook || piece == Piece.queen { all |= rookAttacks(to, occ) & straight }
        }
        return side != sideToMove
    }
}
