import Dispatch
import Foundation
import Luft
import Synchronization

/// The Universal Chess Interface: commands as lines of text, read while the search runs
/// on its own queue so that "stop" gets through.
final class UCI {
    private var position = Position.start
    private var keys: [UInt64] = []
    private let search = Search()
    private let queue = DispatchQueue(label: "search", qos: .userInitiated)
    private let stop = Flag()
    private var overhead = 30

    private final class Flag: Sendable {
        let value = Atomic(false)
    }

    private func say(_ s: String) { print(s) }

    /// Waits for a running search, which must have been told to stop.
    private func settle() {
        stop.value.store(true, ordering: .relaxed)
        queue.sync {}
    }

    /// Standard input ended: let a search with a limit finish.
    func finish() { queue.sync {} }

    /// Returns false when the program should end.
    func handle(_ line: String) -> Bool {
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        switch words.first ?? "" {
        case "uci":
            say("id name Luft 1.0\nid author servanklc93-cmd")
            say("option name Hash type spin default 16 min 1 max 4096")
            say("option name Move Overhead type spin default 30 min 0 max 5000")
            say("option name Clear Hash type button")
            say("uciok")
        case "isready": say("readyok")
        case "ucinewgame":
            settle()
            search.newGame()
        case "setoption": setOption(words)
        case "position":
            settle()
            setPosition(Array(words.dropFirst()))
        case "go": go(Array(words.dropFirst()))
        case "stop": stop.value.store(true, ordering: .relaxed)
        case "quit":
            settle()
            return false
        case "d": say("\(drawing)\nfen \(position.fen)")
        case "eval":
            settle()
            say("\(search.evaluate(position)) centipawns for the side to move")
        case "": break
        default: say("info string unknown command \(words[0].prefix(40))")
        }
        return true
    }

    private var drawing: String {
        (0..<8).reversed().map { r in
            (0..<8).map { f in
                position.piece(at: r * 8 + f).map { String(Array($0.color == 0 ? "PNBRQK" : "pnbrqk")[$0.piece]) } ?? "."
            }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    private func setOption(_ words: [String]) {
        guard let v = words.firstIndex(of: "value") ?? Optional(words.count), words.count > 2 else { return }
        let name = words[2..<max(2, v)].joined(separator: " ").lowercased()
        let value = v + 1 < words.count ? Int(words[v + 1]) : nil
        switch name {
        case "hash":
            settle()
            if let value { search.resize(megabytes: min(max(value, 1), 4096)) }
        case "move overhead": if let value { overhead = min(max(value, 0), 5000) }
        case "clear hash":
            settle()
            search.newGame()
        default: say("info string unknown option \(name.prefix(40))")
        }
    }

    private func setPosition(_ words: [String]) {
        let split = words.firstIndex(of: "moves") ?? words.count
        do {
            var p: Position
            if words.first == "startpos" {
                p = .start
            } else if words.first == "fen" {
                p = try Position(fen: words[1..<max(1, split)].joined(separator: " "))
            } else {
                return say("info string position needs startpos or fen")
            }
            var keys: [UInt64] = []
            for w in words.dropFirst(split + 1) {
                guard let m = p.move(uci: w) else { return say("info string illegal move \(w.prefix(10))") }
                keys.append(p.key)
                p.make(m)
            }
            position = p
            self.keys = keys
        } catch {
            say("info string \(error)")
        }
    }

    private func go(_ words: [String]) {
        settle()
        func number(_ name: String) -> Int? {
            guard let i = words.firstIndex(of: name), i + 1 < words.count, let n = Int(words[i + 1]) else { return nil }
            return min(max(n, 0), 1 << 40)
        }
        if let depth = number("perft") { return divide(min(depth, 10)) }
        var limits = Limits()
        let white = position.sideToMove == Color.white
        if let time = number(white ? "wtime" : "btime") {
            limits = .clock(remaining: time, increment: number(white ? "winc" : "binc") ?? 0, movesToGo: number("movestogo").map { max($0, 1) }, overhead: overhead)
        } else if let time = number("movetime") {
            limits.hardTime = max(1, time - min(overhead, time / 2))
        }
        if let depth = number("depth") { limits.depth = max(1, depth) }
        if let nodes = number("nodes") { limits.nodes = max(1, nodes) }
        let infinite = words.contains("infinite")

        stop.value.store(false, ordering: .relaxed)
        // only the queue uses the search until settle() has waited for it
        nonisolated(unsafe) let search = self.search
        queue.async { [position, keys, stop, limits] in
            let result = search.run(position, game: keys, limits: limits, shouldStop: { stop.value.load(ordering: .relaxed) }) { r in
                let score = r.mateIn.map { "mate \($0)" } ?? "cp \(r.score)"
                let speed = r.nodes * 1000 / max(1, r.milliseconds)
                print("info depth \(r.depth) seldepth \(r.deepest) score \(score) nodes \(r.nodes) nps \(speed) hashfull \(r.fill) time \(r.milliseconds) pv \(r.line.map(\.uci).joined(separator: " "))")
            }
            // "infinite" promises no answer before "stop", even if the search is done
            while infinite && !stop.value.load(ordering: .relaxed) { usleep(1000) }
            print("bestmove \(result?.line.first?.uci ?? "0000")")
        }
    }

    private func divide(_ depth: Int) {
        var total = 0
        let start = Date()
        for m in position.legalMoves where depth > 0 {
            var next = position
            next.make(m)
            let n = next.perft(depth - 1)
            say("\(m.uci): \(n)")
            total += n
        }
        say("\n\(depth == 0 ? 1 : total) positions in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }
}
