import XCTest
@testable import Luft

final class EvaluationTests: XCTestCase {
    /// The board seen from the other side, colors swapped: worth the same.
    private func mirrored(_ p: Position) throws -> Position {
        let f = p.fen.split(separator: " ").map(String.init)
        func swap(_ s: String) -> String { String(s.map { $0.isUppercase ? Character($0.lowercased()) : Character($0.uppercased()) }) }
        let board = f[0].split(separator: "/").reversed().map { swap(String($0)) }.joined(separator: "/")
        let rights = f[2] == "-" ? "-" : swap(f[2])
        return try Position(fen: "\(board) \(f[1] == "w" ? "b" : "w") \(rights) - \(f[4]) \(f[5])")
    }

    func testColorsAreTreatedAlike() throws {
        try randomGames(60, seed: 7) { p, _ in
            XCTAssertEqual(p.evaluate(testNetwork.pointer), try mirrored(p).evaluate(testNetwork.pointer), p.fen)
        }
    }

    /// Training sees exactly the function the engine plays with.
    func testFeaturesTimesWeightsIsTheEvaluation() {
        randomGames(60, seed: 8) { p, _ in
            guard p.pieces(Piece.pawn, 0) != 0 && p.pieces(Piece.pawn, 1) != 0 else { return }
            var total = Weight.zero
            for (f, n) in p.features {
                XCTAssertTrue((0..<Feature.count).contains(f))
                total &+= testNetwork.pointer[f] &* Int32(n)
            }
            let score = (Int(total.x) * p.phase + Int(total.y) * (24 - p.phase)) / 24
            XCTAssertEqual(p.evaluate(testNetwork.pointer), p.sideToMove == 0 ? score : -score)
        }
    }

    /// Counts in a position set up by hand.
    func testFeatureCounts() throws {
        // White: Kg1, Rd1, pawns a5 (passed), f2 g2 h2. Black: Kg8, pawns f7 g7 h7.
        let p = try Position(fen: "6k1/5ppp/8/P7/8/8/5PPP/3R2K1 w - - 0 1")
        let f = Dictionary(uniqueKeysWithValues: p.features.map { ($0.feature, $0.count) })
        XCTAssertEqual(f[Feature.passed + 4], 1)
        XCTAssertEqual(f[Feature.passedFree + 4], 1)
        XCTAssertEqual(f[Feature.isolated + 4], 1)
        XCTAssertEqual(f[Feature.passedOwnKing + 6], 1, "g1 to a6 is six steps")
        XCTAssertEqual(f[Feature.passedEnemyKing + 6], 1, "g8 to a6")
        XCTAssertEqual(f[Feature.rookOpenFile], 1)
        XCTAssertEqual(f[Feature.rookMobility + 12], 1, "d2 to d8, a1 b1 c1 e1 f1; its own king is not a free square")
        XCTAssertEqual(f[Feature.tempo], 1)
        XCTAssertNil(f[Feature.shield + 3], "both kings have three pawns in front: they cancel")
        XCTAssertNil(f[Feature.doubled + 1])
    }

    func testSlidersSeeThroughTheirOwnQueen() throws {
        // the bishop on b2 looks through the queen on d4, up to the rook on h8
        let p = try Position(fen: "k6r/8/8/8/3Q4/8/1B6/K7 w - - 0 1")
        let f = Dictionary(uniqueKeysWithValues: p.features.map { ($0.feature, $0.count) })
        XCTAssertEqual(f[Feature.bishopMobility + 8], 1, "c1 a3 c3 d4 e5 f6 g7 h8")
        XCTAssertEqual(f[Feature.minorThreat + Piece.rook], 1)
    }

    func testOneMinorPieceMoreIsNotWinningWithoutPawns() throws {
        let p = try Position(fen: "8/8/3k4/8/8/3KN3/8/8 w - - 0 1")
        XCTAssertLessThan(abs(p.evaluate(testNetwork.pointer)), 60)
        let rook = try Position(fen: "8/8/3k4/8/8/3KR3/8/8 w - - 0 1")
        XCTAssertGreaterThan(rook.evaluate(testNetwork.pointer), 300)
    }
}
