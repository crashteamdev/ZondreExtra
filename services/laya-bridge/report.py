"""Read-only summary of the bounded private audit; no game/server access."""
from __future__ import annotations
import argparse
from collections import Counter
import json
from pathlib import Path


def summarize(rows):
    traces, events = {}, set()
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("id"), str):
            continue
        event_id = row.get("event_id")
        if event_id:
            if event_id in events:
                continue
            events.add(event_id)
        trace = traces.setdefault(row["id"], {})
        phase = "inference" if row.get("record") == "inference" else row.get("phase")
        if phase in {"inference", "decision", "work", "outcome"}:
            trace[phase] = row
    counts, sources, statuses, outcomes, groups, executed, source_outcomes = Counter(), Counter(), Counter(), Counter(), {}, {}, {}
    for trace in traces.values():
        inference, decision, work, outcome = (trace.get(k, {}) for k in ("inference", "decision", "work", "outcome"))
        if inference:
            counts["inferences"] += 1
            statuses[inference.get("status", "unknown")] += 1
            baseline = inference.get("baseline", "none")
            if inference.get("kind") == "settlement" and baseline != "none" and "probabilities" in inference:
                counts["home_proposals_compared"] += 1
                counts["home_model_disagreements"] += inference.get("model_choice") != baseline
        if decision:
            counts["decisions"] += 1
            counts["accepted_decisions"] += decision.get("accepted") is True
        if work.get("accepted") is True:
            counts["work_started"] += 1
            source = work.get("source", "unknown")
            sources[source] += 1
            if outcome:
                counts["work_with_outcome"] += 1
                result = outcome.get("result", "unknown")
                outcomes[result] += 1
                compared = bool(inference.get("probabilities")) and inference.get("baseline", "none") != "none"
                group = ("model_disagrees" if inference.get("model_choice") != inference.get("baseline") else "model_agrees") if compared else "no_model_comparison"
                groups.setdefault(group, Counter())[result] += 1
                if work.get("baseline", "none") != "none" and work.get("action"):
                    actual = "board_choice" if work["action"] == work["baseline"] else "different_choice"
                    executed.setdefault(actual, Counter())[result] += 1
                source_outcomes.setdefault(source, Counter())[result] += 1
            else:
                counts["work_without_retained_outcome"] += 1
        elif outcome:
            counts["outcomes_without_retained_work_start"] += 1
    compared = counts["home_proposals_compared"]
    return {"counts": dict(counts), "inference_statuses": dict(statuses), "work_sources": dict(sources),
            "work_outcomes": dict(outcomes), "outcomes_by_model_agreement": {k: dict(v) for k, v in groups.items()},
            "outcomes_by_executed_choice": {k: dict(v) for k, v in executed.items()},
            "outcomes_by_source": {k: dict(v) for k, v in source_outcomes.items()},
            "home_model_disagreement_rate": counts["home_model_disagreements"] / compared if compared else None,
            "note": "Retained observational records only. Missing outcomes may be ongoing, lost or rotated; agreement groups are not a causal A/B comparison."}


def read_rows(directory):
    for name in ("decisions.1.jsonl", "decisions.jsonl"):
        path = directory / name
        if path.is_symlink() or not path.is_file():
            continue
        with path.open(encoding="utf-8") as f:
            for line in f:
                try:
                    yield json.loads(line)
                except (ValueError, TypeError):
                    continue  # ordinary partially written last row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="mailbox/audit directory")
    args = parser.parse_args()
    print(json.dumps(summarize(read_rows(args.directory)), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
