import Foundation
#if canImport(Glibc)
@preconcurrency import Glibc // its stdout is a global variable
#endif
import Luft

/// Positions as sparse feature vectors, ready for training.
struct TrainingSet {
    var features: [UInt16] = []
    var counts: [Int8] = []
    var starts: [Int] = [0]
    /// Share of the middlegame weights, 0 to 1.
    var phase: [Float] = []
    var target: [Float] = []

    var count: Int { phase.count }

    mutating func append(_ other: TrainingSet) {
        let base = features.count
        features += other.features
        counts += other.counts
        starts += other.starts.dropFirst().map { $0 + base }
        phase += other.phase
        target += other.target
    }

    /// Scores become expected results: 400 centipawns ahead means winning ten times as often.
    static func expectation(_ score: Double) -> Double { 1 / (1 + pow(10, -score / 400)) }

    /// Reads lines of "fen;score;result". The target mixes how the game ended, which is
    /// true but noisy, with what the search thought, which is steady but biased.
    static func load(_ files: [URL], trust: Double) throws -> TrainingSet {
        var all = TrainingSet()
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            let size = 20_000, chunks = (lines.count + size - 1) / size
            let parts = parallel(chunks, setup: {}, job: { (_: Void, c: Int) -> TrainingSet in
                var set = TrainingSet()
                for line in lines[(c * size)..<min(lines.count, (c + 1) * size)] {
                    let f = line.split(separator: ";")
                    guard f.count == 3, let score = Double(f[1]), let result = Double(f[2]), let p = try? Position(fen: String(f[0])) else { continue }
                    for (feature, count) in p.features {
                        set.features.append(UInt16(feature))
                        set.counts.append(Int8(count))
                    }
                    set.starts.append(set.features.count)
                    set.phase.append(Float(p.phase) / 24)
                    set.target.append(Float(trust * result + (1 - trust) * expectation(score)))
                }
                return set
            })
            for p in parts { all.append(p) }
        }
        return all
    }
}

/// Logistic regression with Adam. Returns the weights and the loss on positions held back.
func fit(_ set: TrainingSet, start: [Double], epochs: Int, log: Bool = false) -> (weights: [Double], loss: Double) {
    let n = Feature.count * 2
    var w = start.isEmpty ? [Double](repeating: 0, count: n) : start
    var m = [Double](repeating: 0, count: n), v = m
    // whole blocks of positions are held back: neighbors from one game resemble each other
    let block = 2000, blocks = (set.count + block - 1) / block
    let held = Set(stride(from: 5, to: blocks, by: 20))
    var training = (0..<blocks).filter { !held.contains($0) }
    if training.isEmpty { training = Array(0..<blocks) }
    var rng = SplitMix(seed: 1)
    let scale = Foundation.log(10.0) / 400
    var step = 0.0

    @Sendable func predict(_ i: Int, _ w: UnsafePointer<Double>) -> Double {
        var mg = 0.0, eg = 0.0
        for k in set.starts[i]..<set.starts[i + 1] {
            let f = Int(set.features[k]) * 2, c = Double(set.counts[k])
            mg += w[f] * c
            eg += w[f + 1] * c
        }
        let phase = Double(set.phase[i])
        return 1 / (1 + exp(-scale * (mg * phase + eg * (1 - phase))))
    }

    func loss(_ blocks: [Int]) -> Double {
        let parts = parallel(blocks.count, setup: {}, job: { [w] (_: Void, b: Int) -> (Double, Int) in
            var sum = 0.0
            let range = (blocks[b] * block)..<min(set.count, (blocks[b] + 1) * block)
            for i in range {
                let p = min(max(predict(i, w), 1e-9), 1 - 1e-9), t = Double(set.target[i])
                sum -= t * Foundation.log(p) + (1 - t) * Foundation.log(1 - p)
            }
            return (sum, range.count)
        })
        return parts.reduce(0) { $0 + $1.0 } / Double(max(1, parts.reduce(0) { $0 + $1.1 }))
    }

    let batch = 8
    for epoch in 0..<epochs {
        training.shuffle(using: &rng)
        let rate = 4.0 * pow(0.02, Double(epoch) / Double(max(1, epochs - 1)))
        for start in stride(from: 0, to: training.count, by: batch) {
            let chosen = Array(training[start..<min(training.count, start + batch)])
            let gradients = parallel(chosen.count, setup: {}, job: { [w] (_: Void, b: Int) -> [Double] in
                var g = [Double](repeating: 0, count: n)
                for i in (chosen[b] * block)..<min(set.count, (chosen[b] + 1) * block) {
                    let error = predict(i, w) - Double(set.target[i])
                    let phase = Double(set.phase[i])
                    for k in set.starts[i]..<set.starts[i + 1] {
                        let f = Int(set.features[k]) * 2, c = Double(set.counts[k])
                        g[f] += error * c * phase
                        g[f + 1] += error * c * (1 - phase)
                    }
                }
                return g
            })
            step += 1
            let size = Double(chosen.count * block)
            for j in 0..<n {
                var g = 0.0
                for part in gradients { g += part[j] }
                // a slight pull to zero settles features that are rare or redundant
                g = g / size + 2e-8 * w[j]
                m[j] = 0.9 * m[j] + 0.1 * g
                v[j] = 0.999 * v[j] + 0.001 * g * g
                w[j] -= rate * (m[j] / (1 - pow(0.9, step))) / ((v[j] / (1 - pow(0.999, step))).squareRoot() + 1e-8)
            }
        }
        if log && (epoch % 5 == 4 || epoch == epochs - 1) { print(String(format: "  epoch %d  loss %.5f", epoch + 1, loss(held.sorted()))) }
    }
    return (w, loss(held.isEmpty ? training : held.sorted()))
}

func rounded(_ w: [Double]) -> [Int16] { w.map { Int16(max(-32000, min(32000, $0.rounded()))) } }

/// What a piece is worth to these weights: the average over its squares.
func pieceValue(_ w: [Int16], _ piece: Int, endgame: Bool) -> Int {
    let squares = piece == 0 ? Array(8..<56) : Array(0..<64)
    return squares.reduce(0) { $0 + Int(w[(piece * 64 + $1) * 2 + (endgame ? 1 : 0)]) } / squares.count
}

/// The average loss of evaluation when a pawn, knight, bishop, rook or queen vanishes.
/// Unlike the plain average over squares it includes what the piece's activity is worth.
func pieceWorth(_ search: Search, _ fens: [String]) -> [Int] {
    var sum = [Int](repeating: 0, count: 5), count = sum
    for fen in fens {
        guard let p = try? Position(fen: fen) else { continue }
        let fields = fen.split(separator: " ", maxSplits: 1)
        let board = fields[0].flatMap { c in c.wholeNumberValue.map { [Character](repeating: "1", count: $0) } ?? [c] }
        for (i, c) in board.enumerated() {
            guard let piece = ["p", "n", "b", "r", "q"].firstIndex(of: c.lowercased()) else { continue }
            var without = board
            without[i] = "1"
            // only if it leaves no check behind and the side not to move is still safe
            guard let q = try? Position(fen: String(without) + " " + fields[1]), !q.isCheck else { continue }
            let own = c.isUppercase == (p.sideToMove == Color.white)
            sum[piece] += (search.evaluate(p) - search.evaluate(q)) * (own ? 1 : -1)
            count[piece] += 1
        }
    }
    return zip(sum, count).map { $0 / max(1, $1) }
}

/// Plays games against itself, learns from them, and again.
func learn(folder: URL, generations: Int, games: Int, nodes: Int, seed: UInt64) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func data(_ g: Int) -> URL { folder.appendingPathComponent("games-\(g).txt") }
    func weights(_ g: Int) -> URL { folder.appendingPathComponent("weights-\(g).txt") }

    var current = [Double]()
    var first = 0
    while FileManager.default.fileExists(atPath: weights(first).path) {
        current = try readWeights(weights(first)).map(Double.init)
        first += 1
    }
    for g in first..<max(first, generations) {
        let started = Date()
        let network = Network(g == 0 ? [] : rounded(current))
        let player = Player(network: network, nodes: g == 0 ? 500 : nodes, random: g == 0)
        let played = parallel(games, setup: { Search(megabytes: 8, network: network) }, job: { (s: Search, i: Int) -> (String, Double, Int) in
            var rng = SplitMix(seed: seed &+ UInt64(g) << 32 &+ UInt64(i) &* 104_729)
            let plies = 6 + Int(rng.next() % 5)
            var opening = randomOpening(&rng, judge: s, plies: plies)
            while opening == nil { opening = randomOpening(&rng, judge: s, plies: plies) }
            var samples: [Sample] = []
            let result = play(opening!.0, opening!.1, white: s, black: s, players: (player, player), rng: &rng) { samples.append($0) }
            let text = samples.map { "\($0.fen);\($0.score);\(result)\n" }.joined()
            return (text, result, samples.count)
        }, done: { n in
            if n % 500 == 0 { FileHandle.standardError.write(Data("\r  generation \(g): \(n)/\(games) games".utf8)) }
        })
        FileHandle.standardError.write(Data("\r\u{1B}[K".utf8))
        try played.map(\.0).joined().write(to: data(g), atomically: true, encoding: .utf8)
        let decisive = played.filter { $0.1 != 0.5 }.count

        // the last generations only: older games were played too badly to learn finer points
        let recent = (max(g < 3 ? 0 : 2, g - 2)...g).map(data)
        let set = try TrainingSet.load(g < 3 ? [data(g)] : recent, trust: g == 0 ? 1 : 0.7)
        let (w, loss) = fit(set, start: current, epochs: 20)
        current = w
        let r = rounded(w)
        try writeWeights(r, to: weights(g))
        let values = (0..<5).map { "\(pieceValue(r, $0, endgame: false))/\(pieceValue(r, $0, endgame: true))" }.joined(separator: " ")
        print(String(format: "generation %d: %d games (%d%% decisive), %d positions, loss %.4f, PNBRQ %@, %.0f s",
                     g, games, 100 * decisive / games, set.count, loss, values as NSString, Date().timeIntervalSince(started)))
        fflush(stdout)
    }
}

func readWeights(_ url: URL) throws -> [Int16] {
    try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { Int16($0) }
}

func writeWeights(_ w: [Int16], to url: URL) throws {
    try w.map(String.init).joined(separator: " ").write(to: url, atomically: true, encoding: .utf8)
}
