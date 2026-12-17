import XCTest
@testable import Luft

/// Positions with castling, promotions, pins, en passant and few or many pieces.
let varied = [
    "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
    "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
    "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
    "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
    "8/8/8/8/5kp1/P7/8/1K1N4 w - - 0 1",
    "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1",
]

/// Walks random games and visits every position on the way.
func randomGames(_ count: Int, seed: UInt64, visit: (Position, Move) throws -> Void) rethrows {
    var rng = SplitMix(seed: seed)
    for i in 0..<count {
        var p = try! Position(fen: varied[i % varied.count])
        for _ in 0..<120 {
            guard let m = p.legalMoves.randomElement(using: &rng), p.halfmoves < 100 else { break }
            try visit(p, m)
            p.make(m)
        }
    }
}

/// Weights that make every feature count, without depending on what was learned.
let testNetwork: Network = {
    var rng = SplitMix(seed: 3)
    let worth = [100, 320, 330, 500, 950, 0]
    return Network((0..<Feature.count * 2).map { i in
        Int16(i < 768 ? worth[i / 128] : 0) + Int16(rng.next() % 41) - 20
    })
}()
