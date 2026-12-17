import Dispatch
import Foundation
import Luft

setvbuf(stdout, nil, _IOLBF, 0)

if CommandLine.arguments.dropFirst().first == "bench" {
    bench()
} else if CommandLine.arguments.count > 1 {
    print("usage: luft          speak UCI on standard input\n       luft bench    search a fixed set of positions and report the speed")
    exit(CommandLine.arguments.contains("--help") ? 0 : 1)
} else {
    let engine = UCI()
    while let line = readLine(), engine.handle(line) {}
    engine.finish()
}
