public enum Color {
    public static let white = 0, black = 1
}

public enum Piece {
    public static let pawn = 0, knight = 1, bishop = 2, rook = 3, queen = 4, king = 5, none = 6
}

/// A move in 16 bits: from, to and a kind.
public struct Move: Equatable, Hashable, Sendable {
    public var raw: UInt16

    enum Kind {
        static let quiet = 0, doublePush = 1, castleShort = 2, castleLong = 3, capture = 4, enPassant = 5
        /// Promotions add 0 to 3 for knight, bishop, rook, queen.
        static let promotion = 8, promotionCapture = 12
    }

    public static let none = Move(raw: 0)

    @inlinable init(raw: UInt16) { self.raw = raw }

    @inline(__always) init(_ from: Int, _ to: Int, _ kind: Int) {
        raw = UInt16(truncatingIfNeeded: from | to &<< 6 | kind &<< 12)
    }

    public var from: Int { Int(raw & 63) }
    public var to: Int { Int(raw &>> 6 & 63) }
    var kind: Int { Int(raw &>> 12) }
    public var isCapture: Bool { kind & 4 != 0 }
    public var isPromotion: Bool { kind & 8 != 0 }
    var isEnPassant: Bool { kind == Kind.enPassant }
    var isCastle: Bool { kind == Kind.castleShort || kind == Kind.castleLong }
    /// The piece a pawn turns into; only meaningful for promotions.
    public var promotion: Int { kind & 3 + Piece.knight }

    /// Changes the material on the board.
    var isTactical: Bool { kind >= Kind.capture }

    /// As UCI writes it: e2e4, e1g1, a7a8q.
    public var uci: String {
        if self == .none { return "0000" }
        let promoted = isPromotion ? String(Array("nbrq")[kind & 3]) : ""
        return squareName(from) + squareName(to) + promoted
    }
}

public func squareName(_ s: Int) -> String {
    String(UnicodeScalar(UInt8(97 + s % 8))) + String(UnicodeScalar(UInt8(49 + s / 8)))
}

/// Moves in memory owned by someone else; a position has at most 218.
struct MoveList {
    static let capacity = 256
    let base: UnsafeMutablePointer<Move>
    var count = 0

    init(_ base: UnsafeMutablePointer<Move>) { self.base = base }

    @inline(__always) mutating func add(_ m: Move) {
        base[count] = m
        count &+= 1
    }
}
