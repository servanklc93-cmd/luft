import XCTest
@testable import Luft

final class SearchTests: XCTestCase {
    /// Looks at every line, with nothing clever.
    private func minimax(_ p: Position, _ depth: Int, _ ply: Int, _ keys: [UInt64], _ s: Search) -> Int {
        if depth == 0 { return s.evaluate(p) }
        let moves = p.legalMoves
        if ply > 0 {
            if p.isInsufficient || (p.halfmoves >= 4 && keys.suffix(Int(p.halfmoves)).contains(p.key)) { return 0 }
            if p.halfmoves >= 100 { return p.isCheck && moves.isEmpty ? -Search.mate + ply : 0 }
        }
        if moves.isEmpty { return p.isCheck ? -Search.mate + ply : 0 }
        var best = Int.min
        for m in moves {
            var next = p
            next.make(m)
            best = max(best, -minimax(next, depth - 1, ply + 1, keys + [p.key], s))
        }
        return best
    }

    func testAlphaBetaEqualsMinimax() throws {
        let search = Search(megabytes: 1, network: testNetwork)
        search.exact = true
        for fen in varied + ["7k/8/5K2/8/8/8/8/6R1 w - - 97 80", "k7/8/1K6/8/8/8/8/7R w - - 0 1"] {
            let p = try Position(fen: fen)
            for depth in 1...(p.occupied.count > 12 ? 3 : 4) {
                var limits = Limits()
                limits.depth = depth
                XCTAssertEqual(search.run(p, limits: limits)?.score, minimax(p, depth, 0, [], search), "\(fen) depth \(depth)")
            }
        }
    }

    /// The shortest mate, proven by trying everything.
    private func matesIn(_ p: Position, _ n: Int) -> Bool {
        p.legalMoves.contains { m in
            var next = p
            next.make(m)
            let replies = next.legalMoves
            if replies.isEmpty { return next.isCheck }
            return n > 1 && replies.allSatisfy { r in
                var after = next
                after.make(r)
                return matesIn(after, n - 1)
            }
        }
    }

    func testFindsTheShortestMate() throws {
        let cases = [("6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1", 1), ("7k/8/5K2/8/8/8/8/6R1 w - - 0 1", 2),
                     ("r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 4 4", 1),
                     ("kbK5/pp6/1P6/8/8/8/8/R7 w - - 0 1", 2), ("8/8/8/8/8/5k2/6q1/7K w - - 0 1", 0),
                     ("r5rk/5p1p/5R2/4B3/8/8/7P/7K w - - 0 1", 3)]
        for (fen, n) in cases {
            let p = try Position(fen: fen)
            var limits = Limits()
            limits.depth = 12
            let r = Search(megabytes: 4).run(p, limits: limits)
            if n == 0 { XCTAssertNil(r, "already mate"); continue }
            XCTAssertTrue(matesIn(p, n), fen)
            if n > 1 { XCTAssertFalse(matesIn(p, n - 1), fen) }
            XCTAssertEqual(r?.mateIn, n, fen)
            // the line it shows really mates
            var at = p
            for m in r!.line { XCTAssertTrue(at.legalMoves.contains(m)); at.make(m) }
            XCTAssertTrue(at.isCheck && at.legalMoves.isEmpty, fen)
        }
    }

    func testLinesAreLegalAndLimitsHold() {
        let search = Search(megabytes: 1)
        var i = 0
        randomGames(40, seed: 11) { p, _ in
            i += 1
            if i % 12 != 0 { return }
            var limits = Limits()
            limits.nodes = 3000
            let r = search.run(p, limits: limits)!
            // depth 1 always finishes, however wild the position
            if r.depth > 1 { XCTAssertLessThanOrEqual(r.nodes, 3010) }
            var at = p
            for m in r.line {
                XCTAssertTrue(at.legalMoves.contains(m), "\(p.fen) \(r.line.map(\.uci))")
                guard at.legalMoves.contains(m) else { return }
                at.make(m)
            }
            XCTAssertFalse(r.line.isEmpty)
        }
    }

    /// Moves that bring back a position from earlier in the game are worth a draw.
    func testTable() {
        let t = TranspositionTable(megabytes: 1)
        let bound = TranspositionTable.Bound.exact
        t.store(12345, .init(move: Move(12, 28, 1), score: -321, eval: 77, depth: 9, bound: bound))
        let e = t.probe(12345)!
        XCTAssertEqual([Int(e.move.raw), e.score, e.eval, e.depth, e.bound], [Int(Move(12, 28, 1).raw), -321, 77, 9, bound])
        XCTAssertNil(t.probe(12345 + 1 << 40), "same place, other position")
        // a mate is as far from the stored position, wherever it was found
        for (score, ply) in [(Search.mate - 7, 4), (-Search.mate + 7, 4), (250, 4)] {
            XCTAssertEqual(Search.fromTable(Search.toTable(score, ply), ply), score)
        }
        XCTAssertEqual(Search.fromTable(Search.toTable(Search.mate - 7, 4), 2), Search.mate - 5)
        XCTAssertEqual(Search.fromTable(Search.toTable(-Search.mate + 7, 4), 2), -Search.mate + 5)
    }

    func testScoresStayInRange() {
        let search = Search(megabytes: 1, network: testNetwork)
        randomGames(120, seed: 21) { p, _ in
            var limits = Limits()
            limits.depth = 2
            let r = search.run(p, limits: limits)!
            XCTAssertLessThan(abs(r.score), Search.mate, p.fen)
        }
    }

    func testRepetitionIsADraw() throws {
        let p = try Position(fen: "k7/8/8/8/8/7p/7P/K7 w - - 20 60")
        let search = Search(megabytes: 1, network: testNetwork)
        search.exact = true
        var limits = Limits()
        limits.depth = 2
        let after = p.legalMoves.map { m in
            var next = p
            next.make(m)
            return next.key
        }
        XCTAssertEqual(after.count, 3)
        for repeated in 0..<8 {
            // Black was to move in every second position of the past twenty
            var game = [UInt64](repeating: 1, count: 20)
            for i in 0..<3 where repeated >> i & 1 == 1 { game[17 - 2 * i] = after[i] }
            let score = search.run(p, game: game, limits: limits)?.score
            XCTAssertEqual(score, minimax(p, 2, 0, game, search))
            XCTAssertEqual(score == 0, repeated == 7, "\(repeated)")
        }
    }

    /// White is a rook down and about to be mated, but can check forever.
    func testPerpetualCheck() throws {
        let p = try Position(fen: "5rk1/5p1p/5Q2/8/8/7P/qr4P1/7K w - - 0 1")
        var limits = Limits()
        limits.depth = 14
        let r = Search(network: testNetwork).run(p, limits: limits)!
        XCTAssertEqual(r.score, 0, "\(r.line.map(\.uci))")
    }

    func testSameSearchTwiceGivesTheSameResult() throws {
        var limits = Limits()
        limits.depth = 9
        let p = try Position(fen: varied[1])
        let a = Search().run(p, limits: limits)!, b = Search().run(p, limits: limits)!
        XCTAssertEqual(a.nodes, b.nodes)
        XCTAssertEqual(a.line, b.line)
    }

    func testClock() {
        for remaining in [1, 10, 100, 1000, 60_000, 3_600_000] {
            for increment in [0, 1000] {
                for togo in [nil, 1, 2, 40] as [Int?] {
                    let l = Limits.clock(remaining: remaining, increment: increment, movesToGo: togo, overhead: 30)
                    XCTAssertGreaterThan(l.hardTime, 0)
                    XCTAssertLessThanOrEqual(l.softTime, l.hardTime)
                    if remaining > 100 { XCTAssertLessThan(l.hardTime, remaining - 30) }
                }
            }
        }
        var limits = Limits()
        limits.hardTime = 50
        let r = Search().run(.start, limits: limits)!
        XCTAssertLessThan(r.milliseconds, 80)
    }
}
