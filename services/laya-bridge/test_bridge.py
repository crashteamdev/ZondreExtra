import copy
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("bridge", Path(__file__).with_name("bridge.py"))
b = importlib.util.module_from_spec(spec)
spec.loader.exec_module(b)


def request():
    return {"schema": 1, "id": "1-1000000-1", "kind": "settlement", "created_ms": 1000000,
            "expires_ms": 1015000, "state": "Resident needs rest", "choices": {"rest": "Rest", "continue": "Free time"}}


def result():
    return {"routing": {"model": "multilingual"}, "usage": {"truncated": False, "truncated_questions": []},
            "answers": {"action": {"choice": "rest", "probabilities": {"rest": .8, "continue": .2},
                                   "confidence": .1, "answer_confidence": .8}}}


class BridgeTests(unittest.TestCase):
    def test_v2_distribution_and_baseline(self):
        req = request() | {"schema": 2, "baseline": "continue"}
        b.decode_request(json.dumps(req).encode(), 1000001)
        self.assertEqual(b.answer_line(req, result()), "1-1000000-1\trest\tcontinue=0.200000000,rest=0.800000000\tEND\n")
        with self.assertRaises(ValueError):
            b.decode_request(json.dumps(req | {"baseline": "attack"}).encode(), 1000001)

    def test_instructions_are_specific_to_each_adapter(self):
        self.assertEqual(len(set(b.INSTRUCTIONS.values())), 3)
        with tempfile.TemporaryDirectory() as d:
            worker = b.Worker(Path(d), "http://laya:8000", "fake-test-key")
            class Response:
                def __enter__(self): return self
                def __exit__(self, *args): pass
                def read(self, bound): return json.dumps(result()).encode()
            for kind, instructions in b.INSTRUCTIONS.items():
                with patch.object(worker.opener, "open", return_value=Response()) as op:
                    worker.infer(request() | {"kind": kind})
                self.assertEqual(json.loads(op.call_args.args[0].data)["questions"]["action"]["instructions"], instructions)

    def test_audit_links_inference_and_lua_events_without_raw_state_or_key(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); req = request() | {"schema": 2, "baseline": "continue", "state": "private state"}
            (root / "request-1.txt").write_text(json.dumps(req))
            worker = b.Worker(root, "http://laya:8000", "fake-test-key", clock=lambda: 1000.001)
            with patch.object(worker, "infer", return_value=result()):
                self.assertTrue(worker.step())
            event = {"event_id": "1-e-1", "id": req["id"], "kind": "settlement", "phase": "decision",
                     "accepted": True, "action": "rest", "baseline": "continue", "secret": "fake-test-key"}
            (root / "event-1.txt").write_text(json.dumps(event))
            worker.retry_at = 2000  # event acknowledgements still drain in an outage
            for _ in range(32): worker.step()
            text = (root / "audit/decisions.jsonl").read_text()
            rows = [json.loads(line) for line in text.splitlines()]
            self.assertEqual(len(rows), 2)
            self.assertEqual(rows[0]["probabilities"], {"rest": .8, "continue": .2})
            self.assertEqual(rows[0]["state_hash"], b.hashlib.sha256(b"private state").hexdigest())
            self.assertEqual(rows[1]["id"], req["id"])
            self.assertNotIn("fake-test-key", text); self.assertNotIn("private state", text)

    def test_audit_rotates_only_two_bounded_files(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); audit = b.Audit(root, limit=160)
            for i in range(20): self.assertTrue(audit.write({"id": i, "padding": "x" * 80}))
            self.assertEqual({p.name for p in root.iterdir()}, {"decisions.jsonl", "decisions.1.jsonl"})
            self.assertTrue(all(p.stat().st_size <= 160 for p in root.iterdir()))
            self.assertFalse(audit.write({"too_large": "x" * 200}))

    def test_audit_symlink_and_write_failure_do_not_stop_decisions(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); worker = b.Worker(root, "http://laya:8000", "fake-test-key", clock=lambda: 1000.001)
            (root / "audit").symlink_to(root / "nonexistent", target_is_directory=True)
            (root / "request-1.txt").write_text(json.dumps(request()))
            with patch.object(worker, "infer", return_value=result()), self.assertLogs(b.LOG, level="WARNING"):
                self.assertTrue(worker.step())
            self.assertFalse((root / "nonexistent").exists())
            self.assertTrue((root / "response-1.txt").is_file())

    def test_malformed_diagnostic_ring_is_bounded_and_ignored(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); worker = b.Worker(root, "http://laya:8000", "fake-test-key", clock=lambda: 1000.001)
            for slot, raw in enumerate(("{", json.dumps({"id": 42}), "x" * 4097), 1):
                (root / f"event-{slot}.txt").write_text(raw)
            (root / "event-4.txt").symlink_to(root / "event-1.txt")
            for _ in range(20): worker.step()
            self.assertLessEqual(len(worker.seen_events), 128)
            self.assertFalse((root / "audit").exists())

    def test_story_decisions_are_supported(self):
        req = request() | {"kind": "settlement_story", "choices": {"a": "Take detour", "b": "Rush"}}
        self.assertEqual(b.decode_request(json.dumps(req).encode(), 1000001)["kind"], "settlement_story")
    def test_nearby_context_decisions_are_supported(self):
        req = request() | {"kind": "settlement_context", "choices": {"close": "Stay close", "space": "Give space"}}
        self.assertEqual(b.decode_request(json.dumps(req).encode(), 1000001)["kind"], "settlement_context")
    def test_schema_and_laya_probability_semantics(self):
        req = b.decode_request(json.dumps(request()).encode(), 1000001)
        self.assertEqual(b.answer_line(req, result()), "1-1000000-1\trest\t0.800000\t0.600000\tEND\n")

    def test_bad_requests(self):
        for changes in ({"kind": "zombie"}, {"id": "../../world"}, {"created_ms": float("nan")},
                        {"expires_ms": 1000000}, {"expires_ms": 2000000}, {"choices": {"attack": "Attack"}},
                        {"schema": True}, {"state": "x" * 5000}):
            req = request() | changes
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                b.decode_request(json.dumps(req).encode(), 1000001)
        with self.assertRaises(ValueError):
            b.decode_request(b"x" * 8193, 1000001)

    def test_wrong_model_truncation_and_invalid_probabilities(self):
        for mutate in (
            lambda r: r["routing"].update(model="english"),
            lambda r: r["usage"].update(truncated=True),
            lambda r: r["answers"]["action"].update(choice="attack"),
            lambda r: r["answers"]["action"]["probabilities"].update(rest=float("nan")),
            lambda r: r["answers"]["action"]["probabilities"].update(rest=.5),
            lambda r: r["answers"]["action"].update(choice="continue"),
        ):
            response = result(); mutate(response)
            with self.assertRaises(ValueError):
                b.answer_line(request(), response)

    def test_private_url_and_no_redirect(self):
        with tempfile.TemporaryDirectory() as d:
            for url in ("https://public.example", "http://laya@evil.com", "http://laya:8000/path", "file:///secret"):
                with self.assertRaises(ValueError):
                    b.Worker(Path(d), url, "fake-test-key")
        self.assertIsNone(b.NoRedirect().redirect_request(None, None, None, None, None, None))

    def test_atomic_reply_dedup_and_eight_slot_bound(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            source = root / "request-1.txt"
            source.write_text(json.dumps(request()))
            worker = b.Worker(root, "http://laya:8000", "fake-test-key", clock=lambda: 1000.001)
            with patch.object(worker, "infer", return_value=result()) as infer:
                self.assertTrue(worker.step()); self.assertFalse(worker.step())
                self.assertEqual(infer.call_count, 1)
            self.assertEqual((root / "response-1.txt").read_text(), b.answer_line(request(), result()))
            self.assertFalse((root / "response-1.tmp").exists())
            self.assertLessEqual(len(worker.seen), 8)

    def test_cancelled_and_expired_inference_are_not_written(self):
        for kind in ("cancel", "expire", "reuse"):
            with tempfile.TemporaryDirectory() as d:
                root, clock = Path(d), [1000.001]
                source = root / "request-1.txt"; source.write_text(json.dumps(request()))
                worker = b.Worker(root, "http://laya:8000", "fake-test-key", clock=lambda: clock[0])
                def infer(_):
                    if kind == "cancel": source.write_text("")
                    elif kind == "expire": clock[0] = 1020.
                    else: source.write_text(json.dumps(request() | {"id": "new-2"}))
                    return result()
                with patch.object(worker, "infer", side_effect=infer):
                    self.assertFalse(worker.step())
                self.assertFalse((root / "response-1.txt").exists())

    def test_missing_partial_expired_and_symlink_inputs_are_ignored(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); worker = b.Worker(root, "http://laya:8000", "fake-test-key", clock=lambda: 1000.001)
            (root / "request-1.txt").write_text("{")
            (root / "request-2.txt").write_text(json.dumps(request() | {"expires_ms": 1000000}))
            (root / "elsewhere.txt").write_text(json.dumps(request()))
            (root / "request-3.txt").symlink_to(root / "elsewhere.txt")
            with patch.object(worker, "infer") as infer:
                self.assertFalse(worker.step()); infer.assert_not_called()

    def test_http_body_and_auth_use_explicit_model_and_bounded_timeout(self):
        with tempfile.TemporaryDirectory() as d:
            worker = b.Worker(Path(d), "http://laya:8000", "fake-test-key")
            class Response:
                def __enter__(self): return self
                def __exit__(self, *args): pass
                def read(self, bound):
                    self.bound = bound
                    return json.dumps(result()).encode()
            response = Response()
            with patch.object(worker.opener, "open", return_value=response) as op:
                worker.infer(request())
            req = op.call_args.args[0]
            body = json.loads(req.data)
            self.assertEqual(body["model"], "multilingual")
            self.assertEqual(body["questions"]["action"]["type"], "choice")
            self.assertTrue(body["questions"]["action"]["instructions"])
            self.assertEqual(req.get_header("Authorization"), "Bearer fake-test-key")
            self.assertEqual(op.call_args.kwargs["timeout"], 3)
            self.assertEqual(response.bound, b.MAX_RESPONSE + 1)

    def test_outage_backs_off_and_does_not_log_secret(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); (root / "request-1.txt").write_text(json.dumps(request()))
            worker = b.Worker(root, "http://laya:8000", "fake-test-key", clock=lambda: 1000.001)
            with patch.object(worker, "infer", side_effect=OSError("fake-test-key")) as infer:
                with self.assertLogs(b.LOG, level="WARNING") as logs:
                    self.assertFalse(worker.step()); self.assertFalse(worker.step())
                self.assertEqual(infer.call_count, 1)
                self.assertNotIn("fake-test-key", "".join(logs.output))
                self.assertGreater(worker.retry_at, 1000.001)


if __name__ == "__main__":
    unittest.main()
