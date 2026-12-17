"""Writes site/learned.json from the weights of every generation.

    python bench/site_data.py lab/main lab/main/weights-9.txt
"""

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
folder, final = Path(sys.argv[1]), Path(sys.argv[2])


def squares(path):
    w = list(map(int, path.read_text().split()))
    return [[[w[(p * 64 + s) * 2 + stage] for s in range(64)] for stage in (0, 1)] for p in range(6)]


last = len(list(folder.glob("weights-[0-9]*.txt"))) - 1
worth = subprocess.run([ROOT / ".build/release/luft-lab", "worth", folder, str(last)], check=True, capture_output=True, text=True).stdout
generations = [list(map(int, line.split())) for line in worth.splitlines()]
(ROOT / "site" / "learned.json").write_text(json.dumps({"generations": generations, "squares": squares(final)}, separators=(",", ":")))
print(generations)
