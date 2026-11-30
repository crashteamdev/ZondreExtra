import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("audit_report", Path(__file__).with_name("report.py"))
report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(report)


class ReportTests(unittest.TestCase):
    def test_join_disagreement_actual_outcome_and_duplicate_event(self):
        inference = {"record": "inference", "id": "a", "kind": "settlement", "baseline": "farmer",
                     "model_choice": "patrol", "probabilities": {"patrol": .8, "farmer": .2}, "status": "response_written"}
        work = {"record": "lua", "id": "a", "event_id": "e1", "phase": "work", "accepted": True, "source": "hybrid"}
        outcome = {"record": "lua", "id": "a", "event_id": "e2", "phase": "outcome", "result": "completed"}
        result = report.summarize([inference, work, outcome, outcome])
        self.assertEqual(result["home_model_disagreement_rate"], 1)
        self.assertEqual(result["counts"]["work_with_outcome"], 1)
        self.assertEqual(result["outcomes_by_model_agreement"]["model_disagrees"], {"completed": 1})

    def test_missing_rotated_outcomes_are_not_failures_or_successes(self):
        result = report.summarize([
            {"id": "a", "phase": "work", "accepted": True, "source": "board_timeout"},
            {"id": "b", "phase": "outcome", "result": "completed"},
            {"id": "c", "phase": "decision", "accepted": True},
        ])
        self.assertIsNone(result["home_model_disagreement_rate"])
        self.assertEqual(result["counts"]["work_without_retained_outcome"], 1)
        self.assertEqual(result["counts"]["outcomes_without_retained_work_start"], 1)
        self.assertEqual(result["work_outcomes"], {})

    def test_malformed_rows_and_unapplied_work_are_not_credited(self):
        result = report.summarize([None, {}, {"id": "a", "phase": "work", "accepted": False},
                                   {"id": "a", "phase": "outcome", "result": "failed"}])
        self.assertNotIn("work_started", result["counts"])
        self.assertEqual(result["work_outcomes"], {})


if __name__ == "__main__": unittest.main()
