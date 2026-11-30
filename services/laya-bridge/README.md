# Laya smart settlement mode — ZondreExtra 0.1.16

See [decision policy and evaluation](../../mods/zondre-settlement/DECISIONS.md) for
the new distribution protocol, per-kind instructions, fallback, hybrid work ranking
and bounded private audit. Update the existing private worker, including the new
`report.py` and Dockerfile, alongside this Workshop release; do not duplicate it.

Nearby-owner/follower cognition and equipment handover are described in
[COMPANIONS.md](../../mods/zondre-settlement/COMPANIONS.md). The updated private
worker must be deployed with the published release: `settlement_context` is new.

The four cognition extensions (road dilemmas, social acts, persistent intentions,
evidence-aware reports) are documented in
[COGNITION.md](../../mods/zondre-settlement/COGNITION.md). Update this private worker
alongside the Workshop release: it now accepts `settlement_story` requests.

Server setting, NOT an NPC/player switch:

```lua
ZondreSettlement = {
    -- preserve every other existing settlement option
    SmartNPCEnabled = true,
}
```

Merge this one key into the existing `pzserver_SandboxVars.lua` table. **Do not
replace the file or the whole table.** `false` is the default; the server samples
it on startup. Change it and restart with the usual save/player-warning workflow.
It applies to all player settlements. Owners cannot toggle it with a command or
menu. All residents are governed by the same policy; there are no saved per-NPC
enable flags. On a disabled startup previously leased smart jobs return to idle.

## First integration scope

Laya supplies a high-level choice, not arbitrary code, speech, movement or combat.
Only a free/idle, active, physically loaded resident at home with no detected
threat, directive, run, bite, exhaustion or raid can request a job. Manually
assigned work, guards, rest and quarantine keep existing logic. Followers retain
their follow order but can use nearby contextual reasoning in 0.1.15. Supply runs
retain their existing executor, but autonomous road dilemmas can now use Laya.
Player orders cancel pending inference and automatic tasks immediately.

## Six improvements in 0.1.13

1. **Concrete goals.** Board up to two specific windows; water or harvest a
   specific plant; treat one specific resident physically at home; walk a perimeter
   circuit; help with the next food-consuming meal; listen to a radio report;
   recover energy to 60; or contribute to the existing daily abstract farm yield
   when vanilla farming is unavailable. Completion is an actual work-handler
   result, not expiry of a five-minute role timer. Duplicate/old-generation/wrong-
   floor receipts are rejected. Window/farm/patrol steps use existing physical
   directives; medicine/cooking/radio use existing scheduled settlement mechanics,
   not newly invented animations or recipe crafting.
2. **Shared coordination.** Priority board uses current supplies/credits/debts,
   wounds, staffing and cached target scans. Targets are reserved exclusively and
   rechecked at commit. Quotas: at most two active patrol/farm roles and one
   cook/medic/builder/radio role (available manually assigned workers count too).
   Critical wounds narrow the available work to urgent needs. Low-priority smart
   patrol/radio tasks can be interrupted by a much higher priority need.
3. **Outcome memory.** Each member retains the last eight outcomes in the world
   ledger, including partial progress. Failure refers to the actually failed
   target (including the second window in a batch). Repeated failed target/context
   backs off for 0.5 to 6 game hours; changed resources unlock retry. Danger,
   player orders and restart count as interruption, not incompetence. This is
   bounded local structured memory, not model training or conversational memory.
4. **Personality.** Courage/sociability/diligence and skill influence a deterministic
   shortlist (70% settlement urgency, 30% personal fit), up to three work options
   plus personal recovery/free time. Traits, current skill levels and last three
   outcomes are in Laya context; calculated fit/priority numbers are not. No
   secret motives, hidden bite facts or player data are
   sent. This biases choices; it is not a guarantee of human-like personality.
5. **Event replanning.** Stock/delivery, wounds, energy bands, roster, staffing,
   weather/day-night, raids and actual outcomes change a bounded scene signature.
   Old pending choices are cancelled, idle residents reconsider after a two-second
   debounce instead of a whole cooldown. Expensive target scans are cached for
   30 real seconds (max 16 windows / 16 dry plants / 16 ripe plants stored);
   stock/context refresh is five seconds, actual work results invalidate targets.
   Geometry/object changes without a direct event are found on the periodic scan.
6. **Honest diagnostics.** NPC panel shows task/progress, task basis, planner
   status and last outcome with partial progress. Settlement panel shows shared
   priorities/reservation count/resource blockers. Unknown storage/window data is
   labelled unavailable rather than empty. No generated model rationale is
   presented as the cause of a decision. Inference unavailable/uncertain/busy are
   distinct from movement/action/resource failures.

Goals finish on confirmation. Game-time deadlines and a 30-real-minute watchdog
(two hours for scheduled meal/daily farm-yield tasks) are safety limits: expiry
means failure, not completion. No movement/action progress for 60 real seconds
releases a physical task. An unconfirmed animation at the target also cannot stay
stuck forever. A new generation, departure, danger or player order releases it.
Restart discards old physical directives/tasks, retains memory and restores old
0.9 role leases to idle. A-Life still owns immediate safety, movement and combat.
No model-supplied item spawning, free medical supplies or neural bypass of the
existing resource/work pipeline; third-party A-Life sources are unchanged.

No inference on clients. No model on player PCs. Existing clients still need the
updated Workshop Lua files because `DoLuaChecksum` remains enabled. Publish the
whole 0.1.16 ZIP to item **3812237939** before updating the game server. Never copy
unpublished server Lua into the live installation.

## Architecture / extension

`server/ZondreAI/ZA_Bridge.lua` is settlement-independent: adapter kind, actor key,
context, action whitelist, validity callback and application callback. It owns
bounded slots, session IDs, cancellation, deadlines and confidence checks.
`ZS_SmartPlanner.lua` owns eligibility, event signatures, validated model choices
and lifecycle. `ZS_SmartBoard.lua` owns needs, offers, reservations, personality and
bounded memory. `ZS_SmartTasks.lua` owns concrete execution/progress/deadlines.
Later enemy/zombie adapters can reuse the interface without touching settlement
code, but need their own policy, threat validation, executor and explicit Python
adapter allowlist entry. No enemies/zombies use Laya in this version.

The Lua side uses PZ 42.21's `getFileWriter/getFileReader` (confirmed against its
actual JAR). The cache path is `Zomboid/Lua/ZondreAI`. Eight fixed request/reply
slots, up to four residents checked every two real seconds, at most ONE new
inference admitted per batch and one pending request per actor. Normal decision
cooldown is 60 seconds, successful completion allows a new choice after five
seconds, interruption/failure after 15 seconds (target memory still applies).
Events debounce reconsideration. All occupied replies are polled every 500 ms
(bounded eight slots, no empty-slot IO). Total request TTL is 15 seconds.
An uncertain/timed-out/absent/busy bridge uses fresh eligible board work at home;
stale state, cancellation, danger and player orders never trigger work fallback.
If no work is eligible, ordinary A-Life remains in control;
global exponential backoff caps at 120 seconds. Slot files are overwritten, not
accumulated. Python maintains at most eight seen IDs.

The single-threaded bridge calls `/v1/systemone` on private Laya, explicitly
`model=multilingual`, timeout 3 seconds. It rejects truncation and malformed
answers. Schema 2 returns the full distribution; Lua revalidates it and uses
normalized entropy <=0.95 and relative winner margin >=0.25. Home work uses a
normalized board score plus 0.10 log p; other intentions stay off that scale.
Legacy replies retain the old 0.60/0.15 gate. All choices recheck role, generation,
membership, home, danger and prerequisites. These heuristics are **not proof of
decision quality**. Laya's `confidence` is not the same as `answer_confidence`; the worker
uses validated action probabilities. Tune from observed accepted/rejected results,
not from a synthetic latency test. No guarantees of clever gameplay behavior.

## Private service preparation (not automatically deployed)

`compose.yaml` is a separate server service, not Workshop content. Intended host
layout matches the existing game and Laya installation. Run in Dokploy or a managed
host Compose project. Deploy Laya first; the network must already exist.

Before deploying, provision ONLY the mailbox directory in the game container,
as LinuxGSM UID/GID 1000, mode `2770` (setgid). For the current installation:

```sh
docker exec -u linuxgsm game-servers-project-zomboid-mgfhh1-zomboid-1 \
  mkdir -p /data/Zomboid/Lua/ZondreAI
docker exec -u linuxgsm game-servers-project-zomboid-mgfhh1-zomboid-1 \
  chmod 2770 /data/Zomboid/Lua/ZondreAI
```

Bridge UID 10001 reads Laya's existing read-only secret (0400 owner 10001), with
supplementary GID 1000 for the mailbox. Its atomic replies are mode 0660 in the
setgid directory, readable by the game. Game requests are created by UID 1000.
Mount only the mailbox and secret, not the world, RCON credentials, Docker socket
or entire `/data`. No published ports, capabilities or writable rootfs. External
network `ai-services-laya-hobnux_default`, alias `laya:8000`; 0.25 CPU / 128 MiB;
restart unless stopped; logs 2 x 5 MiB. Validate actual UID/GID before deployment
if the host layout changes. No key rotation or credential copies required.

The game works normally with the switch off even if neither bridge nor Laya is
running. A switch enabled without a bridge uses validated deterministic home work
after timeout, and existing trait-based road fallback. An
already accepted goal may finish before returning to idle if inference goes
offline; player orders still cancel it immediately. Stop the bridge and set the
setting false on the next controlled game restart to disable the feature fully.

## Verification

Version 0.1.16 verified on **2026-10-08**: 555 Lua tests, 20 Python bridge/audit/report
tests and 13 builder tests pass. Actual PZ Kahlua compiles 78 settlement Lua files
and passes 21 mailbox tests plus four board policy checks. No live multiplayer
rollout or new model-quality benchmark is claimed for this release.

Development checks: core queue plus memory/claims/personality policies
also run in actual PZ Kahlua; all settlement Lua is compiled there. Full Lua/A-Life
regression, goal/resource/receipt/event/UI tests, Python bridge/audit/report tests and
13 Workshop-builder tests are run before packaging. Game-world/live multiplayer
validation still requires publication, private bridge deployment and controlled
server startup. Nothing here installs unpublished Lua into the live game.
the Python mailbox worker was exercised against the deployed Laya service using
temporary synthetic files inside its container (not the game/world mailbox).
With low settlement food and an available farming choice it selected `farmer`,
probability 0.7313, margin 0.4838; mailbox round trip 128.71 ms for that one sample.
The temporary directory was removed. This is a schema/transport smoke test,
not evidence of live multiplayer behavior or general decision quality.

```sh
bash tools/lua-test.sh
python3 -B -m unittest discover -s services/laya-bridge -p 'test_*.py' -v
```

`tests/NativeAIRunner.java` compiles the settlement Lua and runs core tests under
the actual Project Zomboid Kahlua in a read-only, network-isolated Java container.
Use a read-only local game runtime with `projectzomboid.jar` and `stdlib.lua`;
working directory must be that runtime. Native tests mock file IO, not the game
world. Stock Lua integration tests use the local A-Life reference checkout.

Admin Settlement diagnostics: `laya enabled=... submitted=... accepted=...
rejected=... timeout=... io=...` plus task completed/failed/interrupted/replan
counters. Generic bridge counters, disagreement/fallback and confirmed outcome
counters now persist as `smartMetrics` in the world ledger; planner tick counters
remain runtime-only. Private diagnostic files rotate at two 5-MiB files maximum;
`python /app/report.py /mailbox/audit` joins retained decisions and outcomes. The model's
availability is not implied by the setting being enabled. Check acceptance and
real in-game jobs after the Workshop update and controlled startup. A server-only
synthetic inference test cannot substitute for multiplayer gameplay verification.
