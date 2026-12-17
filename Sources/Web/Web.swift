import Luft

// The engine in a browser. JavaScript writes a command into the input buffer and calls
// `command`; answers are printed, and the page's tiny WASI layer collects them.
//
//   new                                       forget the last game
//   state <fen>;<moves>                       legal moves and the state of the game
//   go <milliseconds> <nodes> <fen>;<moves>   search, reporting every depth

private let capacity = 16_384
private nonisolated(unsafe) let input = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
private nonisolated(unsafe) let search = Search(megabytes: 32)

/// The position after the moves, and the keys of all positions before it.
private func read(_ text: Substring) -> (Position, [UInt64])? {
    let parts = text.split(separator: ";", omittingEmptySubsequences: false)
    guard parts.count == 2, var p = try? Position(fen: String(parts[0])) else { return nil }
    var keys: [UInt64] = []
    for w in parts[1].split(separator: " ") {
        guard let m = p.move(uci: String(w)) else { return nil }
        keys.append(p.key)
        p.make(m)
    }
    return (p, keys)
}

private func state(_ p: Position, _ keys: [UInt64]) -> String {
    let moves = p.legalMoves
    if moves.isEmpty { return p.isCheck ? "mate" : "stalemate" }
    if p.isInsufficient { return "material" }
    if p.halfmoves >= 100 { return "fifty" }
    if keys.suffix(Int(p.halfmoves)).filter({ $0 == p.key }).count >= 2 { return "repetition" }
    return p.isCheck ? "check" : "playing"
}

private func run(_ line: String) {
    let words = line.split(separator: " ", maxSplits: 1)
    let rest = words.count > 1 ? words[1] : ""
    switch words.first ?? "" {
    case "new": search.newGame()
    case "state":
        guard let (p, keys) = read(rest) else { return print("error") }
        print("state \(state(p, keys))")
        print("fen \(p.fen)")
        print("moves \(p.legalMoves.map(\.uci).joined(separator: " "))")
    case "go":
        let w = rest.split(separator: " ", maxSplits: 2)
        guard w.count == 3, let time = Int(w[0]), let nodes = Int(w[1]), let (p, keys) = read(w[2]) else { return print("error") }
        var limits = Limits()
        limits.hardTime = min(max(time, 1), 60_000)
        limits.softTime = limits.hardTime * 3 / 4
        if nodes > 0 { limits.nodes = nodes }
        let result = search.run(p, game: keys, limits: limits, report: { (r: SearchReport) in
            let score = r.mateIn.map { "mate \($0)" } ?? "cp \(r.score)"
            let line = r.line.map(\.uci).joined(separator: " ")
            print("info \(r.depth) \(r.nodes) \(r.milliseconds) \(score) \(line)")
        })
        print("bestmove \(result?.line.first?.uci ?? "0000")")
    default: print("error")
    }
}

#if arch(wasm32)
@_expose(wasm, "buffer") @_cdecl("buffer")
public func buffer() -> Int32 { Int32(Int(bitPattern: input)) }

@_expose(wasm, "command") @_cdecl("command")
public func command(_ length: Int32) {
    run(String(decoding: UnsafeBufferPointer(start: input, count: min(max(Int(length), 0), capacity)), as: UTF8.self))
}
#endif
