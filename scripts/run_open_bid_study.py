#!/usr/bin/env python3
"""Preregister and run the paired JCR-017 teacher study with the standalone Swift runner."""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import math
import os
from pathlib import Path
import random
import secrets
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
SEATS = range(4)
TABLES = ("hard", "mixed")


def read(path):
    return json.loads(path.read_text())


def write(path, contents):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(contents, indent=2, sort_keys=True) + "\n")
    temporary.replace(path)


def new_protocol(path, workers, minutes):
    # Historical panels are development data. Generate separate fresh pools, including inner RNGs.
    used = set()

    def fresh():
        while True:
            value = secrets.randbits(48)
            if value not in used:
                used.add(value)
                return value

    panels = {name: [[fresh(), fresh()] for _ in range(size)] for name, size in
              [("pilot", 6), ("teacher", 2048), ("training", 2048), ("selection", 256), ("final", 2048)]}
    protocol = dict(version=1, panels=panels, workers=workers, teacherMinutes=minutes,
                    rollouts=[8, 32], chooseEightIfAgreementAtLeast=0.75, minimumDetectableWinGain=0.02,
                    power=0.8, bootstrapDraws=20000, bootstrapSeed=170017, primaryTable="hard",
                    criterion="paired lower 95% win gain > 0 and mean margin gain >= 0 on hard; mixed mean win gain >= 0",
                    source=subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip())
    write(path, protocol)
    return protocol


def metrics(scores, seat):
    top = max(scores)
    wins = (1.0 / scores.count(top)) if scores[seat] == top else 0.0
    margin = scores[seat] - (sum(scores) - scores[seat]) / 3.0
    return wins, margin


def interval(rows, key, protocol):
    rng = random.Random(protocol["bootstrapSeed"])
    values = [r[key] for r in rows]
    result = sorted(statistics.mean(rng.choices(values, k=len(values))) for _ in range(protocol["bootstrapDraws"]))
    return [result[int(len(result) * .025)], result[int(len(result) * .975)]]


class Study:
    def __init__(self, destination, workers, minutes):
        self.root = destination
        self.root.mkdir(parents=True, exist_ok=True)
        path = self.root / "protocol.json"
        self.protocol = read(path) if path.exists() else new_protocol(path, workers, minutes)
        self.binary = Path(subprocess.check_output(["python3", "scripts/training_runner_cache.py", "--root", str(ROOT)],
                                                   cwd=ROOT, text=True).strip())
        self.build = self.binary.parent.name
        build_file = self.root / "build.json"
        manifest = read(self.binary.parent / "manifest.json")
        if build_file.exists() and read(build_file) != manifest:
            raise RuntimeError("This study directory belongs to another runner build")
        write(build_file, manifest)

    def match(self, stage, pair, seat, table, mode, count):
        seed, inner = pair
        return self.root / stage / f"{seed}-{inner}-{seat}-{table}-{mode}-{count}.json"

    def play(self, stage, pair, seat, table, mode, count):
        path = self.match(stage, pair, seat, table, mode, count)
        path.parent.mkdir(exist_ok=True)
        if not path.exists():
            cmd = [str(self.binary), "--open-bid-study", mode, str(pair[0]), str(pair[1]),
                   str(seat), table, str(count), str(path)]
            subprocess.run(cmd, cwd=ROOT, check=True, env={**os.environ, "JOCKER_SOURCE_COMMIT": self.protocol["source"]})
        run = read(path)
        assert (run["seed"], run["teacherSeed"], run["seat"], run["mode"], run["rollouts"]) == (*pair, seat, mode, count)
        return run

    def jobs(self, jobs, deadline=None):
        # Schedule in seed-block batches. A partly finished block never enters an estimate.
        with ThreadPoolExecutor(max_workers=self.protocol["workers"]) as executor:
            tasks = [executor.submit(self.play, *args) for args in jobs]
            for task in as_completed(tasks):
                task.result()
                if deadline and time.monotonic() > deadline:
                    for pending in tasks:
                        pending.cancel()
                    return False
        return True

    def block(self, stage, pair, table, count):
        deltas = []
        for seat in SEATS:
            arms = [read(self.match(stage, pair, seat, table, m, count)) for m in ("baseline", "teacher")]
            assert arms[0]["table"] == arms[1]["table"] and arms[0]["sourceCommit"] == arms[1]["sourceCommit"]
            a, b = [metrics(r["finalScores"], seat) for r in arms]
            deltas.append((b[0] - a[0], b[1] - a[1]))
        return dict(seed=pair[0], win=statistics.mean(v[0] for v in deltas), margin=statistics.mean(v[1] for v in deltas))

    def pilot(self):
        pairs = self.protocol["panels"]["pilot"]
        jobs = [("pilot", p, seat, "hard", mode, 8) for p in pairs for seat in SEATS for mode in ("baseline", "teacher")]
        jobs += [("pilot", p, i % 4, "hard", "label", n) for i, p in enumerate(pairs) for n in (8, 32)]
        self.jobs(jobs)
        agree = total = 0
        calibration = {}
        for i, pair in enumerate(pairs):
            small, large = [read(self.match("pilot", pair, i % 4, "hard", "label", n))["samples"] for n in (8, 32)]
            assert len(small) == len(large)
            for a, b in zip(small, large):
                assert (a["block"], a["round"], a["hand"], a["actualTricks"]) == (b["block"], b["round"], b["hand"], b["actualTricks"])
                agree += int(a["estimate"]["chosen"] == b["estimate"]["chosen"])
                total += 1
                baseline = b["estimate"]["baseline"]
                predicted = next(x["meanTricks"] for x in b["estimate"]["alternatives"] if x["bid"] == baseline)
                group = ("short" if len(b["hand"]) <= 3 else "medium" if len(b["hand"]) <= 6 else "long") + ("-zero" if baseline == 0 else "-positive")
                calibration.setdefault(group, []).append(predicted - b["actualTricks"])
        count = 8 if agree / total >= self.protocol["chooseEightIfAgreementAtLeast"] else 32
        if count == 32:
            self.jobs([("pilot", p, seat, "hard", m, count) for p in pairs for seat in SEATS for m in ("baseline", "teacher")])
        blocks = [self.block("pilot", pair, "hard", count) for pair in pairs]
        sd = statistics.stdev(r["win"] for r in blocks)
        n_power = max(2, math.ceil(((1.96 + .84162) * sd / self.protocol["minimumDetectableWinGain"]) ** 2))
        seat_time = statistics.mean(read(self.match("pilot", p, seat, "hard", "teacher", count))["elapsedSeconds"] for p in pairs for seat in SEATS)
        budget = self.protocol["teacherMinutes"] * 60
        capacity = int(budget * self.protocol["workers"] / (8 * (seat_time + .1) * 1.15))
        return dict(rollouts=count, agreements=agree, positions=total, capacity=capacity, powerBlocks=n_power,
                    blocks=min(n_power, capacity, len(self.protocol["panels"]["teacher"])), pairedPilotSD=sd,
                    pilotMeanTeacherSeconds=seat_time, blocksPilot=blocks,
                    trickCalibration={k:dict(count=len(v), meanError=statistics.mean(v), meanAbsoluteError=statistics.mean(map(abs,v))) for k,v in calibration.items()})

    def qualify(self):
        freeze = self.root / "teacher-design.json"
        if not freeze.exists():
            write(freeze, self.pilot())
        design = read(freeze)
        print("Frozen design", json.dumps(design), flush=True)
        pairs = self.protocol["panels"]["teacher"][:design["blocks"]]
        count = design["rollouts"]
        completed = []
        # Absolute deadline survives interruption and forbids extending the budget based on results.
        timer = self.root / "teacher-start.json"
        if not timer.exists():
            write(timer, {"started": time.time()})
        budget_end = read(timer)["started"] + self.protocol["teacherMinutes"] * 60
        deadline = time.monotonic() + budget_end - time.time()
        batch_size = max(1, self.protocol["workers"] // 4)
        for start in range(0, len(pairs), batch_size):
            batch = pairs[start:start+batch_size]
            jobs = [("teacher", p, seat, t, m, count) for p in batch for t in TABLES for seat in SEATS for m in ("baseline", "teacher")]
            if time.monotonic() < deadline and not all(self.match(*args).exists() for args in jobs):
                self.jobs(jobs, deadline)
            for p in batch:
                files = [self.match("teacher", p, s, t, m, count) for t in TABLES
                         for s in SEATS for m in ("baseline", "teacher")]
                if all(path.exists() and path.stat().st_mtime <= budget_end for path in files):
                    completed.append(p)
            print("Completed paired blocks", len(completed), "/", len(pairs), flush=True)
            if len(completed) != start + len(batch):
                break
        result = {"planned": len(pairs), "completed": len(completed), "tables": {}, "passes": False}
        if len(completed) >= 2:
            for t in TABLES:
                blocks = [self.block("teacher", p, t, count) for p in completed]
                result["tables"][t] = dict(blocks=blocks, win=statistics.mean(x["win"] for x in blocks),
                    margin=statistics.mean(x["margin"] for x in blocks), ci=interval(blocks, "win", self.protocol))
            hard, mixed = (result["tables"][t] for t in TABLES)
            result["passes"] = len(completed) == len(pairs) and hard["ci"][0] > 0 and hard["margin"] >= 0 and mixed["win"] >= 0
        write(self.root / "teacher-result.json", result)
        print("Teacher qualifies:", result["passes"], flush=True)


def replay_fitness(root):
    """Recompute diagnostic fitness on the qualified games without new teacher decisions."""
    result = read(root / "teacher-result.json")
    if not result["tables"]:
        return
    binary = Path(subprocess.check_output(["python3", "scripts/training_runner_cache.py", "--root", str(ROOT)],
                                          cwd=ROOT, text=True).strip())
    protocol = read(root / "protocol.json")
    inner_seeds = dict(protocol["panels"]["teacher"])
    rollouts = read(root / "teacher-design.json")["rollouts"]
    destination = root / "fitness"
    destination.mkdir(exist_ok=True)
    write(destination / "replay-build.json", read(binary.parent / "manifest.json"))
    for table, summary in result["tables"].items():
        for mode in ("baseline", "teacher"):
            files = [root / "teacher" / f"{seed}-{inner_seeds[seed]}-{seat}-{table}-{mode}-{rollouts}.json"
                     for seed in (block["seed"] for block in summary["blocks"]) for seat in SEATS]
            subprocess.run([str(binary), "--open-bid-replay", str(destination / f"{table}-{mode}.json"),
                            *map(str, files)], cwd=ROOT, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--workers", type=int, default=10)
    parser.add_argument("--teacher-minutes", type=int, default=45)
    parser.add_argument("--replay-fitness", action="store_true", help="Replay the recorded panel for diagnostic fitness only")
    args = parser.parse_args()
    if args.workers < 1 or args.teacher_minutes < 1:
        parser.error("Budget and worker count must be positive")
    if args.replay_fitness:
        replay_fitness(args.output.resolve())
    else:
        Study(args.output.resolve(), args.workers, args.teacher_minutes).qualify()
