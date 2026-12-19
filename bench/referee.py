"""Checks luft against python-chess, an independent implementation of the rules.

    pip install chess
    swift build -c release
    python bench/referee.py [--games 50]

Random games compare the legal moves, and the position after each move, at every step.
Games of the engine against itself check that every move and every line it announces is
legal, and that it plays on until the game is over by the rules.
"""

import argparse
import random
import signal
import subprocess
from pathlib import Path

import chess

LUFT = Path(__file__).resolve().parent.parent / ".build" / "release" / "luft"


class Engine:
    def __init__(self):
        self.p = subprocess.Popen([LUFT], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
        self.ask("uci", "uciok")

    def ask(self, command, until):
        self.p.stdin.write(command + "\n")
        out = []
        while True:
            line = self.p.stdout.readline()
            if not line:
                raise RuntimeError(f"luft died after {command!r}")
            out.append(line.strip())
            if line.startswith(until):
                return out


def same_rules(engine, games, rng):
    positions = 0
    for _ in range(games):
        board = chess.Board()
        while not board.is_game_over(claim_draw=True) and board.fullmove_number < 150:
            history = " ".join(m.uci() for m in board.move_stack)
            out = engine.ask(f"position startpos moves {history}\nd\ngo perft 1", "")
            # read up to the line that ends perft
            while " positions in " not in out[-1]:
                out.append(engine.p.stdout.readline().strip())
            fen = next(line[4:] for line in out if line.startswith("fen "))
            assert fen == board.fen(en_passant="legal"), (fen, board.fen())
            moves = {line.split(":")[0] for line in out if line.endswith(": 1")}
            assert moves == {m.uci() for m in board.legal_moves}, board.fen()
            positions += 1
            board.push(rng.choice(list(board.legal_moves)))
    print(f"rules: {positions} positions in {games} random games agree", flush=True)


def own_games(engine, games, rng):
    moves, results = 0, {}
    for _ in range(games):
        engine.p.stdin.write("ucinewgame\n")
        board = chess.Board()
        for _ in range(6):
            board.push(rng.choice(list(board.legal_moves)))
        while not board.is_game_over(claim_draw=False) and not board.is_repetition(3) and not board.is_fifty_moves():
            start = board.root().fen()
            history = " ".join(m.uci() for m in board.move_stack)
            out = engine.ask(f"position fen {start} moves {history}\ngo nodes 5000", "bestmove")
            for line in out:
                if line.startswith("info depth"):
                    line_board = board.copy(stack=False)
                    for uci in line.split(" pv ")[1].split():
                        line_board.push(line_board.parse_uci(uci))  # raises if illegal
            board.push(board.parse_uci(out[-1].split()[1]))
            moves += 1
        outcome = board.result(claim_draw=True)
        results[outcome] = results.get(outcome, 0) + 1
    print(f"play: {moves} moves in {games} games, all legal; {results}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--games", type=int, default=50)
    parser.add_argument("--seed", type=int, default=1)
    args = parser.parse_args()
    signal.alarm(900)  # an engine that stops answering must not hang the build
    engine, rng = Engine(), random.Random(args.seed)
    same_rules(engine, args.games, rng)
    own_games(engine, args.games, rng)


if __name__ == "__main__":
    main()
