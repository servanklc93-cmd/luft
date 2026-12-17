import XCTest
@testable import Luft

final class PositionTests: XCTestCase {
    func testKeysBoardsAndFENStayConsistent() throws {
        try randomGames(60, seed: 1) { p, m in
            var next = p
            next.make(m)
            XCTAssertEqual(next.key, next.keyFromScratch)
            let again = try Position(fen: next.fen)
            XCTAssertEqual(again.key, next.key, next.fen)
            XCTAssertEqual(again.fen, next.fen)
            for s in 0..<64 {
                let here = (0..<6).filter { next.sets[$0] & bit(s) != 0 }
                XCTAssertEqual(here.first ?? Piece.none, next.pieceType(at: s))
                XCTAssertLessThanOrEqual(here.count, 1)
            }
            XCTAssertEqual(next.color(0) & next.color(1), 0)
            XCTAssertEqual(next.sets[0] | next.sets[1] | next.sets[2] | next.sets[3] | next.sets[4] | next.sets[5], next.occupied)
        }
    }

    func testClocks() throws {
        var p = Position.start
        let expected = ["e2e4": "0 1", "g8f6": "1 2", "b1c3": "2 2", "d7d5": "0 3", "e4d5": "0 3", "f6d5": "0 4", "g1f3": "1 4", "b8c6": "2 5"]
        for m in ["e2e4", "g8f6", "b1c3", "d7d5", "e4d5", "f6d5", "g1f3", "b8c6"] {
            p.make(try XCTUnwrap(p.move(uci: m)))
            XCTAssertTrue(p.fen.hasSuffix(" " + expected[m]!), "\(m): \(p.fen)")
        }
    }

    func testTacticalMovesAreTheCapturesAndQueenPromotions() {
        randomGames(60, seed: 2) { p, _ in
            let all = p.legalMoves.filter { $0.isTactical && (!$0.isPromotion || $0.promotion == Piece.queen) }
            let buffer = UnsafeMutablePointer<Move>.allocate(capacity: MoveList.capacity)
            defer { buffer.deallocate() }
            var list = MoveList(buffer)
            p.generate(&list, tacticalOnly: true)
            XCTAssertEqual(Set(all), Set((0..<list.count).map { buffer[$0] }), p.fen)
        }
    }

    func testEnPassantOnlyWhenLegal() throws {
        // taking would open the fourth rank to the rook
        var p = try Position(fen: "8/8/8/8/k2p3R/8/4P3/4K3 w - - 0 1")
        p.make(p.move(uci: "e2e4")!)
        XCTAssertEqual(p.enPassant, 64)
        XCTAssertNil(p.move(uci: "d4e3"))
        p = try Position(fen: "8/8/8/8/k2p4/8/4P3/4K3 w - - 0 1")
        p.make(p.move(uci: "e2e4")!)
        XCTAssertEqual(squareName(Int(p.enPassant)), "e3")
        let m = try XCTUnwrap(p.move(uci: "d4e3"))
        p.make(m)
        XCTAssertNil(p.piece(at: 28))
    }

    func testBadPositionsAreRefused() {
        let bad = ["", "x", "8/8/8/8/8/8/8/8 w - - 0 1", "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR", "k7/8/8/8/8/8/8/KK6 w - - 0 1",
                   "k7/9/8/8/8/8/8/K7 w - - 0 1", "k7/pppppppppp/8/8/8/8/8/K7 w - - 0 1", "k7/8/8/8/8/8/8/K6P w - - 0 1",
                   "kR6/8/8/8/8/8/8/K7 w - - 0 1", "k7/8/8/8/8/8/8/K7 w X - 0 1",
                   "k7/8/8/8/8/8/8/K7 w - e9 0 1", "k7/8/8/8/8/8/8/K7 w - - -4 1", "k7/QQQQQQQQ/QQQQQQQQ/8/8/8/8/K7 b - - 0 1",
                   "k7/8/8/8/8/8/8/K7 w - - 99999999999999999999 1", String(repeating: "8/", count: 500)]
        for fen in bad { XCTAssertThrowsError(try Position(fen: fen), fen) }
        // harmless nonsense that many programs write is corrected
        XCTAssertEqual(try Position(fen: "4k3/8/8/8/8/8/8/4K3 w KQkq e6 0 1").fen, "4k3/8/8/8/8/8/8/4K3 w - - 0 1")
    }

    func testInsufficientMaterial() throws {
        // two bishops: b8 and c1 are dark squares, c8, b1 and d1 light ones
        for (fen, expected) in [("k7/8/8/8/8/8/8/K7", true), ("k7/8/8/8/8/8/8/KN6", true), ("kb6/8/8/8/8/8/8/K1B5", true),
                                ("k1b5/8/8/8/8/8/8/K2B4", true), ("kb6/8/8/8/8/8/8/KB6", false), ("kn6/8/8/8/8/8/8/KN6", false),
                                ("k7/8/8/8/8/8/P7/K7", false), ("k7/8/8/8/8/8/8/KR6", false)] {
            XCTAssertEqual(try Position(fen: fen + " w - - 0 1").isInsufficient, expected, fen)
        }
    }

    /// The trade on a square, played out the slow way: each side takes with its least
    /// valuable piece or stops if that is better.
    private func tradeValue(_ p: Position, _ m: Move) -> Int {
        func value(_ piece: Int) -> Int { piece == Piece.none ? 0 : Position.value(piece) }
        func reply(_ occ: Bitboard, _ side: Int, _ standing: Int) -> Int {
            let own = p.attackers(of: m.to, occ) & p.color(side)
            guard let piece = (0..<6).first(where: { own & p.sets[$0] != 0 }) else { return 0 }
            let after = occ & ~bit((own & p.sets[piece]).first)
            if piece == Piece.king && p.attackers(of: m.to, after) & p.color(side ^ 1) != 0 { return 0 }
            return max(0, value(standing) - reply(after, side ^ 1, piece))
        }
        if m.isCastle { return 0 }
        var occ = p.occupied & ~bit(m.from) | bit(m.to)
        var gain = m.isEnPassant ? 100 : value(p.pieceType(at: m.to)), standing = p.pieceType(at: m.from)
        if m.isEnPassant { occ &= ~bit(m.to ^ 8) }
        if m.isPromotion { standing = m.promotion; gain += value(standing) - 100 }
        // the piece on the target square is not one of its own attackers
        return gain - reply(occ, p.sideToMove ^ 1, standing)
    }

    func testExchangeMatchesTheSlowWay() {
        var checked = 0
        randomGames(200, seed: 5) { p, _ in
            for m in p.legalMoves {
                let v = tradeValue(p, m)
                XCTAssertTrue(p.exchange(m, gains: v), "\(p.fen) \(m.uci) \(v)")
                XCTAssertFalse(p.exchange(m, gains: v + 1), "\(p.fen) \(m.uci) \(v)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 100_000)
    }
}
