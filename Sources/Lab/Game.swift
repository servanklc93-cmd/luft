import Foundation
import Luft

/// The result from White's side: 1, 0.5 or 0.
typealias Result = Double

struct Sample {
    var fen: String
    /// The search's score in centipawns, from White's side.
    var score: Int
}

/// A player: its weights and how it picks moves.
struct Player: Sendable {
    var network: Network
    var nodes: Int
    /// Plays random moves unless it sees a forced mate. This is how learning starts, when
    /// the evaluation is still zero everywhere.
    var random = false
    var uses = Techniques.all

    func search(megabytes: Int) -> Search {
        let s = Search(megabytes: megabytes, network: network)
        s.uses = uses
        return s
    }
}

/// A few random moves, so that no two games are the same. Returns nil if they end the
/// game or leave a side so badly off that the game is decided.
func randomOpening(_ rng: inout SplitMix, judge: Search, plies: Int) -> (Position, [UInt64])? {
    var p = Position.start, keys: [UInt64] = []
    for _ in 0..<plies {
        guard let m = p.legalMoves.randomElement(using: &rng) else { return nil }
        keys.append(p.key)
        p.make(m)
    }
    var limits = Limits()
    limits.softNodes = 2000
    judge.newGame()
    guard let r = judge.run(p, game: keys, limits: limits), abs(r.score) < 250 else { return nil }
    return (p, keys)
}

/// Plays one game to its end by the rules, or until one side is hopelessly ahead.
func play(_ start: Position, _ keys: [UInt64], white: Search, black: Search, players: (Player, Player),
          rng: inout SplitMix, record: (Sample) -> Void = { _ in }) -> Result {
    var p = start, keys = keys, decided = 0
    white.newGame()
    if black !== white { black.newGame() }
    while true {
        let legal = p.legalMoves
        if legal.isEmpty { return p.isCheck ? (p.sideToMove == Color.white ? 0 : 1) : 0.5 }
        if p.isInsufficient || p.halfmoves >= 100 || keys.count > 500 { return 0.5 }
        if keys.suffix(Int(p.halfmoves)).filter({ $0 == p.key }).count >= 2 { return 0.5 }

        let player = p.sideToMove == Color.white ? players.0 : players.1
        var limits = Limits()
        limits.softNodes = player.nodes
        limits.nodes = player.nodes * 8
        let report = (p.sideToMove == Color.white ? white : black).run(p, game: keys, limits: limits)!
        var move = report.line[0]
        if player.random && (report.mateIn ?? 0) <= 0 { move = legal.randomElement(using: &rng)! }

        let score = p.sideToMove == Color.white ? report.score : -report.score
        if !p.isCheck && !move.isCapture && !move.isPromotion && abs(score) < 1500 { record(Sample(fen: p.fen, score: score)) }
        decided = abs(score) >= 1500 ? decided + (score > 0 ? 1 : -1) : 0
        if abs(decided) >= 6 && report.mateIn == nil { return decided > 0 ? 1 : 0 }
        keys.append(p.key)
        p.make(move)
    }
}

/// Runs `count` jobs on all cores. Each worker gets its own state from `setup`.
func parallel<W, R: Sendable>(_ count: Int, setup: @Sendable () -> W, job: @Sendable (W, Int) -> R, done: @Sendable (Int) -> Void = { _ in }) -> [R] {
    let lock = NSLock()
    nonisolated(unsafe) var results = [R?](repeating: nil, count: count)
    nonisolated(unsafe) var next = 0
    nonisolated(unsafe) var finished = 0
    let workers = max(1, min(count, ProcessInfo.processInfo.activeProcessorCount))
    DispatchQueue.concurrentPerform(iterations: workers) { _ in
        let state = setup()
        while true {
            let i: Int = lock.withLock { next += 1; return next - 1 }
            if i >= count { return }
            let r = job(state, i)
            lock.withLock {
                results[i] = r
                finished += 1
                done(finished)
            }
        }
    }
    return results.map { $0! }
}

/// The outcome of a match as an Elo difference with its 95% margin. Games come in pairs
/// from the same opening with colors swapped; counting pairs, not games, takes the
/// opening's own advantage out of the margin.
struct Match {
    var wins = 0, draws = 0, losses = 0
    var pairs: [Double] = []

    mutating func add(_ a: Result, _ b: Result) {
        for r in [a, b] {
            if r == 1 { wins += 1 } else if r == 0 { losses += 1 } else { draws += 1 }
        }
        pairs.append((a + b) / 2)
    }

    var score: Double { pairs.reduce(0, +) / Double(max(1, pairs.count)) }
    var margin: Double {
        let m = score, n = Double(max(1, pairs.count))
        return 1.96 * (pairs.reduce(0) { $0 + ($1 - m) * ($1 - m) } / n / n).squareRoot()
    }

    static func elo(_ s: Double) -> Double { -400 * log10(1 / min(max(s, 1e-4), 1 - 1e-4) - 1) }

    var description: String {
        let elo = Match.elo(score), half = (Match.elo(score + margin) - Match.elo(score - margin)) / 2
        return String(format: "+%d =%d -%d  %.1f%%  %+.0f ± %.0f Elo", wins, draws, losses, score * 100, elo, half)
    }
}

func match(_ a: Player, _ b: Player, pairs: Int, seed: UInt64) -> Match {
    let results = parallel(pairs, setup: {
        (a.search(megabytes: 8), b.search(megabytes: 8), Search(megabytes: 1))
    }, job: { (w: (Search, Search, Search), i: Int) -> (Double, Double) in
        var rng = SplitMix(seed: seed &+ UInt64(i) &* 7919)
        var opening = randomOpening(&rng, judge: w.2, plies: 8)
        while opening == nil { opening = randomOpening(&rng, judge: w.2, plies: 8) }
        let (p, keys) = opening!
        let first = play(p, keys, white: w.0, black: w.1, players: (a, b), rng: &rng)
        let second = play(p, keys, white: w.1, black: w.0, players: (b, a), rng: &rng)
        return (first, 1 - second)
    })
    var m = Match()
    for (x, y) in results { m.add(x, y) }
    return m
}
