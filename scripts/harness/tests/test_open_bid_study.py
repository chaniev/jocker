import contextlib
import io
import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import run_open_bid_study as study


class OpenBidStudyTests(unittest.TestCase):
    def test_resume_after_deadline_counts_only_complete_timely_seat_rotations(self):
        with tempfile.TemporaryDirectory() as directory:
            run = study.Study.__new__(study.Study)
            run.root = Path(directory)
            pairs = [[1, 11], [2, 12], [3, 13]]
            run.protocol = {"panels": {"teacher": pairs}, "workers": 12, "teacherMinutes": 1,
                            "bootstrapSeed": 17, "bootstrapDraws": 100}
            study.write(run.root / "teacher-start.json", {"started": 1000})
            study.write(run.root / "teacher-design.json", {"rollouts": 8, "blocks": 3})
            (run.root / "teacher").mkdir()
            for pair in pairs:
                for table in study.TABLES:
                    for seat in study.SEATS:
                        for mode in ["baseline", "teacher"]:
                            path = run.match("teacher", pair, seat, table, mode, 8)
                            if pair == pairs[-1] and table == "mixed" and seat == 3:
                                if mode == "teacher":
                                    continue
                                timestamp = 1061
                            else:
                                timestamp = 1059
                            study.write(path, {"mode": mode, "sourceCommit": "test", "table": [table] * 4,
                                               "finalScores": [10, 10, 5, 5]})
                            os.utime(path, (timestamp, timestamp))
            with contextlib.redirect_stdout(io.StringIO()):
                run.qualify()
            result = study.read(run.root / "teacher-result.json")
            self.assertEqual(result["completed"], 2)
            self.assertFalse(result["passes"])
            self.assertEqual(result["tables"]["hard"]["ci"], [0, 0])
            self.assertEqual(result["tables"]["mixed"]["margin"], 0)
            self.assertEqual(study.metrics([10, 10, 5, 5], 0)[0], .5)
