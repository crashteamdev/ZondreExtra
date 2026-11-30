# Laya decision policy — Settlement 0.13.0 / ZondreExtra 0.1.16

The existing startup-only, server-wide `SmartNPCEnabled` switch is unchanged.
No model inference on player computers and no new Workshop dependency. This
release also contains 0.1.15's nearby reasoning and real equipment handover.

## What remains deterministic

The board filters available resources, staffing quotas, claimed targets, fatigue,
failed-task memory and urgency; it keeps up to three work offers. Immediate native
A-Life safety/combat and player orders remain authoritative. Generation, role,
membership, home position, danger, fresh offers and target fingerprints are checked
at commit. The model cannot invent an action, coordinate, item or permission.

## Decisions

- Home option descriptions no longer contain calculated priority or affinity.
  Laya sees observed stock, wounds, energy, weather, traits, skill levels, recent
  outcomes and existing personal context. The board baseline is private diagnostic
  metadata, NOT part of the inference prompt.
- The private worker has separate instructions for `settlement`,
  `settlement_story` and `settlement_context`; no new kind is enabled.
- Schema 2 carries the complete distribution. Both worker and Lua validate exact
  keys, finite probabilities, range, sum and argmax. Normalized entropy is
  `-sum(p log p)/log(n)`; relative margin is `(p1-p2)/p1`. A decisive answer needs
  entropy <=0.95 AND relative margin >=0.25. These are initial policy heuristics,
  not calibrated confidence or a probability that the action is correct.
- For a decisive home **work** choice, rank only comparable eligible work by
  `boardFit/100 + 0.10 * log(max(p, 0.000001))`. Laya can alter the deterministic
  ranking. Personal intentions, social choices and nearby intentions are NOT given
  arbitrary numeric fits to force them onto this scale. A decisive free-time choice
  is still respected. Legacy replies keep the old gate and cannot use hybrid ranking.
- Uncertain home responses immediately try the best current board work. Timeout,
  submission IO, backoff and a full queue do the same. No fallback on cancellation,
  stale/malformed response, changed player orders/generation or danger. If there is
  no eligible work, the resident remains free and retries rather than inventing work.
  Cancelled/stale requests can replan after 2 seconds; other unproductive failures
  after 5 seconds, not the old unconditional minute. Ordinary free-time cooldown
  remains 60 seconds; completed/interrupted tasks retain their existing cooldowns.
- Every occupied mailbox slot is checked once per 500-ms cycle, max eight reads.
  Empty slots consume no IO. Requests created by callbacks wait until the next cycle.
  This removes the old four-second Lua slot rotation, not model/worker/queue latency.

## Evaluation, bounds and limitations

`smartMetrics` persists in the world ledger: submission/acceptance/rejection/timeout,
uncertainty, model/baseline comparisons, actual choice differences, work fallbacks,
confirmed outcomes and outcome groups by proposal agreement. Last eight member
work outcomes retain a small decision trace. Restart interrupts physical tasks and
context plans; it does not resume or falsely complete them. Cumulative counters
span restarts/releases; do not treat them as a controlled comparison of policies.

The game writes an overwritten 128-slot event ring. The single existing private
worker drains it to `Zomboid/Lua/ZondreAI/audit/decisions.jsonl`, rotating ONE previous
file, each <=5 MiB (<=10 MiB total). Ring files are <=4 KiB each. Journaling failure
does not prevent game actions or inference. No raw state, player/NPC identifiers,
model error body or bearer key is recorded. The private inference log does contain
bounded option descriptions, their probabilities, state SHA-256, kind, model/prompt
version and baseline. It is private server data, never Workshop content.

Join `id` across inference, decision, actual work/context start and outcome. Separate
the model's proposal from the action actually executed by hybrid/fallback logic.
Concrete work (including physical social meetings) links through `Board.remember`;
contextual plans link through validated completion/cancellation. Accepting a road
choice or creating a persistent intention is NOT proof of its eventual success;
those longer lifecycles are not yet included in the outcome report.

```sh
# From repo, given a copy of the PRIVATE audit directory:
python3 -B services/laya-bridge/report.py /path/to/audit
# Or inside the deployed updated private sidecar:
python /app/report.py /mailbox/audit
```

The report distinguishes missing/rotated/in-progress records, source, proposal
agreement and executed-vs-board choice. Missing outcomes are not failed/successful
tasks. Rotation and worker/ring downtime can lose traces; this is bounded best-effort
diagnostics, not an append-only accounting ledger. Disagreement plus success is not
causal evidence of Laya's benefit: harder cases differ, and hybrid can retain the
board choice. Tune from gameplay observations; a controlled cohort/A-B comparison
can be a later step. Multi-question batching and visitors/loyalty/raid/horde adapters
are deferred until outcomes are measurable and their independent cancellation and
reservation semantics are designed.

## Rollout

Publish `dist/ZondreExtra.zip` to existing Workshop item **3812237939**. Rebuild the
existing private sidecar with `bridge.py`, `report.py` and `Dockerfile`; preserve its
network, mailbox and read-only secret. Do not create a second worker on the mailbox.
The new worker also accepts old schema-1 requests during rollout. Then update game
Workshop and restart after saving/warning players; clients must update/restart too
because Lua checksums stay enabled. An old worker ignores schema 2; home work falls
back safely but no new model reasoning/audit is available. Never hot-patch unpublished
Workshop Lua. Automated tests do not replace a live multiplayer check after rollout.
