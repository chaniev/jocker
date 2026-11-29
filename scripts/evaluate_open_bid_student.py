"""Play the preregistered final panel against stock and the rollout teacher."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from itertools import product
import math
import os
from pathlib import Path
import shutil
from statistics import mean
import subprocess

from open_bid_student import digest
from run_open_bid_study import ROOT, interval, metrics, read, write

MODES = ("baseline", "student", "teacher")
TABLES = ("hard", "mixed")
MODEL = "0102270e86bdb3b9c892db42a2a844ed7dce47ffe201b862219953a936744562"


def expected_table(table, seat):
    seats = ["hard"] * 4
    if table == "mixed":
        seats[(seat + 2) % 4], seats[(seat + 3) % 4] = "normal", "easy"
    return seats


def register(out, study, training, binary):
    protocol = read(study / "protocol.json")
    trained = read(training / "protocol.json")
    pools = protocol["panels"]
    all_seeds = [seed for panel in pools.values() for pair in panel for seed in pair]
    panel = pools["final"][:200]
    if (len(panel) != 200 or len(all_seeds) != len(set(all_seeds))
            or digest(training / "model.json") != MODEL or trained["studySHA256"] != digest(study / "protocol.json")
            or trained["rollouts"] != 32):
        raise ValueError("Unexpected model, training provenance or panel")
    build = read(binary.parent / "manifest.json")
    if digest(binary) != build["binarySHA256"]:
        raise ValueError("Runner checksum mismatch")
    path = out / "protocol.json"
    source = (read(path)["source"] if path.exists() else
              subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip())
    design = dict(version=1, source=source, binarySHA256=build["binarySHA256"], modelSHA256=MODEL,
                  seedProtocolSHA256=trained["studySHA256"], teacherSHA256=trained["teacherSHA256"],
                  modes=list(MODES), tables=list(TABLES), seats=list(range(4)), pairs=panel, rollouts=32,
                  bootstrapDraws=protocol["bootstrapDraws"], bootstrapSeed=protocol["bootstrapSeed"],
                  criterion=protocol["criterion"], analysisUnit="one match seed averaged over all four focal seats",
                  timing="nanoseconds, focal open bids from observation preparation through selection")
    if path.exists() and read(path) != design:
        raise ValueError("This directory contains a different final protocol")
    if not path.exists():
        write(path, design)
    shutil.copy2(binary.parent / "manifest.json", out / "runner-manifest.json")
    return design


def match_path(out, job):
    (seed, inner), seat, table, mode = job
    return out / "matches" / f"{seed}-{inner}-{seat}-{table}-{mode}.json"


def play(out, design, runner, job):
    (seed, inner), seat, table, mode = job
    path = match_path(out, job)
    if not path.exists():
        subprocess.run([runner, "--open-bid-study", mode, str(seed), str(inner), str(seat), table, "32", path],
                       env={**os.environ, "JOCKER_SOURCE_COMMIT": design["source"]}, check=True)
    game = read(path)
    if ((game["seed"], game["teacherSeed"], game["seat"], game["table"], game["mode"]) !=
            (seed, inner, seat, expected_table(table, seat), mode)
            or game["sourceCommit"] != design["source"] or game["scheduleVersion"] != 2 or game["version"] != 2
            or game["rollouts"] != 32 or len(game["finalScores"]) != 4 or not game["bidTimes"]
            or game.get("student", {}).get("modelSHA256") != (MODEL if mode == "student" else None)):
        raise ValueError(f"Incompatible match {path}")


def summarize(out, design):
    results = {}
    for table in TABLES:
        blocks = []
        timings = {mode: [] for mode in MODES}
        for pair in design["pairs"]:
            row = {}
            for mode in MODES:
                games = [read(match_path(out, (pair, seat, table, mode))) for seat in range(4)]
                values = [metrics(g["finalScores"], g["seat"]) for g in games]
                row[mode + "Win"], row[mode + "Margin"] = map(mean, zip(*values))
                for game in games:
                    timings[mode].extend(game["bidTimes"])
            for other in ("baseline", "teacher"):
                for metric in ("Win", "Margin"):
                    row[other + "Delta" + metric] = row["student" + metric] - row[other + metric]
            blocks.append(row)
        def percentiles(times):
            ordered = sorted(point["nanoseconds"] / 1e6 for point in times)
            return dict(count=len(ordered), p50=ordered[math.ceil(.50 * len(ordered)) - 1],
                        p95=ordered[math.ceil(.95 * len(ordered)) - 1])
        result = {k: mean(row[k] for row in blocks) for k in blocks[0]}
        for other in ("baseline", "teacher"):
            key = other + "DeltaWin"
            result[key + "CI95"] = interval(blocks, key, design)
        result["timingMS"] = {mode: {"all": percentiles(times), "nine": percentiles([t for t in times if t["cards"] == 9])}
                              for mode, times in timings.items()}
        results[table] = result
        write(out / (table + "-blocks.json"), blocks)
    results["passesStrength"] = (results["hard"]["baselineDeltaWinCI95"][0] > 0
                                 and results["hard"]["baselineDeltaMargin"] >= 0 and results["mixed"]["baselineDeltaWin"] >= 0)
    results["blocks"] = len(design["pairs"])
    results["matches"] = results["blocks"] * 4 * len(TABLES) * len(MODES)
    write(out / "result.json", results)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("out", "study", "training", "runner"):
        parser.add_argument("--" + arg, type=Path, required=True)
    parser.add_argument("--workers", type=int, default=12)
    args = parser.parse_args()
    out = args.out.resolve()
    (out / "matches").mkdir(parents=True, exist_ok=True)
    design = register(out, args.study, args.training, args.runner.resolve())
    jobs = product(design["pairs"], range(4), TABLES, MODES)
    with ThreadPoolExecutor(args.workers) as pool:
        for count, _ in enumerate(pool.map(lambda job: play(out, design, args.runner.resolve(), job), jobs), 1):
            if count % 240 == 0:
                print(f"{count // 24}/200 complete seed blocks", flush=True)
    summarize(out, design)


if __name__ == "__main__":
    main()
