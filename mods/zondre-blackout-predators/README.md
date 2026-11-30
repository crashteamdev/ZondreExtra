# Blackout Predators (Zondre fork) 0.1.6

0.1.6 closes a multiplayer daylight gap. A Volatile without an applied server
record on its owning client (late/lost sync, expired 8 s probe hold, a body
that lost its BP identity, or an outfit-pool impostor) ran vanilla AI by day,
and the server skips sun damage for client-owned zombies. Now, outside Volatile
hours, the owning client keeps any zombie that *looks* like a Volatile passive
(no target/attack) and applies the same outdoor sun damage; at hunting time it
gets vanilla AI back. Ordinary, remote and A-Life zombies are untouched.

0.1.5 replaces the unpublished 0.1.4 deletion approach. Volatiles stop hunting
60 game minutes before configured/seasonal dawn and physically seek shelter.
Outdoor solar exposure gradually removes health (10 game minutes at full health),
with native death and the normal nest death cooldown. Indoor rooms protect; no
instant regeneration, daytime despawn, teleportation or spreadable fire. The
native simulation owner applies solar damage, not server mirrors/remote clients.
Seasonal sunset stops solar damage even before the configured midnight hunt.
Sandbox options: DawnRetreatMinutes and SunLethalMinutes. Update via Workshop,
not a server-only hot patch; live graphical verification is still required.

Local fork of Blackout Predators **1.3.71**, targeting PZ **42.21.0** and
Project A-Life **1.3.15**. Original authors/assets and redistribution caveat:
[UPSTREAM.md](../../upstream/blackout-predators-3766513120/UPSTREAM.md).

Component 0.1.2 (bundle 0.1.5) shares wrapper provenance with The Mutants.
Periodic installation no longer stacks the two adapters indefinitely. Ownership,
night/UV rules and original return values are preserved. Fully restart the game
after updating: old client closures cannot be removed by a server-only reload.

## Structure and identity

- `Contents/mods/ZondreBlackoutPredators/{common,42}` — B42 mod layout.
- `tests/` — regression tests and native Kahlua runner.
- Mod ID: `ZondreBlackoutPredators`, separate from `blackoutpredators`.
- Published as a component of the combined ZondreExtra item, not a separate
  Workshop upload. Build/upload instructions: [workshop/README.md](../../workshop/README.md).
- BP Lua namespace, item types, sounds, animations, sandbox namespace and saved
  state keys are retained. Do **not** enable alongside the original: both own
  those resources. Extended is not included and its original dependency is not
  satisfied by this fork; do not enable it yet.
- Upstream gameplay settings are unchanged: no silent population/strength buff.

## A-Life integration

1. Shared ownership fence reads `ProjectALifeOwned`, `ProjectALifeActor`,
   `ProjectALifeUID`, native `ALifeUID` and `ALifeActor` independently. NPCs are
   excluded even with stale BP metadata, BP-looking clothes or reused online IDs.
   Ambient conversion, outfit repair/recovery, paths, lore, hit/death handlers,
   authoritative client records and removal all obey this fence. Negative
   ownership checks are not cached.
2. Queued objects are rechecked. A late-stamped NPC drops out of repair/retirement
   queues without touching its inventory, ModData, appearance or AI. Corpse
   cleanup also excludes A-Life bodies. NPCs are not relabelled as corpse proxies.
3. An idempotent client bridge wraps A-Life's public HordeRelations helpers.
   Awake `night`/`ambient-night` Volatiles, simulated by this client, can pursue
   and bite NPCs using A-Life's existing targeting/damage system. Ordinary zombie
   behaviour is unchanged. BP health and speed remain BP settings; NPC bite
   damage remains A-Life's normal damage (not a new boosted damage model).
4. Sleep, daylight return/escape, UV and immediate client UV prediction take
   precedence. A-Life cannot wake/repath a protected Volatile or land a queued
   bite. Handoff clears A-Life's own ledger without cancelling BP's escape path.
   Daytime NPC-specific nest intrusion/wake behaviour is **not** added: existing
   BP player/noise/hit wake mechanics remain, and A-Life hunting is night-only.
5. An active A-Life chase/bite is not overwritten by a BP night roam path.
   Remote MP zombies are not driven by this bridge. Optional Wandering Zombies
   validation and final path writes exclude BP creatures/recovery candidates
   from generic hordes on both the server-side brain and client executors.
6. Optional `PZTheMutants.API.isMutant` ownership recognition prevents BP
   converting an already claimed Mutant. This is not full Mutants compatibility.

The bridge relies on A-Life 1.3.15's public functions and its exposed bite
ledger/count. Recheck it when A-Life is updated. It retries installation every
300 ticks and on game start to accommodate mod load order.

## Verification / deployment status

Local stock-Lua suites (from repository root): `tools/lua-test.sh`.
The suite's real A-Life helper check requires the ignored local reference at
`alife/ProjectALifeNPCs/42.20/media/lua/client/ProjectALife/Combat/ALifeHordeRelations.lua`.
Native verification uses the same reference plus a directory containing the
game's **matching** `projectzomboid.jar` and `stdlib.lua`:

```bash
bash mods/zondre-blackout-predators/tests/run-native.sh /path/to/pz-runtime
```

The native script uses the existing `gameservermanagers/gameserver:pz` Docker
image with Java 25; it does not download/install the game or publish the mod.
On 2026-10-03: all **14 Lua files** compiled with PZ Kahlua, **23 Blackout
regressions** passed on native Kahlua, and **73 repository tests** passed in
Lua 5.1 (including the existing Wandering Zombies suites).

Tests use recorded engine fixtures and actual game Kahlua in an isolated,
networkless, read-only Docker container. They do not establish graphical/MP
correctness or performance. A real-client smoke test is still needed: NPC at
night, dawn during pursuit/bite, UV during pursuit, ownership handoff, chunk
unload/reload and reconnect.

The combined Workshop item is `3812237939`. Its 0.1.0 upload was installed and
verified against the ZIP manifest on 2026-10-03. Live startup revealed a Java
getter arity error: `getModData()` received an extra nil argument. Kahlua reports
`expected 0 arguments, got 1` even inside pcall. Version 0.1.1 removes the extra
argument and tests zero-argument getters with strict fixture arity.

Workshop 0.1.1 was subsequently downloaded and verified on production, and
Blackout was re-enabled. Both components are active; the getter error did not
recur. A separate client executor error in Wandering Zombies (missing `next()`
in Kahlua) is fixed in the prepared combined package 0.1.2, pending publication
to the same Workshop item. Do not hot-patch shared/client Lua on production:
publish the new combined ZIP, download identical client/server content and
perform a coordinated saved-world restart with clients reconnecting.
