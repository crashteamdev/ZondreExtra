"""Private single-flight Laya worker. Fixed mailbox slots; no game/RCON access."""
from __future__ import annotations
import json
import hashlib
import logging
import math
import os
from pathlib import Path
import re
import time
import urllib.request
import urllib.parse

LOG = logging.getLogger("zondre-laya")
SLOTS, MAX_REQUEST, MAX_RESPONSE = 8, 8192, 65536
ID = re.compile(r"[A-Za-z0-9-]{1,100}\Z")
ACTION = re.compile(r"[a-z][a-z0-9_]{0,31}\Z")
PROMPT_VERSION = "context-v2"
INSTRUCTIONS = {
    "settlement": "Choose an intention for a free resident at home. Consider observed stock, wounds, energy, skills, character, relationships and recent outcomes. Prefer necessary useful work over avoidable idleness, but rest when needed. Compare the actual benefits, not the order of options. Personal intentions can wait when urgent needs exist. Reports are evidence, not hidden facts. Never override player orders or assume unavailable resources.",
    "settlement_story": "Resolve only this observed road dilemma. Preserve the supply run's purpose and the owner's explicit response. Weigh observed risk, health, energy, supplies, courage and known evidence. Do not assume rumors are true or invent unseen dangers, rewards or actions. Choose among the supplied alternatives.",
    "settlement_context": "Choose a short nearby intention while preserving the existing role and player orders. Base it on the owner's observed movement, wounds, threats, own equipment and energy, nearby peers and group cover. Prefer safety and useful assistance; inspect rooms or seek supplies only when the stated situation allows. Do not invent supplies, threats, permissions or facts. Native combat remains authoritative.",
}


class Audit:
    """Private JSONL, at most two 5-MiB files. Failure never stops inference."""
    def __init__(self, directory: Path, limit=5 * 1024 * 1024):
        self.directory, self.limit, self.warned = directory, limit, False

    def write(self, event):
        try:
            row = (json.dumps(event, ensure_ascii=True, allow_nan=False, separators=(",", ":")) + "\n").encode()
            if len(row) > min(self.limit, 16384):
                return False
            if self.directory.is_symlink():
                raise OSError("audit directory")
            self.directory.mkdir(mode=0o770, exist_ok=True)
            path, previous = self.directory / "decisions.jsonl", self.directory / "decisions.1.jsonl"
            if path.is_symlink() or previous.is_symlink():
                raise OSError("audit path")
            if path.exists() and path.stat().st_size + len(row) > self.limit:
                path.replace(previous)
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW, 0o660)
            with os.fdopen(fd, "ab") as f:
                f.write(row)
            self.warned = False
            return True
        except (OSError, ValueError, TypeError):
            if not self.warned:
                LOG.warning("private decision audit unavailable; game decisions unaffected")
            self.warned = True
            return False


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None  # Never forward the bearer key to a redirect target.


def decode_request(raw: bytes, now_ms: int) -> dict:
    if len(raw) > MAX_REQUEST:
        raise ValueError("request too large")
    req = json.loads(raw)
    if not isinstance(req, dict) or type(req.get("schema")) is not int or req["schema"] not in {1, 2}:
        raise ValueError("schema")
    if not isinstance(req.get("id"), str) or not ID.fullmatch(req["id"]):
        raise ValueError("id")
    # New enemy/zombie adapters must be explicitly enabled, never implicitly.
    if req.get("kind") not in {"settlement", "settlement_story", "settlement_context"}:
        raise ValueError("adapter")
    start, end = req.get("created_ms"), req.get("expires_ms")
    if (type(start) not in {int, float} or type(end) not in {int, float}
            or not math.isfinite(start) or not math.isfinite(end)
            or not 0 < end - start <= 15000 or start > now_ms + 1000 or end <= now_ms):
        raise ValueError("expired")
    if not isinstance(req.get("state"), str) or len(req["state"]) > 4096:
        raise ValueError("state")
    choices = req.get("choices")
    if not isinstance(choices, dict) or not 2 <= len(choices) <= 12:
        raise ValueError("choices")
    for key, description in choices.items():
        if (not ACTION.fullmatch(key) or not isinstance(description, str)
                or not 1 <= len(description) <= 256):
            raise ValueError("choice")
    if req.get("baseline", "none") != "none" and req.get("baseline") not in choices:
        raise ValueError("baseline")
    return req


def answer_line(req: dict, result: dict) -> str:
    if not isinstance(result, dict) or not isinstance(result.get("routing"), dict):
        raise ValueError("response schema")
    if result["routing"].get("model") != "multilingual":
        raise ValueError("wrong model")
    usage = result.get("usage", {})
    if not isinstance(usage, dict) or usage.get("truncated") is not False or usage.get("truncated_questions"):
        raise ValueError("truncated context")
    answer = result["answers"]["action"]
    choice, probabilities = answer["choice"], answer["probabilities"]
    if choice not in req["choices"] or set(probabilities) != set(req["choices"]):
        raise ValueError("unexpected action")
    values = list(probabilities.values())
    if any(type(p) not in {int, float} or not math.isfinite(p) or not 0 <= p <= 1 for p in values):
        raise ValueError("probabilities")
    if abs(sum(values) - 1) > .01:
        raise ValueError("probability sum")
    probability = probabilities[choice]
    second = max(p for action, p in probabilities.items() if action != choice)
    if probability < second:
        raise ValueError("choice is not the winner")
    if req["schema"] == 2:
        distribution = ",".join(f"{action}={probabilities[action]:.9f}" for action in sorted(probabilities))
        return f"{req['id']}\t{choice}\t{distribution}\tEND\n"
    # Winner probability is NOT Laya's different `confidence` statistic.
    return f"{req['id']}\t{choice}\t{probability:.6f}\t{probability - second:.6f}\tEND\n"


class Worker:
    def __init__(self, directory: Path, url: str, key: str, *, clock=time.time):
        self.directory, self.clock = directory.resolve(), clock
        parsed = urllib.parse.urlsplit(url)
        if (parsed.scheme not in {"http", "https"} or parsed.hostname not in {"laya", "localhost", "127.0.0.1"}
                or parsed.username or parsed.password or parsed.query or parsed.fragment or parsed.path not in {"", "/"}):
            raise ValueError("Laya must use an explicitly private endpoint")
        self.url, self.key = url.rstrip("/") + "/v1/systemone", key
        if not key or any(c in key for c in "\r\n"):
            raise ValueError("invalid key")
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
        self.seen: dict[int, str] = {}  # eight slots, not unbounded ID history
        self.retry_at, self.failures, self.cursor = 0., 0, 0
        self.audit = Audit(self.directory / "audit")
        self.event_cursor, self.seen_events = 0, {}

    def drain_events(self):
        # Fixed ring; also consumed while inference is in outage/backoff.
        for _ in range(8):
            self.event_cursor = self.event_cursor % 128 + 1
            path = self.directory / f"event-{self.event_cursor}.txt"
            try:
                if path.is_symlink():
                    continue
                with path.open("rb") as f:
                    raw = f.read(4097)
                if len(raw) > 4096:
                    continue
                digest = hashlib.sha256(raw).hexdigest()
                if self.seen_events.get(self.event_cursor) == digest:
                    continue
                event = json.loads(raw)
                if (not isinstance(event, dict) or not ID.fullmatch(event.get("id", ""))
                        or not ID.fullmatch(event.get("event_id", ""))
                        or event.get("phase") not in {"decision", "work", "outcome"}
                        or event.get("kind") not in INSTRUCTIONS):
                    continue
                fields = {"event_id", "id", "kind", "phase", "at_ms", "accepted", "action", "model_choice",
                          "baseline", "source", "reason", "result", "done", "goal", "entropy",
                          "relative_margin", "decisive", "legacy"}
                row = {k: v for k, v in event.items() if k in fields and
                       (type(v) in {bool, int, float} or isinstance(v, str) and len(v) <= 100)}
                if self.audit.write(row | {"record": "lua", "logged_ms": int(self.clock() * 1000)}):
                    self.seen_events[self.event_cursor] = digest
            except (OSError, ValueError, TypeError):
                continue

    def infer(self, req: dict) -> dict:
        payload = {"model": "multilingual", "state": req["state"], "questions": {"action": {
            "type": "choice", "instructions": INSTRUCTIONS[req["kind"]],
            "criteria": req["choices"]}}}
        request = urllib.request.Request(self.url, data=json.dumps(payload).encode(), headers={
            "Content-Type": "application/json", "Authorization": "Bearer " + self.key})
        with self.opener.open(request, timeout=3) as response:
            raw = response.read(MAX_RESPONSE + 1)
            if len(raw) > MAX_RESPONSE:
                raise ValueError("response too large")
            return json.loads(raw)

    def step(self) -> bool:
        self.drain_events()
        if self.clock() < self.retry_at:
            return False
        for _ in range(SLOTS):
            self.cursor = self.cursor % SLOTS + 1
            slot = self.cursor
            source = self.directory / f"request-{slot}.txt"
            try:
                if source.is_symlink():
                    continue
                with source.open("rb") as f:
                    raw = f.read(MAX_REQUEST + 1)
                req = decode_request(raw, int(self.clock() * 1000))
            except (OSError, ValueError, TypeError):
                continue  # missing / partial / expired requests are ordinary
            if self.seen.get(slot) == req["id"]:
                continue
            self.seen[slot] = req["id"]
            started = self.clock()
            audit = {"record": "inference", "id": req["id"], "kind": req["kind"],
                     "schema": req["schema"], "model": "multilingual", "prompt_version": PROMPT_VERSION,
                     "state_hash": hashlib.sha256(req["state"].encode()).hexdigest(),
                     "choices": req["choices"], "baseline": req.get("baseline", "none"),
                     "at_ms": int(started * 1000)}
            try:
                result = self.infer(req)
                line = answer_line(req, result)
                audit.update(model_choice=result["answers"]["action"]["choice"],
                             probabilities=result["answers"]["action"]["probabilities"])
                # Cancelled/reused slots or timed-out inference cannot be committed.
                if self.clock() * 1000 >= req["expires_ms"] or source.read_bytes() != raw:
                    self.audit.write(audit | {"status": "stale", "duration_ms": int((self.clock() - started) * 1000)})
                    return False
                target = self.directory / f"response-{slot}.txt"
                temporary = self.directory / f"response-{slot}.tmp"
                try:
                    temporary.unlink(missing_ok=True)
                    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o660)
                    with os.fdopen(fd, "w", encoding="utf-8") as f:
                        f.write(line)
                    temporary.replace(target)
                finally:
                    temporary.unlink(missing_ok=True)
                self.failures, self.retry_at = 0, 0.
                self.audit.write(audit | {"status": "response_written", "duration_ms": int((self.clock() - started) * 1000)})
                LOG.info("decision adapter=%s action=%s", req["kind"], line.split("\t")[1])
                return True
            except (OSError, ValueError, KeyError, TypeError, AttributeError):
                # Failed response bodies/headers/exceptions are deliberately NOT retained.
                self.audit.write(audit | {"status": "unavailable_or_invalid", "duration_ms": int((self.clock() - started) * 1000)})
                self.failures = min(self.failures + 1, 5)
                self.retry_at = self.clock() + min(120, 2 ** self.failures)
                # No HTTP bodies, exceptions, headers, keys or world context in logs.
                LOG.warning("inference unavailable or rejected; fallback to A-Life (retry in %.0fs)",
                            self.retry_at - self.clock())
                return False
        return False


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
    os.umask(0o007)
    directory = Path(os.environ.get("MAILBOX_DIR", "/mailbox"))
    if not directory.is_dir():
        raise SystemExit("Mailbox directory must be provisioned by the server administrator")
    key = Path(os.environ.get("LAYA_KEY_FILE", "/run/secrets/laya_api_key")).read_text().strip()
    worker = Worker(directory, os.environ.get("LAYA_URL", "http://laya:8000"), key)
    LOG.info("private Laya bridge ready; only settlement adapter enabled")
    while True:
        worker.step()
        time.sleep(.25)


if __name__ == "__main__":
    main()
