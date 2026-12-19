import Foundation
#if canImport(Glibc)
@preconcurrency import Glibc // its stdout is a global variable
#endif
import Luft

setvbuf(stdout, nil, _IOLBF, 0)

struct LabError: Error, CustomStringConvertible { let description: String }

let usage = """
    usage: luft-lab learn <folder> [--generations n] [--games n] [--nodes n]
           luft-lab fit <folder> <generations, as 3,4,5> [--epochs n] [--trust 0..1]
           luft-lab match <weights a> <weights b> [--pairs n] [--nodes n]
           luft-lab ablate [--pairs n] [--nodes n]      play without each technique in turn
           luft-lab ladder <folder> [--pairs n] [--nodes n]   each generation against the one before
           luft-lab worth <folder> <generation>          what each piece is worth, on real positions
           luft-lab install <weights>

    Weights are a file, "zero" or "built-in".
    """

func run() throws {
    var arguments = Array(CommandLine.arguments.dropFirst()), options: [String: Double] = [:], plain: [String] = []
    while !arguments.isEmpty {
        let a = arguments.removeFirst()
        if a.hasPrefix("--"), let v = arguments.first.flatMap(Double.init) {
            options[a] = v
            arguments.removeFirst()
        } else {
            plain.append(a)
        }
    }
    func option(_ name: String, _ fallback: Int) -> Int { options[name].map { Int($0) } ?? fallback }
    func network(_ s: String) throws -> Network {
        s == "zero" ? Network([]) : s == "built-in" ? Network() : Network(try readWeights(URL(fileURLWithPath: s)))
    }
    switch (plain.first ?? "", plain.count) {
    case ("learn", 2):
        try learn(folder: URL(fileURLWithPath: plain[1]), generations: option("--generations", 8), games: option("--games", 4000),
                  nodes: option("--nodes", 3000), seed: UInt64(option("--seed", 2026)))
    case ("fit", 3):
        let folder = URL(fileURLWithPath: plain[1])
        let files = plain[2].split(separator: ",").map { folder.appendingPathComponent("games-\($0).txt") }
        let set = try TrainingSet.load(files, trust: options["--trust"] ?? 0.7)
        print("\(set.count) positions")
        let (w, loss) = fit(set, start: [], epochs: option("--epochs", 40), log: true)
        try writeWeights(rounded(w), to: folder.appendingPathComponent("weights-fit.txt"))
        print(String(format: "loss %.5f", loss), (0..<5).map { "\(pieceValue(rounded(w), $0, endgame: false))/\(pieceValue(rounded(w), $0, endgame: true))" })
    case ("match", 3):
        let nodes = option("--nodes", 10_000)
        let m = match(Player(network: try network(plain[1]), nodes: nodes), Player(network: try network(plain[2]), nodes: nodes),
                      pairs: option("--pairs", 200), seed: UInt64(option("--seed", 99)))
        print(m.description)
    case ("ablate", 1):
        let full = Player(network: Network(), nodes: option("--nodes", 20_000))
        for (name, technique) in Techniques.names.dropFirst(option("--skip", 0)) {
            var without = full
            without.uses.remove(technique)
            print(name, match(without, full, pairs: option("--pairs", 200), seed: 5).description)
        }
    case ("ladder", 2):
        let folder = URL(fileURLWithPath: plain[1]), nodes = option("--nodes", 10_000)
        var before = Player(network: Network([]), nodes: nodes), g = 0
        while let w = try? readWeights(folder.appendingPathComponent("weights-\(g).txt")), !w.isEmpty {
            let now = Player(network: Network(w), nodes: nodes)
            print("\(g) against \(g == 0 ? "zero" : "\(g - 1)"):", match(now, before, pairs: option("--pairs", 200), seed: UInt64(g)).description)
            before = now
            g += 1
        }
    case ("worth", 3):
        // how far the evaluation falls when one piece is taken off the board
        let folder = URL(fileURLWithPath: plain[1])
        let fens = try String(contentsOf: folder.appendingPathComponent("games-\(plain[2]).txt"), encoding: .utf8).split(separator: "\n").enumerated()
            .filter { $0.offset % 101 == 0 }.prefix(4000).map { String($0.element.split(separator: ";")[0]) }
        var g = 0
        while let w = try? readWeights(folder.appendingPathComponent("weights-\(g).txt")), !w.isEmpty {
            print(pieceWorth(Search(megabytes: 1, network: Network(w)), fens).map(String.init).joined(separator: " "))
            g += 1
        }
    case ("install", 2):
        let w = try readWeights(URL(fileURLWithPath: plain[1]))
        guard w.count == Feature.count * 2 else { throw LabError(description: "expected \(Feature.count * 2) numbers, found \(w.count)") }
        var text = "// Written by `luft-lab install`. Middlegame and endgame values in turn, see Feature.\npublic let learnedWeights: [Int16] = [\n"
        for i in stride(from: 0, to: w.count, by: 16) { text += "    " + w[i..<min(w.count, i + 16)].map(String.init).joined(separator: ", ") + ",\n" }
        try (text + "]\n").write(toFile: "Sources/Luft/Weights.swift", atomically: true, encoding: .utf8)
    default:
        print(usage)
        exit(1)
    }
}

do { try run() } catch {
    FileHandle.standardError.write(Data("luft-lab: \(error)\n".utf8))
    exit(1)
}
