/// Random numbers that stand for the parts of a position; a position's key is their XOR.
struct Zobrist: @unchecked Sendable {
    /// By color * 8 + piece, times 64, plus square.
    let pieces: UnsafeMutablePointer<UInt64>
    let castling: UnsafeMutablePointer<UInt64>
    let enPassantFile: UnsafeMutablePointer<UInt64>
    let black: UInt64
    /// The castling rights that survive a move touching each square.
    let rightsKept: UnsafeMutablePointer<UInt8>

    init() {
        var random = SplitMix(seed: 0x6C75_6674)
        func make(_ n: Int) -> UnsafeMutablePointer<UInt64> {
            let p = UnsafeMutablePointer<UInt64>.allocate(capacity: n)
            for i in 0..<n { (p + i).initialize(to: random.next()) }
            return p
        }
        pieces = make(16 * 64)
        castling = make(16)
        enPassantFile = make(8)
        black = random.next()
        rightsKept = .allocate(capacity: 64)
        rightsKept.initialize(repeating: 15, count: 64)
        rightsKept[0] = 15 & ~2
        rightsKept[7] = 15 & ~1
        rightsKept[4] = 15 & ~3
        rightsKept[56] = 15 & ~8
        rightsKept[63] = 15 & ~4
        rightsKept[60] = 15 & ~12
    }
}

let Z = Zobrist()

public struct SplitMix: RandomNumberGenerator, Sendable {
    var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
        return z ^ z >> 31
    }
}

/// A chess position. It is a plain value of 160 bytes: making a move changes a copy,
/// and taking it back means dropping the copy.
public struct Position: Sendable {
    /// Squares by piece type (0 to 5), then by color (6 and 7).
    var sets: SIMD8<UInt64> = .zero
    /// What stands on each square: color * 8 + piece, or Piece.none.
    var board = SIMD64<UInt8>(repeating: UInt8(Piece.none))
    public internal(set) var key: UInt64 = 0
    public internal(set) var sideToMove = Color.white
    /// Bits: white short 1, white long 2, black short 4, black long 8.
    var castling: UInt8 = 0
    /// The square a pawn may be captured on in passing, or 64. Set only if that capture is legal.
    var enPassant: UInt8 = 64
    /// Half moves since the last capture or pawn move.
    public internal(set) var halfmoves: UInt16 = 0
    public internal(set) var fullmove: UInt16 = 1

    @inline(__always) func pieces(_ piece: Int, _ color: Int) -> Bitboard { sets[piece] & sets[6 &+ color] }
    @inline(__always) func color(_ c: Int) -> Bitboard { sets[6 &+ c] }
    var occupied: Bitboard { @inline(__always) get { sets[6] | sets[7] } }
    @inline(__always) func pieceType(at s: Int) -> Int { Int(board[s] & 7) }
    @inline(__always) func king(_ c: Int) -> Int { pieces(Piece.king, c).first }

    /// The piece and its color on a square, for callers outside the engine.
    public func piece(at s: Int) -> (piece: Int, color: Int)? {
        let p = Int(board[s])
        return p == Piece.none ? nil : (p & 7, p >> 3)
    }

    // MARK: Attacks

    /// Every piece of either color that attacks a square, for a given set of occupied squares.
    @inline(__always) func attackers(of s: Int, _ occ: Bitboard) -> Bitboard {
        let diagonal = sets[Piece.bishop] | sets[Piece.queen]
        let straight = sets[Piece.rook] | sets[Piece.queen]
        var a = T.pawn[64 &+ s] & pieces(Piece.pawn, Color.white)
        a |= T.pawn[s] & pieces(Piece.pawn, Color.black)
        a |= T.knight[s] & sets[Piece.knight]
        a |= T.king[s] & sets[Piece.king]
        a |= bishopAttacks(s, occ) & diagonal
        a |= rookAttacks(s, occ) & straight
        return a & occ
    }

    @inline(__always) func isAttacked(_ s: Int, by c: Int, _ occ: Bitboard) -> Bool {
        attackers(of: s, occ) & color(c) != 0
    }

    public var isCheck: Bool { isAttacked(king(sideToMove), by: sideToMove ^ 1, occupied) }

    /// The side to move has a rook, a queen or two minor pieces. With less, it may be in
    /// zugzwang: every move makes things worse, and passing would be the best of all.
    var canAffordToPass: Bool {
        let own = color(sideToMove)
        return own & (sets[Piece.rook] | sets[Piece.queen]) != 0 || (own & (sets[Piece.knight] | sets[Piece.bishop])).hasMany
    }

    // MARK: Making moves

    @inline(__always) mutating func put(_ piece: Int, _ c: Int, _ s: Int) {
        let b = bit(s)
        sets[piece] |= b
        sets[6 &+ c] |= b
        let code = c &* 8 &+ piece
        board[s] = UInt8(truncatingIfNeeded: code)
        key ^= Z.pieces[code &* 64 &+ s]
    }

    @inline(__always) mutating func remove(_ piece: Int, _ c: Int, _ s: Int) {
        let b = ~bit(s)
        sets[piece] &= b
        sets[6 &+ c] &= b
        board[s] = UInt8(Piece.none)
        key ^= Z.pieces[(c &* 8 &+ piece) &* 64 &+ s]
    }

    @inline(__always) private mutating func clearEnPassant() {
        if enPassant != 64 {
            key ^= Z.enPassantFile[Int(enPassant & 7)]
            enPassant = 64
        }
    }

    /// Plays a legal move.
    public mutating func make(_ m: Move) {
        let us = sideToMove, them = us ^ 1
        let from = m.from, to = m.to, kind = m.kind
        let piece = pieceType(at: from)
        clearEnPassant()
        halfmoves &+= 1

        if kind & Move.Kind.capture != 0 {
            let square = kind == Move.Kind.enPassant ? to ^ 8 : to
            remove(pieceType(at: square), them, square)
            halfmoves = 0
        }
        remove(piece, us, from)
        put(kind >= Move.Kind.promotion ? m.promotion : piece, us, to)

        if piece == Piece.pawn {
            halfmoves = 0
        } else if kind == Move.Kind.castleShort {
            remove(Piece.rook, us, to &+ 1)
            put(Piece.rook, us, to &- 1)
        } else if kind == Move.Kind.castleLong {
            remove(Piece.rook, us, to &- 2)
            put(Piece.rook, us, to &+ 1)
        }

        let rights = castling & Z.rightsKept[from] & Z.rightsKept[to]
        if rights != castling {
            key ^= Z.castling[Int(castling)] ^ Z.castling[Int(rights)]
            castling = rights
        }
        sideToMove = them
        key ^= Z.black
        if us == Color.black { fullmove &+= 1 }
        if kind == Move.Kind.doublePush { offerEnPassant(to ^ 8) }
    }

    /// Passes the turn, which chess does not allow but the search finds useful.
    mutating func makeNull() {
        clearEnPassant()
        sideToMove ^= 1
        key ^= Z.black
        halfmoves &+= 1
    }

    /// Sets the en passant square if the side to move really has a legal capture there.
    /// Otherwise two positions that are the same by the rules would get different keys.
    mutating func offerEnPassant(_ s: Int) {
        var pawns = T.pawn[(sideToMove ^ 1) &* 64 &+ s] & pieces(Piece.pawn, sideToMove)
        while pawns != 0 {
            if enPassantIsLegal(pawns.popFirst(), s) {
                enPassant = UInt8(s)
                key ^= Z.enPassantFile[s & 7]
                return
            }
        }
    }

    /// Two pawns leave the same rank at once, so pins alone don't decide this: look at
    /// the board afterwards.
    func enPassantIsLegal(_ from: Int, _ to: Int) -> Bool {
        let captured = bit(to ^ 8)
        let after = occupied & ~bit(from) & ~captured | bit(to)
        return attackers(of: king(sideToMove), after) & color(sideToMove ^ 1) & ~captured == 0
    }

    // MARK: Draws

    /// Neither side can ever give mate: bare kings, one minor piece, or bishops that all
    /// stand on the same color.
    public var isInsufficient: Bool {
        if sets[Piece.pawn] | sets[Piece.rook] | sets[Piece.queen] != 0 { return false }
        if occupied.count <= 3 { return true }
        let dark: Bitboard = 0xAA55_AA55_AA55_AA55, bishops = sets[Piece.bishop]
        return sets[Piece.knight] == 0 && (bishops & dark == 0 || bishops & ~dark == 0)
    }

    /// The key computed from nothing, to check the one kept up to date move by move.
    var keyFromScratch: UInt64 {
        var k = Z.castling[Int(castling)]
        for s in 0..<64 where board[s] != UInt8(Piece.none) { k ^= Z.pieces[Int(board[s]) * 64 + s] }
        if enPassant != 64 { k ^= Z.enPassantFile[Int(enPassant & 7)] }
        if sideToMove == Color.black { k ^= Z.black }
        return k
    }
}
