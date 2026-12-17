import Foundation
import Luft

/// Searches fixed positions to a fixed depth. The node count is the same on every machine,
/// so it changes exactly when the search does.
func bench(depth: Int = 13) {
    let positions = [
        "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
        "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
        "r1bq1rk1/ppp2ppp/2np1n2/2b1p3/2B1P3/2NP1N2/PPP2PPP/R1BQ1RK1 w - - 0 7",
        "2rq1rk1/pb1n1ppN/4p3/1pb5/3P1Pn1/P1N5/1PQ1B1PP/R1B2RK1 b - - 0 16",
        "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
        "8/8/1p1k2p1/p1p2p2/P1P2P2/1P1K2P1/8/8 w - - 0 1",
        "6k1/5pp1/7p/3r4/1p6/1P4P1/P4P1P/2R3K1 w - - 0 1",
        "r1bqkb1r/pp3ppp/2n1pn2/2pp4/3P4/2PBPN2/PP3PPP/RNBQK2R w KQkq - 0 6",
        "4rrk1/pp1n3p/3q2pQ/2p1pb2/2PP4/2P3N1/P2B2PP/4RRK1 b - - 7 19",
    ]
    var nodes = 0
    let start = Date()
    for fen in positions {
        let search = Search()
        var limits = Limits()
        limits.depth = depth
        let r = search.run(try! Position(fen: fen), limits: limits)!
        nodes += r.nodes
        print("\(r.nodes) nodes  \(r.line[0].uci)  \(r.score)  \(fen)")
    }
    let seconds = Date().timeIntervalSince(start)
    print(String(format: "%d nodes, %.2f s, %.0f nodes/s", nodes, seconds, Double(nodes) / seconds))
}
