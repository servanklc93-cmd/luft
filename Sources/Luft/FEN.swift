public struct FENError: Error, CustomStringConvertible {
    public let description: String
}

extension Position {
    public static let start = try! Position(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")

    /// Reads a position. Anything the engine could not safely play on is refused.
    public init(fen: String) throws {
        func check(_ ok: Bool, _ message: String) throws {
            if !ok { throw FENError(description: "bad FEN: " + message) }
        }
        try check(fen.utf8.count <= 200, "too long")
        let fields = fen.split(whereSeparator: { $0 == " " || $0 == "\t" })
        try check(fields.count >= 2, "expected pieces and the side to move")

        let ranks = fields[0].split(separator: "/", omittingEmptySubsequences: false)
        try check(ranks.count == 8, "expected eight ranks")
        self.init()
        for (i, rank) in ranks.enumerated() {
            var file = 0
            for c in rank.utf8 {
                if c >= 49 && c <= 56 {
                    file += Int(c) - 48
                } else if let piece = Array("pnbrqk".utf8).firstIndex(of: c | 32) {
                    try check(file < 8, "a rank is too long")
                    put(piece, c & 32 == 0 ? Color.white : Color.black, (7 - i) * 8 + file)
                    file += 1
                } else {
                    throw FENError(description: "bad FEN: unknown piece")
                }
            }
            try check(file == 8, "every rank needs eight squares")
        }
        try check(pieces(Piece.king, 0).count == 1 && pieces(Piece.king, 1).count == 1, "each side needs one king")
        try check(sets[Piece.pawn] & (rank1 | rank1 << 56) == 0, "a pawn on the first or last rank")
        // more pieces than promotions allow could overflow the move list
        for c in 0...1 {
            let pawns = pieces(Piece.pawn, c).count
            let extra = max(0, pieces(Piece.knight, c).count - 2) + max(0, pieces(Piece.bishop, c).count - 2)
                + max(0, pieces(Piece.rook, c).count - 2) + max(0, pieces(Piece.queen, c).count - 1)
            try check(pawns + extra <= 8, "too many pieces")
        }

        try check(fields[1] == "w" || fields[1] == "b", "the side to move is w or b")
        sideToMove = fields[1] == "w" ? Color.white : Color.black
        try check(!isAttacked(king(sideToMove ^ 1), by: sideToMove, occupied), "the side not to move is in check")

        if fields.count > 2 && fields[2] != "-" {
            for c in fields[2] {
                guard let i = Array("KQkq").firstIndex(of: c) else { throw FENError(description: "bad FEN: castling rights are KQkq") }
                let side = i / 2, kingHome = side == 0 ? 4 : 60, rookHome = kingHome + (i % 2 == 0 ? 3 : -4)
                // a right without king and rook at home can't be used; many files carry such rights
                if king(side) == kingHome && pieces(Piece.rook, side) & bit(rookHome) != 0 { castling |= 1 << UInt8(i) }
            }
        }
        if fields.count > 3 && fields[3] != "-" {
            let s = Array(fields[3].utf8)
            try check(s.count == 2 && s[0] >= 97 && s[0] <= 104 && s[1] == (sideToMove == 0 ? 54 : 51), "en passant square")
            let square = (Int(s[1]) - 49) * 8 + Int(s[0]) - 97
            let pawn = bit(square ^ 8)
            if pieces(Piece.pawn, sideToMove ^ 1) & pawn != 0 && occupied & bit(square) == 0 { offerEnPassant(square) }
        }
        if fields.count > 4 {
            guard let n = UInt16(fields[4]), n <= 1000 else { throw FENError(description: "bad FEN: halfmove clock") }
            halfmoves = n
        }
        if fields.count > 5 {
            guard let n = UInt16(fields[5]), n <= 10000 else { throw FENError(description: "bad FEN: move number") }
            fullmove = max(n, 1)
        }
        key = keyFromScratch
    }

    public var fen: String {
        var out = ""
        for r in (0..<8).reversed() {
            var empty = 0
            for f in 0..<8 {
                guard let (piece, color) = piece(at: r * 8 + f) else { empty += 1; continue }
                if empty > 0 { out += String(empty); empty = 0 }
                out += String(Array(color == 0 ? "PNBRQK" : "pnbrqk")[piece])
            }
            if empty > 0 { out += String(empty) }
            if r > 0 { out += "/" }
        }
        out += sideToMove == 0 ? " w " : " b "
        let rights = Array("KQkq").enumerated().filter { castling >> UInt8($0.offset) & 1 == 1 }.map { String($0.element) }.joined()
        out += (rights.isEmpty ? "-" : rights) + " " + (enPassant == 64 ? "-" : squareName(Int(enPassant)))
        return out + " \(halfmoves) \(fullmove)"
    }
}
