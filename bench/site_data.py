"""Writes site/learned.json from the weights of every generation.

python bench/site_data.py lab/main lab/main/weights-9.txt
"""

import json
import sys
from pathlib import Path

folder, final = Path(sys.argv[1]), Path(sys.argv[2])


def squares(path):
    w = list(map(int, path.read_text().split()))
    return [[[w[(p * 64 + s) * 2 + stage] for s in range(64)] for stage in (0, 1)] for p in range(6)]


def value(tables, p):
    t = tables[p][1]
    used = t[8:56] if p == 0 else t
    return round(sum(used) / len(used))


files = sorted(folder.glob("weights-[0-9]*.txt"), key=lambda f: int(f.stem.split("-")[1]))
generations = [[value(squares(f), p) for p in range(5)] for f in files]
last = squares(final)
out = Path(__file__).resolve().parent.parent / "site" / "learned.json"
out.write_text(json.dumps({"generations": generations, "squares": last}, separators=(",", ":")))
print(generations)
