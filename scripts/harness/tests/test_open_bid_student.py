import contextlib
import io
import json
import math
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from open_bid_features import FEATURE_NAMES, action_rows, best, predict, public_view
from open_bid_student import Example, Ridge, raw_weights, train
from run_open_bid_study import write


def sample():
    return dict(hand=["♦︎ 6", "🃏 Джокер"], trump="♦︎", dealer=0, declarations=[None, 0, 1, 0],
                blind=[False] * 4, scores=[25, -50, 100, 200], premiumEligible=True, block=1, round=1,
                estimate={"baseline": 0, "chosen": 2, "alternatives": [
                    {"bid": 2, "deltaToBaseline": 10.0}, {"bid": 0, "deltaToBaseline": 0.0}]})


class OpenBidStudentTests(unittest.TestCase):
    def test_only_public_information_and_legal_actions_affect_the_choice(self):
        first = sample()
        second = dict(first, actualTricks=2, otherHands=[["real hidden card"]], estimate={"chosen": 1}, finalScores=[9]*4)
        a = action_rows(public_view(first, 0), 0, [2, 0])
        b = action_rows(public_view(second, 0), 0, [0, 2])
        self.assertEqual(a, b)
        self.assertEqual(a[0], [0] * len(FEATURE_NAMES))
        self.assertEqual(predict(a, 0, [0] * len(FEATURE_NAMES))[0], 0)
        self.assertEqual(best({3: 10, 0: 4, 2: 10 + 0.5e-9}, 0), 2)
        self.assertEqual(best({0: 10, 2: 10 + 0.5e-9}, 0), 0)

    def test_ridge_matches_a_closed_form_anchored_fit(self):
        ridge = Ridge(1)
        ridge.add(Example({}, 0, 1, {0: 0, 1: 6}, {0: [0], 1: [2]}, [], 5))
        scale, beta = ridge.solve(1)
        self.assertAlmostEqual(scale[0], math.sqrt(2))
        self.assertAlmostEqual(beta[0] / scale[0], 1.5)

    def test_freeze_before_challenge_and_replay_from_coefficients(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            manifest = dict(version=1, penalties=[0.1, 1], teacherSHA256="test",
                            jobs=[dict(split=split, seed=i, teacherSeed=i+10) for i, split in
                                  enumerate(("training", "selection", "challenge"))])
            write(directory / "protocol.json", manifest)
            def load(job):
                if job["split"] == "challenge":
                    self.assertTrue((directory / "model.sha256").is_file())
                return dict(samples=[sample()], seat=0, seed=job["seed"])

            with contextlib.redirect_stdout(io.StringIO()):
                train(directory, manifest, load)
                frozen = (directory / "model.json").read_bytes()
                train(directory, manifest, load)
            self.assertEqual(frozen, (directory / "model.json").read_bytes())
            model = json.loads(frozen)
            fixture = json.loads((directory / "parity-fixtures.json").read_text())[0]
            rows = action_rows(fixture["observation"], fixture["stock"], fixture["legal"])
            selected, scores = predict(rows, fixture["stock"], raw_weights(model))
            self.assertEqual(fixture["legal"], [0, 2])
            self.assertEqual(selected, fixture["choice"])
            self.assertEqual(scores[selected], fixture["predictedDelta"][str(selected)])
            self.assertEqual(json.loads((directory / "metrics.json").read_text())["selection"]["all"]["studentRegret"], 0)
            manifest["jobs"][1]["seed"] = manifest["jobs"][0]["seed"]
            with self.assertRaisesRegex(ValueError, "overlapping"):
                train(directory, manifest, load)
