/// When to stop. The search always finishes at least depth 1, so there is always a move.
public struct Limits: Sendable {
    public var depth = Search.maxDepth
    /// Stop at once after this many nodes.
    public var nodes = Int.max
    /// Don't start another iteration after this many nodes.
    public var softNodes = Int.max
    /// Milliseconds: don't start another iteration, and stop at once.
    public var softTime = Int.max, hardTime = Int.max

    public init() {}

    /// Splits the clock over the rest of the game.
    public static func clock(remaining: Int, increment: Int, movesToGo: Int?, overhead: Int) -> Limits {
        var l = Limits()
        let left = max(1, remaining - overhead)
        let share = left / min(movesToGo ?? 25, 40) + increment * 3 / 4
        l.hardTime = max(1, min(left * 2 / 5, share * 4))
        if movesToGo == 1 { l.hardTime = max(1, left * 4 / 5) }
        l.softTime = max(1, min(share * 3 / 5, l.hardTime))
        return l
    }
}

public struct SearchReport: Sendable {
    public var depth = 0, deepest = 0, nodes = 0, milliseconds = 0, fill = 0
    /// Centipawns for the side to move.
    public var score = 0
    public var line: [Move] = []

    /// Full moves until mate, negative if being mated.
    public var mateIn: Int? {
        if score > Search.mateBound { return (Search.mate - score + 1) / 2 }
        if score < -Search.mateBound { return -(Search.mate + score + 1) / 2 }
        return nil
    }
}

/// The ideas that make the search faster than plain alpha-beta. Each can be switched off,
/// to measure what it is worth.
public struct Techniques: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Remembering positions, for their scores and their best moves.
    public static let table = Techniques(rawValue: 1)
    /// Trying the quiet moves first that did well before.
    public static let history = Techniques(rawValue: 2)
    /// Passing the turn, to see whether the position is good even then.
    public static let nullMove = Techniques(rawValue: 4)
    /// Searching late moves less deeply.
    public static let reductions = Techniques(rawValue: 8)
    /// Giving up on nodes and moves that are hopeless by a wide margin.
    public static let futility = Techniques(rawValue: 16)
    /// Skipping moves that lose material in the trade they start.
    public static let exchanges = Techniques(rawValue: 32)
    /// Looking deeper at a move far better than its alternatives.
    public static let singular = Techniques(rawValue: 64)
    /// Looking one move further when in check.
    public static let checks = Techniques(rawValue: 128)

    public static let all = Techniques(rawValue: 255)
    public static let names: [(String, Techniques)] = [
        ("table", .table), ("history", .history), ("null-move", .nullMove), ("reductions", .reductions),
        ("futility", .futility), ("exchanges", .exchanges), ("singular", .singular), ("checks", .checks),
    ]
}

/// Alpha-beta search with iterative deepening. One instance plays one side of one game
/// and is used by one thread at a time.
public final class Search {
    public static let mate = 30_000, mateBound = 29_000
    public static let maxDepth = 100
    static let maxPly = 128
    private static let infinity = 31_000
    private static let unknown = -32_000

    /// Turns off everything that skips or shortens lines, leaving plain alpha-beta. Its
    /// results are exact, so tests can compare them with minimax.
    var exact = false { didSet { if exact { uses = [] } } }

    public var uses = Techniques.all

    private var table: TranspositionTable
    private let network: Network
    private let clock = ContinuousClock()
    private var started: ContinuousClock.Instant
    private var limits = Limits()
    private var shouldStop: () -> Bool = { false }
    private var stopped = false
    /// Depth 1 is done.
    private var answered = false
    private var nodes = 0, deepest = 0

    private let moves: UnsafeMutablePointer<Move>
    private let order: UnsafeMutablePointer<Int32>
    /// The best line found from each ply.
    private let lines: UnsafeMutablePointer<Move>
    private let lineLength: UnsafeMutablePointer<Int>
    private let evals: UnsafeMutablePointer<Int>
    private let killers: UnsafeMutablePointer<Move>
    /// How well quiet moves did before, by color, from and to.
    private let history: UnsafeMutablePointer<Int16>
    /// The same, given the piece and target square of the move before.
    private let replies: UnsafeMutablePointer<Int16>
    private let played: UnsafeMutablePointer<Int>
    private let reductions: UnsafeMutablePointer<Int8>
    /// Keys of the game so far and of the line being searched.
    private var keys: [UInt64] = []

    public init(megabytes: Int = 16, network: Network = Network()) {
        table = TranspositionTable(megabytes: megabytes)
        self.network = network
        started = clock.now
        func make<T>(_ n: Int, _ zero: T) -> UnsafeMutablePointer<T> {
            let p = UnsafeMutablePointer<T>.allocate(capacity: n)
            p.initialize(repeating: zero, count: n)
            return p
        }
        let plies = Search.maxPly + 8
        moves = make(plies * MoveList.capacity, .none)
        order = make(plies * MoveList.capacity, 0)
        lines = make(plies * plies, .none)
        lineLength = make(plies, 0)
        evals = make(plies, 0)
        killers = make(plies * 2, .none)
        history = make(2 * 64 * 64, 0)
        replies = make(Search.replySlots * Search.replySlots, 0)
        played = make(plies, 0)
        reductions = make(64 * 64, 0)
        for d in 1..<64 {
            for n in 1..<64 { reductions[d * 64 + n] = Int8(0.8 + Search.ln(d) * Search.ln(n) / 2.3) }
        }
        keys.reserveCapacity(2048)
    }

    deinit {
        moves.deallocate()
        order.deallocate()
        lines.deallocate()
        lineLength.deallocate()
        evals.deallocate()
        killers.deallocate()
        history.deallocate()
        replies.deallocate()
        played.deallocate()
        reductions.deallocate()
    }

    private static let replySlots = 16 * 64

    /// Natural logarithm of a small integer, without the C library.
    private static func ln(_ n: Int) -> Double {
        // 2 atanh((x-1)/(x+1)) after taking out powers of two
        let k = Int.bitWidth - 1 - n.leadingZeroBitCount
        let x = Double(n) / Double(1 << k), t = (x - 1) / (x + 1)
        var sum = 0.0, power = t
        for i in stride(from: 1, to: 40, by: 2) { sum += power / Double(i); power *= t * t }
        return 2 * sum + Double(k) * 0.693_147_180_559_945_3
    }

    public func resize(megabytes: Int) { table = TranspositionTable(megabytes: megabytes) }

    /// Forgets everything learned in earlier games.
    public func newGame() {
        table.clear()
        history.update(repeating: 0, count: 2 * 64 * 64)
        replies.update(repeating: 0, count: Search.replySlots * Search.replySlots)
    }

    /// The static value of a position for the side to move.
    public func evaluate(_ p: Position) -> Int { p.evaluate(network.pointer) }

    private var elapsed: Int {
        let d = started.duration(to: clock.now).components
        return Int(d.seconds) * 1000 + Int(d.attoseconds / 1_000_000_000_000_000)
    }

    // MARK: Iterative deepening

    /// Finds the best move. `game` holds the keys of the earlier positions, so that
    /// repetitions count. Returns nil only if there is no legal move.
    public func run(_ position: Position, game: [UInt64] = [], limits: Limits = Limits(),
                    shouldStop: @escaping () -> Bool = { false }, report: (SearchReport) -> Void = { _ in }) -> SearchReport? {
        started = clock.now
        self.limits = limits
        self.shouldStop = shouldStop
        stopped = false
        answered = false
        nodes = 0
        table.newSearch()
        killers.update(repeating: .none, count: (Search.maxPly + 8) * 2)
        for i in 0..<(2 * 64 * 64) { history[i] /= 2 }
        // positions before the last capture or pawn move can't come back
        keys.removeAll(keepingCapacity: true)
        keys.append(contentsOf: game.suffix(Int(position.halfmoves)))

        let legal = position.legalMoves
        guard let first = legal.first else { return nil }
        var best = SearchReport(line: [first])
        var stable = 0

        for depth in 1...max(1, min(limits.depth, Search.maxDepth)) {
            deepest = 0
            // expect about the same score as before; if not, look again with a wider window
            var window = 25
            var alpha = -Search.infinity, beta = Search.infinity
            if depth >= 5 && !exact && abs(best.score) < Search.mateBound {
                alpha = best.score - window
                beta = best.score + window
            }
            var score = 0
            while true {
                score = negamax(position, alpha, beta, depth, 0, true)
                if stopped { break }
                if score <= alpha {
                    beta = (alpha + beta) / 2
                    alpha = max(score - window, -Search.infinity)
                } else if score >= beta {
                    beta = min(score + window, Search.infinity)
                } else {
                    break
                }
                window *= 3
                if window > 1000 { alpha = -Search.infinity; beta = Search.infinity }
            }
            // an unfinished iteration still counts if it completed its first move
            if stopped && lineLength[0] == 0 { break }
            let line = (0..<lineLength[0]).map { lines[$0] }
            if !line.isEmpty {
                stable = line[0] == best.line[0] ? stable + 1 : 0
                if stopped {
                    best.line = line
                } else {
                    best = SearchReport(depth: depth, deepest: deepest, score: score, line: line)
                }
            }
            best.nodes = nodes
            best.milliseconds = elapsed
            best.fill = table.fill
            if stopped { break }
            answered = true
            report(best)

            if legal.count == 1 && limits.softTime != Int.max { break }
            // a move that keeps being the best needs less time
            let soft = limits.softTime == Int.max ? Int.max : limits.softTime * max(60, 150 - 15 * stable) / 100
            if nodes >= limits.softNodes || elapsed >= soft || shouldStop() { break }
            if let m = best.mateIn, depth > 2 * abs(m) + 2, limits.softTime != Int.max || limits.softNodes != Int.max { break }
        }
        best.nodes = nodes
        best.milliseconds = elapsed
        return best
    }

    @inline(__always) private func enterNode(_ ply: Int) {
        nodes &+= 1
        if ply > deepest { deepest = ply }
        if nodes & 1023 == 0 || nodes >= limits.nodes { checkTime() }
    }

    private func checkTime() {
        // never before depth 1 has produced a move; it takes a fraction of a millisecond
        if !answered { return }
        if nodes >= limits.nodes || shouldStop() || (limits.hardTime != Int.max && elapsed >= limits.hardTime) { stopped = true }
    }

    /// The position occurred before. Once is enough: if a line repeats, it can repeat again.
    private func isRepetition(_ p: Position) -> Bool {
        let n = keys.count, back = min(n, Int(p.halfmoves))
        if back < 4 { return false }
        for i in stride(from: 4, through: back, by: 2) where keys[n - i] == p.key { return true }
        return false
    }

    // MARK: Alpha-beta

    private func negamax(_ p: Position, _ alphaIn: Int, _ betaIn: Int, _ depthIn: Int, _ ply: Int, _ mayPass: Bool, without excluded: Move = .none) -> Int {
        lineLength[ply] = 0
        var alpha = alphaIn, beta = betaIn, depth = depthIn
        let onMainLine = beta - alpha > 1
        let check = p.isCheck
        if check && uses.contains(.checks) { depth += 1 }
        if depth <= 0 { return exact ? evaluate(p) : quiesce(p, alpha, beta, ply) }
        enterNode(ply)
        if stopped { return 0 }

        if ply > 0 {
            if p.isInsufficient || isRepetition(p) { return 0 }
            if p.halfmoves >= 100 { return check && p.legalMoves.isEmpty ? -Search.mate + ply : 0 }
            if ply >= Search.maxPly { return evaluate(p) }
            // even mating here at once can't beat a shorter mate found elsewhere
            alpha = max(alpha, -Search.mate + ply)
            beta = min(beta, Search.mate - ply - 1)
            if alpha >= beta { return alpha }
        }

        let single = excluded != .none
        let entry = single || !uses.contains(.table) ? nil : table.probe(p.key)
        var entryScore = 0
        if let e = entry {
            entryScore = Search.fromTable(e.score, ply)
            if !onMainLine && e.depth >= depth && p.halfmoves < 90 {
                if e.bound == TranspositionTable.Bound.exact { return entryScore }
                if e.bound == TranspositionTable.Bound.lower && entryScore >= beta { return entryScore }
                if e.bound == TranspositionTable.Bound.upper && entryScore <= alpha { return entryScore }
            }
        }

        // MARK: prunings that look at the whole node
        let staticEval: Int
        if check {
            staticEval = Search.unknown
        } else if single {
            staticEval = evals[ply]
        } else {
            staticEval = entry.map { $0.eval == Search.unknown ? evaluate(p) : $0.eval } ?? evaluate(p)
        }
        evals[ply] = staticEval
        let improving = !check && ply >= 2 && evals[ply - 2] != Search.unknown && staticEval > evals[ply - 2]

        if !onMainLine && !check && !single && !exact && abs(beta) < Search.mateBound {
            // far above beta: a quiet move will hardly lose that much
            let futile = uses.contains(.futility)
            if futile && depth <= 7 && staticEval - 80 * (depth - (improving ? 1 : 0)) >= beta { return staticEval }
            // far below alpha: only captures could help
            if futile && depth <= 3 && staticEval + 250 * depth < alpha {
                let score = quiesce(p, alpha, beta, ply)
                if score <= alpha { return score }
            }
            // if even passing keeps the score above beta, a real move will too
            if mayPass && uses.contains(.nullMove) && depth >= 3 && staticEval >= beta && p.canAffordToPass {
                let reduction = 3 + depth / 4 + min(3, (staticEval - beta) / 200)
                var next = p
                next.makeNull()
                keys.append(p.key)
                played[ply] = 0
                let score = -negamax(next, -beta, -beta + 1, depth - reduction, ply + 1, false)
                keys.removeLast()
                if stopped { return 0 }
                if score >= beta { return abs(score) >= Search.mateBound ? beta : score }
            }
        }
        // without a remembered move the order is bad; a shallower search will supply one
        if entry == nil && depth >= 5 && uses.contains(.table) && !single { depth -= 1 }

        // MARK: moves
        var list = MoveList(moves + ply * MoveList.capacity)
        p.generate(&list)
        if list.count == 0 { return check ? -Search.mate + ply : 0 }
        let scores = order + ply * MoveList.capacity
        let remembered = entry?.move ?? .none
        let previous = ply > 0 ? played[ply - 1] : 0
        rate(p, list, scores, remembered, ply, previous)

        let us = p.sideToMove
        let startAlpha = alpha
        var best = -Search.infinity, bestMove = Move.none
        var searched = 0, quiets = 0
        keys.append(p.key)
        defer { keys.removeLast() }

        for i in 0..<list.count {
            let m = pick(list, scores, i)
            if m == excluded { continue }
            let quiet = !m.isTactical
            let record = quiet ? Int(history[us &* 4096 &+ Int(m.raw & 4095)]) + Int(replies[previous &* Search.replySlots &+ slot(p, m)]) : 0

            if ply > 0 && best > -Search.mateBound && !exact && !check {
                let futile = uses.contains(.futility), trades = uses.contains(.exchanges)
                if quiet {
                    // late quiet moves at low depth
                    if futile && depth <= 6 && quiets >= (3 + depth * depth) / (improving ? 1 : 2) { continue }
                    if futile && depth <= 6 && !onMainLine && staticEval + 100 + 90 * depth + record / 64 <= alpha { continue }
                    if futile && depth <= 4 && record < -3500 * depth { continue }
                    if trades && depth <= 6 && !p.exchange(m, gains: -50 * depth) { continue }
                } else if trades && depth <= 6 && scores[i] < 0 && !p.exchange(m, gains: -90 * depth) {
                    continue
                }
            }

            // one move far better than all others deserves a deeper look
            var extra = 0
            if uses.contains(.singular), let e = entry, m == remembered, ply > 0, depth >= 7, ply < 2 * depth + 20, e.depth >= depth - 3,
               e.bound != TranspositionTable.Bound.upper, abs(entryScore) < Search.mateBound {
                let target = entryScore - 2 * depth
                let saved = evals[ply]
                keys.removeLast()
                let score = negamax(p, target - 1, target, (depth - 1) / 2, ply, false, without: m)
                keys.append(p.key)
                evals[ply] = saved
                if stopped { return 0 }
                // the inner search used this ply's buffers: build them again
                list.count = 0
                p.generate(&list)
                rate(p, list, scores, remembered, ply, previous)
                _ = pick(list, scores, i)
                if score < target {
                    extra = 1
                } else if target >= beta {
                    return target
                }
            }

            var next = p
            next.make(m)
            played[ply] = slot(p, m)
            searched += 1
            if quiet { quiets += 1 }
            let deeper = depth - 1 + extra
            var score: Int
            if searched == 1 || exact {
                score = -negamax(next, -beta, -alpha, deeper, ply + 1, true)
            } else {
                // later moves are probably worse: show that with a cheap search first
                var reduction = 0
                if uses.contains(.reductions) && depth >= 3 && searched > (onMainLine ? 4 : 2) && (quiet || scores[i] < 0) {
                    reduction = Int(reductions[min(63, depth) * 64 + min(63, searched)])
                    if onMainLine { reduction -= 1 }
                    if !improving { reduction += 1 }
                    if check { reduction -= 1 }
                    if scores[i] >= Search.killerOrder { reduction -= 1 }
                    reduction -= record / 8000
                    reduction = max(0, min(reduction, deeper - 1))
                }
                score = -negamax(next, -alpha - 1, -alpha, deeper - reduction, ply + 1, true)
                if score > alpha && reduction > 0 { score = -negamax(next, -alpha - 1, -alpha, deeper, ply + 1, true) }
                if score > alpha && score < beta { score = -negamax(next, -beta, -alpha, deeper, ply + 1, true) }
            }
            if stopped { return 0 }

            if score > best {
                best = score
                if score > alpha {
                    alpha = score
                    bestMove = m
                    if !single { keepLine(m, ply) }
                    if score >= beta {
                        if quiet && uses.contains(.history) { reward(p, list, i, depth, ply, previous) }
                        break
                    }
                }
            }
        }
        if searched == 0 { return single ? alpha : (best > -Search.infinity ? best : alpha) }

        if !single && uses.contains(.table) {
            let bound = best >= beta ? TranspositionTable.Bound.lower : best > startAlpha ? TranspositionTable.Bound.exact : TranspositionTable.Bound.upper
            table.store(p.key, .init(move: bestMove, score: Search.toTable(best, ply), eval: staticEval, depth: depth, bound: bound))
        }
        return best
    }

    /// Follows captures until the position is calm, so that the evaluation is never asked
    /// in the middle of a trade. In check it tries every move.
    private func quiesce(_ p: Position, _ alphaIn: Int, _ beta: Int, _ ply: Int) -> Int {
        lineLength[ply] = 0
        enterNode(ply)
        if stopped { return 0 }
        if p.isInsufficient || p.halfmoves >= 100 || isRepetition(p) { return 0 }
        if ply >= Search.maxPly { return evaluate(p) }
        var alpha = alphaIn
        let check = p.isCheck

        let entry = uses.contains(.table) ? table.probe(p.key) : nil
        if let e = entry, beta - alpha == 1 {
            let score = Search.fromTable(e.score, ply)
            if e.bound == TranspositionTable.Bound.exact || (e.bound == TranspositionTable.Bound.lower && score >= beta)
                || (e.bound == TranspositionTable.Bound.upper && score <= alpha) { return score }
        }

        var best = -Search.infinity
        var stand = Search.unknown
        if !check {
            stand = entry.map { $0.eval == Search.unknown ? evaluate(p) : $0.eval } ?? evaluate(p)
            best = stand
            if best >= beta { return best }
            alpha = max(alpha, best)
        }

        var list = MoveList(moves + ply * MoveList.capacity)
        p.generate(&list, tacticalOnly: !check)
        if check && list.count == 0 { return -Search.mate + ply }
        let scores = order + ply * MoveList.capacity
        rate(p, list, scores, entry?.move ?? .none, ply, ply > 0 ? played[ply - 1] : 0)

        var bestMove = Move.none
        let startAlpha = alpha
        for i in 0..<list.count {
            let m = pick(list, scores, i)
            if best > -Search.mateBound {
                if scores[i] < 0 { break }
                // even winning this piece for free would not be enough
                if !check && !m.isPromotion && stand + 200 + Position.value(p.pieceType(at: m.to)) <= alpha { continue }
            }
            var next = p
            next.make(m)
            played[ply] = slot(p, m)
            keys.append(p.key)
            let score = -quiesce(next, -beta, -alpha, ply + 1)
            keys.removeLast()
            if stopped { return 0 }
            if score > best {
                best = score
                if score > alpha {
                    alpha = score
                    bestMove = m
                    keepLine(m, ply)
                    if score >= beta { break }
                }
            }
        }
        guard uses.contains(.table) else { return best }
        let bound = best >= beta ? TranspositionTable.Bound.lower : best > startAlpha ? TranspositionTable.Bound.exact : TranspositionTable.Bound.upper
        table.store(p.key, .init(move: bestMove, score: Search.toTable(best, ply), eval: stand, depth: 0, bound: bound))
        return best
    }

    // MARK: Move ordering

    private static let killerOrder: Int32 = 1_000_000

    @inline(__always) private func slot(_ p: Position, _ m: Move) -> Int {
        Int(p.board[m.from]) &* 64 &+ m.to
    }

    /// Order: the remembered move, good captures (biggest victim first), killers, quiet
    /// moves by how they did before, and last the captures that lose material.
    private func rate(_ p: Position, _ list: MoveList, _ scores: UnsafeMutablePointer<Int32>, _ remembered: Move, _ ply: Int, _ previous: Int) {
        let us = p.sideToMove
        let killer1 = killers[ply &* 2], killer2 = killers[ply &* 2 &+ 1]
        for i in 0..<list.count {
            let m = list.base[i]
            if m == remembered && remembered != .none {
                scores[i] = 10_000_000
            } else if m.isTactical {
                let victim = m.isEnPassant ? Piece.pawn : p.pieceType(at: m.to)
                var s = Position.value(victim) &* 16 &- p.pieceType(at: m.from)
                if m.isPromotion { s &+= m.promotion == Piece.queen ? 14_000 : -60_000 }
                scores[i] = Int32(truncatingIfNeeded: p.exchange(m, gains: 0) && s > -20_000 ? 2_000_000 &+ s : -2_000_000 &+ s)
            } else if m == killer1 {
                scores[i] = Search.killerOrder + 1
            } else if m == killer2 {
                scores[i] = Search.killerOrder
            } else {
                // kept above zero, which marks losing captures
                let h = Int(history[us &* 4096 &+ Int(m.raw & 4095)]) &+ Int(replies[previous &* Search.replySlots &+ slot(p, m)])
                scores[i] = Int32(truncatingIfNeeded: 100_000 &+ h)
            }
        }
    }

    /// Moves the best of the remaining moves to place i. Most nodes end after a move or
    /// two, so sorting them all would be wasted.
    @inline(__always) private func pick(_ list: MoveList, _ scores: UnsafeMutablePointer<Int32>, _ i: Int) -> Move {
        var top = i
        var j = i &+ 1
        while j < list.count {
            if scores[j] > scores[top] { top = j }
            j &+= 1
        }
        if top != i {
            let m = list.base[i], s = scores[i]
            list.base[i] = list.base[top]
            scores[i] = scores[top]
            list.base[top] = m
            scores[top] = s
        }
        return list.base[i]
    }

    /// A quiet move refuted the line before: try it earlier next time, and those that
    /// were tried before it later.
    private func reward(_ p: Position, _ list: MoveList, _ cut: Int, _ depth: Int, _ ply: Int, _ previous: Int) {
        let m = list.base[cut]
        if killers[ply * 2] != m {
            killers[ply * 2 + 1] = killers[ply * 2]
            killers[ply * 2] = m
        }
        let bonus = min(1800, 150 * depth)
        let us = p.sideToMove
        for i in 0...cut {
            let q = list.base[i]
            if q.isTactical { continue }
            Search.update(history + us * 4096 + Int(q.raw & 4095), i == cut ? bonus : -bonus)
            Search.update(replies + previous * Search.replySlots + slot(p, q), i == cut ? bonus : -bonus)
        }
    }

    /// Moves a value toward ±16384; the closer it is, the smaller the step.
    @inline(__always) private static func update(_ p: UnsafeMutablePointer<Int16>, _ bonus: Int) {
        let v = Int(p.pointee)
        p.pointee = Int16(truncatingIfNeeded: v + bonus - v * abs(bonus) / 16_384)
    }

    @inline(__always) private func keepLine(_ m: Move, _ ply: Int) {
        let width = Search.maxPly + 8
        let here = lines + ply * width, next = lines + (ply + 1) * width
        here[0] = m
        let n = min(lineLength[ply + 1], width - 1)
        for i in 0..<n { here[i + 1] = next[i] }
        lineLength[ply] = n + 1
    }

    /// The table counts mates from the stored position, the search from its root.
    private static func toTable(_ score: Int, _ ply: Int) -> Int {
        score > mateBound ? score + ply : score < -mateBound ? score - ply : score
    }

    private static func fromTable(_ score: Int, _ ply: Int) -> Int {
        score > mateBound ? score - ply : score < -mateBound ? score + ply : score
    }
}
