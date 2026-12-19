# luft

[![tests](https://github.com/servanklc93-cmd/luft/actions/workflows/tests.yml/badge.svg)](https://github.com/servanklc93-cmd/luft/actions/workflows/tests.yml)

**A chess engine in Swift that was told the rules and nothing else. It learned what a queen is worth by playing against itself.**

[**Play against it in your browser**](https://servanklc93-cmd.github.io/luft/). The same Swift code runs there as WebAssembly.

Or on your machine, in any chess program that speaks UCI (Cute Chess, En Croissant, Arena, …):

```bash
git clone https://github.com/servanklc93-cmd/luft && cd luft
swift build -c release        # macOS 15 or Linux, Swift 6
.build/release/luft           # point your chess program here
```

*Luft*, German for air, is what chess players call an escape square for the castled king.

## What it learned

Most engines of this kind start from numbers a human chose: a pawn is 100, a
knight 320, and so on. luft starts from zeros. In generation 0 it plays random
moves, unless it sees a forced mate. A logistic regression then asks which
features of a position went along with winning, and generation 1 plays with the
answer. Ten generations of 5,000 games later, on a laptop in about two hours:

| generation | pawn | knight | bishop | rook | queen | against the one before |
|---|---:|---:|---:|---:|---:|---:|
| 0 | 21 | 31 | 31 | 53 | 160 | won 296 of 300 against zeros |
| 1 | 46 | 113 | 133 | 211 | 324 | won 297 of 300 |
| 2 | 71 | 206 | 220 | 292 | 503 | +191 ± 40 Elo |
| 3 | 80 | 240 | 252 | 335 | 591 | +67 ± 33 |
| 4 | 85 | 264 | 279 | 373 | 661 | +48 ± 27 |
| 5 | 94 | 291 | 307 | 406 | 714 | −6 ± 31 |
| 6 | 98 | 304 | 323 | 429 | 768 | +24 ± 29 |
| 7 | 105 | 314 | 333 | 445 | 800 | +30 ± 30 |
| 8 | 108 | 318 | 337 | 441 | 811 | −17 ± 28 |
| 9 | 114 | 333 | 352 | 463 | 834 | +1 ± 29 |

After generation 7 it stops getting stronger: this is as far as these features go.
(300 games per match, 8,000 positions per move, 95% margins.)

Random games are enough to find that the queen is the strongest piece and the
pawn the weakest. After that come the things beginners are taught: bishops are
worth a little more than knights, two bishops are better than one, rooks belong
on open files, and a passed pawn on the seventh rank is worth more than a
second pawn.

The values are the average drop in luft's judgment when the piece is taken off
real positions. 100 ahead means an expected score of 64%. They are not simply
read from the weights: much of a knight's worth is in where it stands and how
far it can move, and those are separate features.

**What a human did decide** is which features to count. There are 556: every
piece on every square, how many squares it can go to, passed, isolated and
doubled pawns, attacks around the king, and a few more. Each has a weight for the
middlegame and one for the endgame. The search is also written by hand.

```bash
swift run -c release luft-lab learn lab/mine --generations 10    # do it again
swift run -c release luft-lab match lab/mine/weights-9.txt built-in
```

## How strong is it?

[`bench/ladder.py`](bench/ladder.py) plays it against Stockfish held back to fixed
ratings, both sides on the same clock, every opening twice with colors swapped. The
[strength workflow](.github/workflows/strength.yml) runs that match on GitHub's
machines, so the numbers don't depend on anyone's laptop.

| opponent | won | drawn | lost | score | luft's rating |
|---|---:|---:|---:|---:|---:|
| Stockfish at 2000 | 95 | 3 | 2 | 96.5% | 2576 ± 250 |
| Stockfish at 2300 | 94 | 2 | 4 | 95.0% | 2812 ± 347 |
| Stockfish at 2600 | 57 | 25 | 18 | 69.5% | 2743 ± 58 |

Stockfish 16, 10 seconds per side plus 0.1 per move, 100 games per level, one
thread each. Only the last row says much: the first two matches were too
one-sided to measure anything but "far above". So luft plays at about **2740 on
Stockfish's scale** at this speed. That scale is Stockfish's own estimate of how
its weakened play compares with other engines. It is not a rating from human
tournaments, and a different clock would give a different number.

## Is it right?

A chess engine with a bug still plays chess, only worse. So every part is
checked against something that can't be wrong in the same way.

- **Moves.** The number of positions reachable in *n* moves is known for many
  starting points. luft's counts agree with the published ones for all six
  standard test positions, 600 million positions in total, in two seconds.
- **Rules.** [`bench/referee.py`](bench/referee.py) plays random games next to
  [python-chess](https://python-chess.readthedocs.io/) and compares the legal
  moves and the whole position after every move. It also referees luft's games
  against itself.
- **Search.** With its shortcuts switched off, the search must return exactly the
  value of a plain minimax that looks at everything. Mates must be the shortest
  ones, proven by trying every line.
- **Trades.** The fast calculation of who wins a series of captures on one square
  must equal the slow one, on over 100,000 moves.
- **Evaluation.** A position and its mirror image with colors swapped must be worth
  the same. Training and playing run the same code, so they can't disagree about
  what a feature is.
- **Broken code.** A mutation test breaks the engine on purpose in 48 ways, such as
  a wrong castling right or a forgotten pin. The tests notice 47. The last one only
  makes it weaker: it skips the second look at a move that did better than expected.

Two bugs these tests found were the kind that loses games quietly. The clock was
ignored at the start of every new search depth, so a search could run past its time.
And the engine missed a mate in two, because a shortcut assumes that passing is
never better than moving. In *zugzwang* it is.

## How it works

- **Board.** Twelve sets of squares, each a 64-bit number. A position is a plain
  160-byte value: making a move changes a copy, and there is no code to undo one.
  Rook and bishop moves come from arithmetic instead of large tables: subtracting
  the piece from the occupied squares of its line borrows exactly up to the first
  blocker ("hyperbola quintessence").
- **Legal moves only.** Checks and pins are worked out first, so no move has to be
  tried and rejected.
- **Search.** Alpha-beta, deepened step by step, about 2.7 million positions per
  second on one core of an Apple M3. A table remembers positions, captures that
  lose material are skipped, and late moves get a shallower look first. Below the
  last move, captures are followed until the position is quiet.
- **What each idea is worth.** Playing without it, against the full engine, at 15,000
  positions per move:

  | without | Elo |
  |---|---:|
  | trying first the quiet moves that did well before | −536 ± 68 |
  | the table of positions already seen | −300 ± 35 |
  | giving up on hopeless moves early | −121 ± 26 |
  | a shallower first look at late moves | −55 ± 26 |
  | skipping captures that lose material | −51 ± 28 |
  | one move deeper when in check | −21 ± 25 |
  | passing the turn to test a position | −10 ± 23 |
  | a deeper look at a move with no alternative | +3 ± 25 |

  The last three can't be told from zero at this speed (400 games each, 95% margins).
  They are kept because they are standard and cost little, not because this table
  shows they help.

- **Learning.** The lab plays games on all cores and keeps the quiet positions. The
  target is 70% the game's result and 30% what the search thought. Adam fits the
  1,112 weights in under a minute.

## Safety

UCI commands and positions are input, possibly from another program or a web page.
Positions the engine can't play are refused with a reason: two kings, pawns on the
last rank, or more pieces than promotions allow, which could otherwise overflow the
move list. A fuzzer fed 300 sessions of broken commands, and the engine answered
every one. The page loads nothing from other sites and sends nothing anywhere.

## Development

```bash
swift test -c release -Xswiftc -enable-testing   # a few seconds
swift run -c release luft bench                  # fixed node count: changes only when the search does
LUFT_WEB=1 swift build -c release --swift-sdk <wasm sdk> --product luft-web
```

## License

MIT
