"""Write the table of match-win chances the search scores its rollouts with (``lib/agents/match_chance_table.dart``).

The chances follow from the round results of the bot's own games (``win_table``). A new bot barely moves them.

  rl/.venv/bin/python -m rl.value.match_chance --records='rl/outputs/belief/search/*.games.jsonl.xz'
"""

from __future__ import annotations

import argparse
import json
import lzma
from pathlib import Path

import torch

from rl.ppo.match_value import LOW, STEP, TARGET, win_table

HEADER = """/// The chance of winning a match to 1000, in 1/10000, at our total (rows)
/// and theirs (columns), from -500 to 1000 in steps of 50; the last one is
/// just below 1000. Written by rl/value/match_chance.py.
const matchChanceTable = '''
"""


def main() -> None:
    """Read the records, write the table."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--records", required=True, help="glob of *.games.jsonl.xz")
    p.add_argument("--output", type=Path, default=Path("lib/agents/match_chance_table.dart"))
    args = p.parse_args()
    results = []
    for path in sorted(Path().glob(args.records)):
        with lzma.open(path, "rt") as lines:
            results += [json.loads(line)["result"] for line in lines if '"game_record"' in line]
    table = win_table(torch.tensor(results))
    at = [(min(total, TARGET - STEP) - LOW) // STEP for total in range(-500, TARGET + 1, 50)]
    rows = [" ".join(f"{round(float(table[i, j]) * 10000)}" for j in at) for i in at]
    args.output.write_text(HEADER + "\n".join(rows) + "''';\n")
    print(f"{args.output}: {len(results)} rounds")


if __name__ == "__main__":
    main()
