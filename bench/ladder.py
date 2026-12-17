"""Measures luft's strength against Stockfish held back to given Elo ratings.

    pip install chess
    python bench/ladder.py --stockfish /usr/games/stockfish --levels 2200,2500,2800 --games 100

Both sides get the same clock. Every opening is played twice with colors swapped.
"""

import argparse
import math
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import chess
import chess.engine

LUFT = str(Path(__file__).resolve().parent.parent / ".build" / "release" / "luft")

# Common openings, a few moves deep, so that the games differ.
OPENINGS = [line.split() for line in """
e4 e5 Nf3 Nc6 Bb5 a6|e4 e5 Nf3 Nc6 Bc4 Bc5|e4 e5 Nf3 Nf6 Nxe5 d6|e4 e5 Nf3 Nc6 d4 exd4|e4 e5 Nc3 Nf6 f4 d5
e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6|e4 c5 Nf3 Nc6 d4 cxd4 Nxd4 Nf6|e4 c5 Nf3 e6 d4 cxd4 Nxd4 a6|e4 c5 c3 Nf6 e5 Nd5|e4 c5 Nc3 Nc6 g3 g6
e4 e6 d4 d5 Nc3 Bb4|e4 e6 d4 d5 Nd2 Nf6|e4 e6 d4 d5 e5 c5|e4 c6 d4 d5 e5 Bf5|e4 c6 d4 d5 Nc3 dxe4|e4 c6 d4 d5 exd5 cxd5
e4 d6 d4 Nf6 Nc3 g6|e4 g6 d4 Bg7 Nc3 d6|e4 d5 exd5 Qxd5 Nc3 Qa5|e4 Nf6 e5 Nd5 d4 d6
d4 d5 c4 e6 Nc3 Nf6|d4 d5 c4 c6 Nf3 Nf6|d4 d5 c4 dxc4 Nf3 Nf6|d4 d5 Nf3 Nf6 Bf4 c5|d4 d5 c4 e6 Nf3 c5
d4 Nf6 c4 g6 Nc3 Bg7|d4 Nf6 c4 g6 Nc3 d5|d4 Nf6 c4 e6 Nc3 Bb4|d4 Nf6 c4 e6 Nf3 b6|d4 Nf6 c4 c5 d5 e6
d4 Nf6 Bg5 Ne4 Bf4 d5|d4 f5 g3 Nf6 Bg2 e6|d4 e6 c4 f5 Nc3 Nf6|d4 Nf6 Nf3 g6 g3 Bg7|d4 d6 e4 Nf6 Nc3 e5
c4 e5 Nc3 Nf6 Nf3 Nc6|c4 c5 Nc3 Nc6 g3 g6|c4 Nf6 Nc3 e6 e4 d5|c4 e6 Nf3 d5 g3 Nf6|c4 g6 e4 Bg7 d4 d6
Nf3 d5 g3 Nf6 Bg2 c6|Nf3 Nf6 c4 g6 Nc3 d5|Nf3 c5 c4 Nc6 Nc3 e5|Nf3 d5 d4 Nf6 c4 e6|b3 e5 Bb2 Nc6 e3 d5
f4 d5 Nf3 Nf6 e3 g6|g3 d5 Bg2 Nf6 Nf3 c6|e4 e5 d4 exd4 Qxd4 Nc6|e4 e5 f4 exf4 Nf3 g5|e4 b6 d4 Bb7 Bd3 e6
""".replace("\n", "|").split("|") if line]


def play(job):
    opening, luft_is_white, level, args = job
    board = chess.Board()
    for san in opening:
        board.push_san(san)
    with chess.engine.SimpleEngine.popen_uci(LUFT) as luft, chess.engine.SimpleEngine.popen_uci(args.stockfish) as fish:
        luft.configure({"Hash": 64})
        fish.configure({"Hash": 64, "Threads": 1, "UCI_LimitStrength": True, "UCI_Elo": level})
        clocks = {chess.WHITE: args.seconds, chess.BLACK: args.seconds}
        while not board.is_game_over(claim_draw=True):
            side = board.turn
            engine = luft if (side == chess.WHITE) == luft_is_white else fish
            limit = chess.engine.Limit(white_clock=clocks[chess.WHITE], black_clock=clocks[chess.BLACK],
                                       white_inc=args.increment, black_inc=args.increment)
            started = time.perf_counter()
            move = engine.play(board, limit, game=job[0:2]).move
            clocks[side] -= time.perf_counter() - started
            if clocks[side] < 0:
                return (0.0 if engine is luft else 1.0), "time"
            clocks[side] += args.increment
            board.push(move)
    white = {"1-0": 1.0, "0-1": 0.0}.get(board.result(claim_draw=True), 0.5)
    return (white if luft_is_white else 1 - white), "rules"


def elo(score):
    score = min(max(score, 1e-3), 1 - 1e-3)
    return -400 * math.log10(1 / score - 1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--stockfish", default="stockfish")
    parser.add_argument("--levels", default="2200,2500,2800")
    parser.add_argument("--games", type=int, default=100)
    parser.add_argument("--seconds", type=float, default=10)
    parser.add_argument("--increment", type=float, default=0.1)
    parser.add_argument("--jobs", type=int, default=2)
    args = parser.parse_args()

    with chess.engine.SimpleEngine.popen_uci(args.stockfish) as fish:
        print(f"{fish.id['name']}, {args.seconds:g} s + {args.increment:g} s per move, {args.games} games per level\n")
    print("| opponent | won | drawn | lost | score | luft's rating |\n|---|---:|---:|---:|---:|---:|", flush=True)
    for level in map(int, args.levels.split(",")):
        jobs = [(OPENINGS[i // 2 % len(OPENINGS)], i % 2 == 0, level, args) for i in range(args.games)]
        with ThreadPoolExecutor(args.jobs) as pool:
            results = list(pool.map(play, jobs))
        points = [r for r, _ in results]
        pairs = [(a + b) / 2 for a, b in zip(points[::2], points[1::2])]
        mean = sum(pairs) / len(pairs)
        margin = 1.96 * math.sqrt(sum((p - mean) ** 2 for p in pairs)) / len(pairs)
        half = (elo(mean + margin) - elo(mean - margin)) / 2
        lost_on_time = sum(1 for r, why in results if why == "time" and r == 0)
        note = f" ({lost_on_time} on time)" if lost_on_time else ""
        print(f"| Stockfish at {level} | {points.count(1.0)} | {points.count(0.5)} | {points.count(0.0)}{note} "
              f"| {mean:.1%} | {level + elo(mean):.0f} ± {half:.0f} |", flush=True)


if __name__ == "__main__":
    main()
