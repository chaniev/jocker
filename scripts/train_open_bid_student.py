#!/usr/bin/env python3
"""Train the stage-four open-bid student from an accepted frozen teacher."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from functools import partial
import hashlib
import os
from pathlib import Path
import subprocess

from run_open_bid_study import read, write


PANEL_SIZES = {"training": 512, "selection": 128, "challenge": 64}
PENALTIES = [0.0001, 0.001, 0.01, 0.1, 1.0]


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def register(directory, study, runner):
    protocol = read(study / "protocol.json")
    design = read(study / "teacher-design.json")
    result = read(study / "teacher-result.json")
    checksum = sha256(runner)
    if (result["passes"] is not True or result["completed"] != design["blocks"]
            or checksum != read(study / "build.json")["binarySHA256"]):
        raise ValueError("Expected a qualifying study and its exact teacher executable")
    pools = protocol["panels"]
    seeds = [seed for pool in pools.values() for pair in pool for seed in pair]
    if len(seeds) != len(set(seeds)):
        raise ValueError("Study pools overlap, including match and rollout RNG seeds")
    jobs = []
    for split, count in PANEL_SIZES.items():
        pool = pools["training"][PANEL_SIZES["training"]:] if split == "challenge" else pools[split]
        if len(pool) < count:
            raise ValueError(f"Insufficient independent games in {split}")
        for i, (outer, inner) in enumerate(pool[:count]):
            jobs.append(dict(split=split, seed=outer, teacherSeed=inner, seat=i % 4,
                             table="mixed" if (i // 4) % 2 else "hard",
                             mode="teacher" if (i // 8) % 2 else "label"))
    manifest = dict(version=1, source=protocol["source"], teacherSHA256=checksum,
                    studySHA256=sha256(study / "protocol.json"), teacherResultSHA256=sha256(study / "teacher-result.json"),
                    rollouts=design["rollouts"], jobs=jobs, penalties=PENALTIES,
                    selection="minimum mean teacher regret per position, larger penalty breaks ties",
                    challenge="report on reserved games after selection; rare categories may overlap")
    path = directory / "protocol.json"
    if path.exists() and read(path) != manifest:
        raise ValueError("Output directory belongs to a different experiment")
    if not path.exists():
        write(path, manifest)
    return manifest


def game_path(directory, job):
    return directory / job["split"] / f'{job["seed"]}.json'


def load_game(directory, manifest, job):
    data = read(game_path(directory, job))
    table = ["hard"] * 4
    if job["table"] == "mixed":
        table[(job["seat"] + 2) % 4] = "normal"
        table[(job["seat"] + 3) % 4] = "easy"
    expected = {"seed": job["seed"], "teacherSeed": job["teacherSeed"], "seat": job["seat"],
                "mode": job["mode"], "rollouts": manifest["rollouts"], "sourceCommit": manifest["source"],
                "table": table, "version": 1}
    if (any(data[k] != value for k, value in expected.items())
            or not {1, 2, 3}.issubset(s["block"] for s in data["samples"]) or len(data["finalScores"]) != 4):
        raise ValueError(f'Invalid recording for {job["seed"]}')
    return data


def label_game(directory, runner, manifest, job):
    path = game_path(directory, job)
    if not path.exists():
        command = [str(runner), "--open-bid-study", job["mode"], str(job["seed"]), str(job["teacherSeed"]),
                   str(job["seat"]), job["table"], str(manifest["rollouts"]), str(path)]
        subprocess.run(command, check=True, env={**os.environ, "JOCKER_SOURCE_COMMIT": manifest["source"]})
    load_game(directory, manifest, job)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=["label", "fit", "all"])
    parser.add_argument("--study", type=Path)
    parser.add_argument("--runner", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--workers", type=int, default=12)
    args = parser.parse_args()
    if args.workers < 1:
        parser.error("Worker count must be positive")
    directory = args.output.resolve()
    directory.mkdir(parents=True, exist_ok=True)
    if args.phase == "fit":
        manifest = read(directory / "protocol.json")
    else:
        if not args.study or not (args.study / "teacher-result.json").is_file() or not args.runner or not args.runner.is_file():
            parser.error("Labeling needs the accepted teacher study directory and its frozen runner executable")
        manifest = register(directory, args.study, args.runner)
        for split in PANEL_SIZES:
            (directory / split).mkdir(exist_ok=True)
        label = partial(label_game, directory, args.runner.resolve(), manifest)
        with ThreadPoolExecutor(max_workers=args.workers) as pool:
            for i, _ in enumerate(pool.map(label, manifest["jobs"]), start=1):
                if i % 32 == 0:
                    print(f'{i}/{len(manifest["jobs"])} labeled games', flush=True)
    if args.phase in ("all", "fit"):
        from open_bid_student import train
        train(directory, manifest, partial(load_game, directory, manifest))


if __name__ == "__main__":
    main()
