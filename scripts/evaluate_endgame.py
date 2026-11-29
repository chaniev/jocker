"""Run or resume the preregistered paired full-match experiment."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from itertools import product
import math
import os
from pathlib import Path
import secrets
import shutil
from statistics import mean, stdev
import subprocess
import sys
from time import monotonic

from run_open_bid_study import ROOT, interval, metrics, read, write


def register(out, phase, binary, pilot, study):
    binary_hash = sha256(binary.read_bytes()).hexdigest()
    path = out / "protocol.json"
    if path.exists():
        design = read(path)
        if design["binarySHA256"] != binary_hash or design["phase"] != phase or design.get("study", "endgame") != study:
            raise ValueError("Existing protocol requires its frozen executable and phase")
        return design
    needed = None
    count = 12
    if phase == "final":
        pilot_summary = read(pilot / "result.json")
        pilot_protocol = read(pilot / "protocol.json")
        if (pilot_protocol["phase"] != "pilot" or pilot_protocol["binarySHA256"] != binary_hash
                or pilot_protocol.get("study", "endgame") != study):
            raise ValueError("Final runner differs from pilot")
        needed = max(2, math.ceil((2.802 * pilot_summary["hard"]["pairedSD"] / .02) ** 2))
        count = min(600, max(200, needed))
    # Earlier JCR-017 registrations draw only 48-bit seeds. Give each phase a
    # disjoint namespace, and put deal and internal sampling seeds in separate ranges.
    base = (0x19 if phase == "pilot" else 0x1A) << 56
    if study == "blind":
        base = (0x20 if phase == "pilot" else 0x21) << 56

    if study == "trump":
        base = (0x22 if phase == "pilot" else 0x23) << 56

    def seeds(namespace):
        seen = set()
        while len(seen) < count:
            seed = base | (namespace << 52) | secrets.randbits(52)
            if seed not in seen:
                seen.add(seed)
                yield seed
    design = dict(version=1, study=study, phase=phase, source=subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(), binarySHA256=binary_hash,
        pairs=list(zip(seeds(1), seeds(2))), targetN=needed, cap=600,
        tables=["hard", "mixed"], seats=list(range(4)), arms=["stock", "search"], samples=6 if study in ("blind", "trump") else 12,
        openBidModel="0102270e86bdb3b9c892db42a2a844ed7dce47ffe201b862219953a936744562",
        dealSchedule=2, bootstrapDraws=20000, bootstrapSeed=190019,
        criterion="hard lower 95% > 0 and mean margin delta >= 0 and mixed win delta >= 0",
        deviceP95BudgetMS=100 if study in ("blind", "trump") else 40, command=sys.argv)
    write(path, design)
    shutil.copy2(binary.parent / "manifest.json", out / "runner-manifest.json")
    shutil.copy2(binary, out / "runner")
    return design


def match_file(out, job):
    pair, seat, table, arm = job
    return out / "matches" / f"{pair[0]}-{seat}-{table}-{arm}.json"


def play(out, design, job):
    pair, seat, table, arm = job
    target = match_file(out, job)
    study = design.get("study", "endgame")
    command = [out / "runner", f"--{study}-study", arm, *map(str, pair), str(seat), table,
               "trace" if (design["phase"] == "pilot" or study == "trump") and arm == "search" else "quiet", target]
    if not target.exists():
        subprocess.run(command, check=True)
    result = read(target)
    expected_table = ["hard"] * 4
    if table == "mixed":
        expected_table[(seat+2) % 4], expected_table[(seat+3) % 4] = "normal", "easy"
    if (result["seed"], result["searchSeed"], result["seat"], result["table"], result["arm"],
        result["model"], result["schedule"], result["samples"]) != (
            *pair, seat, expected_table, arm, design["openBidModel"], design["dealSchedule"], design["samples"]):
        raise ValueError(f"Incompatible match {target}")
    if job == (design["pairs"][0], 0, "hard", arm):
        replay = out / (arm + "-replay.json")
        subprocess.run(command[:-1] + [replay], check=True)
        if result != read(replay):
            raise ValueError("Replay diverged")


def summarize(out, design):
    summary = {}
    for table in design["tables"]:
        rows, forks, changed, legal, searched = [], 0, 0, 0, 0
        strata = {}
        changed_first_place = 0
        for pair in design["pairs"]:
            row = {}
            stock_wins = []
            for arm in design["arms"]:
                games = [read(match_file(out, (pair, seat, table, arm))) for seat in design["seats"]]
                row[arm+"Win"], row[arm+"Margin"] = map(mean, zip(*(metrics(g["finalScores"], g["seat"]) for g in games)))
                row[arm+"Accuracy"] = mean(g["accuracy"] for g in games)
                if design.get("study") == "trump":
                    wins = [metrics(g["finalScores"], g["seat"])[0] for g in games]
                    if arm == "stock":
                        stock_wins = wins
                        if table == "hard" and any(g["finalScores"] != games[0]["finalScores"] for g in games):
                            raise ValueError("Stock failed seat parity at the hard table")
                    else:
                        changed_first_place += sum(a != b for a, b in zip(stock_wins, wins))
                        if any(len(g["positions"]) != 2 for g in games):
                            raise ValueError("Missing one of the two manual trump decisions")
                for game in games:
                    for p in game["positions"]:
                        forks += 1
                        if design.get("study") == "trump":
                            differs = p.get("chosen") != p.get("stock")
                            changed += differs
                            if len(p["margins"]) != 5:
                                raise ValueError("Missing trump alternative")
                            legal += len(p["margins"])
                            suits = p["suits"]
                            group = ("joker" if len(suits) < 3 else
                                     {1: "threeSame", 2: "pair", 3: "threeDifferent"}[len(set(suits))])
                            groups = [group] + (["choseNoTrump"] if p.get("chosen") is None else [])
                            for label in groups:
                                tally = strata.setdefault(label, {"decisions": 0, "changed": 0})
                                tally["decisions"] += 1
                                tally["changed"] += differs
                            continue
                        if design.get("study") == "blind":
                            differs = p.get("chosen") != p.get("stock")
                            changed += differs
                            legal += len(p["options"])
                            deficit = max(p["totals"]) - p["totals"][game["seat"]]
                            group = "leading" if deficit == 0 else "behindUpTo200" if deficit <= 200 else "behindOver200"
                            for label in [group] + (["lastDeal"] if p["round"] == 3 else []):
                                tally = strata.setdefault(label, {"decisions": 0, "changed": 0, "waits": 0,
                                                                 "chosenWins": 0, "waitWins": 0})
                                tally["decisions"] += 1
                                tally["changed"] += differs
                                tally["waits"] += p.get("chosen") is None
                                option = next(o for o in p["options"] if o.get("bid") == p.get("chosen"))
                                tally["chosenWins"] += option["wins"]
                                tally["waitWins"] += p["options"][0]["wins"]
                            continue
                        changed += p["chosen"] != p["stock"]
                        legal += len(p["moves"])
                        searched += len(set(p["stockSearch"]))
            for key in ("Win", "Margin", "Accuracy"):
                row["delta"+key] = row["search"+key] - row["stock"+key]
            rows.append(row)
        write(out / (table+"-blocks.json"), rows)
        summary[table] = {key: mean(r[key] for r in rows) for key in rows[0]}
        summary[table].update(ci=interval(rows, "deltaWin", design), pairedSD=stdev(r["deltaWin"] for r in rows),
                              tracedForks=forks, changedMoves=changed, legalActions=legal, stockSearched=searched)
        if design.get("study") == "trump":
            summary[table]["changedFirstPlaceShare"] = changed_first_place / (len(rows) * len(design["seats"]))
        if design.get("study") in ("blind", "trump"):
            summary[table]["strata"] = strata
            del summary[table]["stockSearched"]
    summary["passesStrength"] = (summary["hard"]["ci"][0] > 0 and summary["hard"]["deltaMargin"] >= 0
                                 and summary["mixed"]["deltaWin"] >= 0)
    write(out / "result.json", summary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=("pilot", "final"))
    parser.add_argument("out", type=Path)
    parser.add_argument("--study", choices=("endgame", "blind", "trump"), default="endgame")
    parser.add_argument("--pilot", type=Path)
    parser.add_argument("--workers", type=int, default=min(12, os.cpu_count() or 1))
    args = parser.parse_args()
    if args.phase == "final" and not args.pilot:
        parser.error("A completed --pilot is required")
    out = args.out.resolve()
    (out / "matches").mkdir(parents=True, exist_ok=True)
    binary = out / "runner"
    if not (out / "protocol.json").exists():
        binary = Path(subprocess.check_output([sys.executable, "scripts/training_runner_cache.py", "--root", ROOT],
                                               cwd=ROOT, text=True).strip())
    design = register(out, args.phase, binary, args.pilot, args.study)
    if sha256((out / "runner").read_bytes()).hexdigest() != design["binarySHA256"]:
        raise ValueError("Frozen binary checksum mismatch")
    start = monotonic()
    jobs = list(product(design["pairs"], design["seats"], design["tables"], design["arms"]))
    with ThreadPoolExecutor(args.workers) as pool:
        for n, _ in enumerate(pool.map(lambda j: play(out, design, j), jobs), 1):
            if n % 64 == 0:
                print(f"{n}/{len(jobs)} matches", flush=True)
    summarize(out, design)
    print(f"Completed {len(jobs)} matches in {monotonic()-start:.1f}s", flush=True)


if __name__ == "__main__":
    main()
