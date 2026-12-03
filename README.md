# ZondreExtra

Project Zomboid (Build 42.22.2) extensions for the Zondre server.

Current prepared bundle **0.1.18** adds WhiteChor 0.5.16, an optional Project A-Life faction with processions, aid shelters and supply caravans. See the [component and migration guide](mods/white-chor/README.md).

Version 0.1.17 targets Project A-Life 1.5.4 for Settlement. Followers already riding with an A-Life crew keep their seats.

Version 0.1.16 added measurable Laya decisions, safe work fallback,
hybrid work ranking and occupied-slot polling; see [decision policy](mods/zondre-settlement/DECISIONS.md).
Includes contextual nearby-owner decisions (including
followers) and real weapon/ammunition handover. See [companion behavior and equipment](mods/zondre-settlement/COMPANIONS.md).
Includes contextual road dilemmas, physically confirmed
social decisions, persistent multi-step intentions and evidence-aware rumor memory.
See [cognition details](mods/zondre-settlement/COGNITION.md). Includes goal-driven smart tasks, shared settlement
priorities/reservations, persistent bounded outcome memory, personality-aware task
shortlists, event-driven replanning and honest UI diagnostics. Includes opt-in Laya smart settlement NPCs
(a server-startup setting for all settlements, no player/per-NPC switches).
See [the integration guide](services/laya-bridge/README.md). The private bridge
is a separate server service, never shipped to Workshop. Existing player orders
and A-Life combat remain authoritative. Includes 0.1.11: Blackout predators physically retreat to
indoor shelter one game hour before dawn. Sunlight progressively damages outdoor
creatures until native death; no daylight despawn or teleportation. Seasonal
sunrise/sunset are respected. Outdoor spawning stops during the retreat window.
This replaces the unpublished 0.1.10 removal approach.
Includes 0.1.9, which adds ZondreZombieDismemberment, a multiplayer
fork of Zombie Dismemberment (the server decides cuts and tells nearby players,
corpses keep their outfit, lost gear goes to the corpse, A-Life NPCs are left
alone); see [its README](mods/zondre-zombie-dismemberment/README.md). Includes 0.1.8,
which adds ZondreHereGoesTheSun, a 42.21 fix of
Here Goes the Sun (god rays, gentler storm mood, daily sunsets on the server);
see [its README](mods/zondre-here-goes-the-sun/README.md). Includes 0.1.7, which
adds the new ZondreSettlement component
(A-Life settlements: territory, recruitment, roles, supply runs, economy, traitors,
guests and raids, relationships, hidden bites, personal requests, supply runs as
stories: forks on the road, rescues, rumors, reports; traitors 2.0: evidence,
false clues, collusion, raid-night inside men, deals; skills, medic / cook /
builder / radio / night-watch roles, fatigue, a base recognised from its objects,
harvest, whole-group recruitment; a tabbed panel with relationships, co-owners,
map markers and run destinations picked on the map, Russian typed text in Talk;
a key and a HUD button for the window, first steps and one-time hints, important-only
pop-ups with an unread count, greyed-out orders with reasons).
Includes 0.1.6's dedicated-server horde fix and 0.1.5's bounded Blackout/Mutants
A-Life wrapper chain.
See [CHANGELOG.md](CHANGELOG.md). Update the existing Workshop item, then
fully restart clients after the server is updated; no live hotfix is included.

```
mods/                     one source folder per component mod (B42 layout)
  zondre-wandering-zombies/
    Contents/mods/ZondreWanderingZombies/{common,42}
    tests/                Lua tests for this mod
  zondre-blackout-predators/
    Contents/mods/ZondreBlackoutPredators/{common,42}
    tests/                NPC ownership and night/UV handoff tests
  zondre-the-mutants/
    Contents/mods/ZondreTheMutants/{common,42.20,42.21}
    tests/                NPC ownership and special-action handoff tests
  zondre-settlement/
    Contents/mods/ZondreSettlement/{common,42}
    tests/                settlement tests against the real A-Life sources
  zondre-here-goes-the-sun/
    Contents/mods/ZondreHereGoesTheSun/{common,42}
    tests/                storm mood, daily palettes, god rays
  zondre-zombie-dismemberment/
    Contents/mods/ZondreZombieDismemberment/{common,42}
    tests/                cuts, corpses, MP protocol, memory; native Kahlua checks
  white-chor/
    Contents/mods/WhiteChor/{common,42}
    tests/                native Kahlua regressions and Workshop validation
upstream/                 pristine third-party mods we fork (for diffs)
services/laya-bridge/      private inference bridge, deployment and tests (not Workshop content)
tools/
  build-workshop.sh        builds one ZondreExtra Workshop package ZIP
  lua-test.sh             runs every mods/*/tests/test_*.lua in Lua 5.1 (Docker)
  testlib/                dependency-free test runner + fake PZ runtime
alife/                    Project A-Life sources, local reference only (git-ignored)
workshop/                 metadata and component list for the combined package
dist/                     generated ZondreExtra.zip (git-ignored)
```

## Единая сборка для Workshop

```bash
bash tools/build-workshop.sh
```

Архив: `dist/ZondreExtra.zip`. Это **один Workshop item** с семью независимыми
Mod ID, а не отдельная публикация каждого форка. Инструкция первой загрузки,
обновлений и статуса разрешений: [workshop/README.md](workshop/README.md).
Повторная сборка заменяет только сгенерированный ZIP; публикация/сервер не меняются.

## Tests

Blackout Predators adaptation and its rights/deployment status are documented in
[mods/zondre-blackout-predators/README.md](mods/zondre-blackout-predators/README.md).
It is a separate component of Workshop item `3812237939`, installed alongside
ZondreWanderingZombies. Keep third-party snapshots private pending redistribution permission.

```bash
tools/lua-test.sh
```

The full integration suites read local copies of
Project A-Life 1.5.4 (item `3803984183`, manifest `2865504447189745152`),
with its `mods/ProjectALifeNPCs` directory under `alife/`, and Zombie
Dismemberment (item `3811483602`, manifest `5289318737283597252`), with its
`mods/` directory under `upstream/zombie-dismemberment-3811483602/`.
The Workshop builder only includes the seven component mods.

The script uses Docker to build a tiny `alpine + lua5.1` image on first run,
syntax-checks every Lua file (`luac -p`) and runs the suites. `VERBOSE=1` prints
the mods' own log output. A single file: `tools/lua-test.sh mods/<mod>/tests/test_x.lua`.

The fake game VMs intentionally have no global `next`, matching native Kahlua.
For native client-runtime regression checks (matching game jar and stdlib.lua):

```bash
bash mods/zondre-wandering-zombies/tests/run-native-executor.sh /path/to/pz-runtime
bash mods/zondre-blackout-predators/tests/run-native.sh /path/to/pz-runtime
bash mods/zondre-the-mutants/tests/run-native.sh /path/to/pz-runtime
bash mods/zondre-zombie-dismemberment/tests/run-native.sh /path/to/pz-runtime
```

These scripts use networkless, read-only, resource-limited Docker containers.
They do not access the production world. Engine objects/events are fixtures;
native execution does not replace an actual multiplayer client smoke test.

`tools/testlib/pz_env.lua` fakes the engine surface our mods use (Events, ModData,
SandboxVars, clocks, ZombRand, zombies with pathing/movement, players, SP / MP
server / MP client VMs with server→client commands, restart with persisted modData).
Fake objects answer unknown method calls with `nil`, so add explicit methods only
where a test needs real behaviour.

## Zondre Settlement

Own component (not a fork): State of Decay-like settlements on top of Project
A-Life — claimed territory, NPC recruitment with their own decisions and hidden
motives, roles, supply runs, food/water economy, traitors, and a world that
comes to the gate as the place gets known: guests, traders, spies, staged raids;
morale remembers what happened; supply runs become stories (choices on the road,
trapped runners waiting for rescue, rumors, reports); traitors leave evidence,
frame others, plot in pairs, open the doors on raid night and bargain; settlers
have skills that grow with the work, get tired, and the base's beds, kitchen,
generator, rain collectors, radio and fence matter. Mechanics, design and
the live-server checklist: [mods/zondre-settlement/README.md](mods/zondre-settlement/README.md).
On the server add `ZondreSettlement` to `Mods=` (Project A-Life must be enabled).

## Zondre Wandering Zombies

The Mutants adaptation, limitations and redistribution status:
[mods/zondre-the-mutants/README.md](mods/zondre-the-mutants/README.md).

Fork of [Wandering Zombies](https://steamcommunity.com/sharedfiles/filedetails/?id=2983905789)
by Ryuku (Mod ID `WanderingZombies`), based on its 42.18 branch. Mod ID
`ZondreWanderingZombies`, incompatible with `WanderingZombies` / `WanderingZombiesWIP`.
Lua file names, global functions and `SandboxVars.WanderingZombies.*` are kept, so
existing server settings carry over and Project A-Life's own Wandering Zombies
adapter still installs on top.

What the fork changes (every change in upstream files is marked `-- Zondre:`):

- **Project A-Life NPCs are left alone.** `shared/ZWZ_ForeignActors.lua` recognises
  A-Life shells by `modData.ProjectALifeOwned/ProjectALifeActor` and the `ALifeUID` /
  `ALifeActor` animation variables (A-Life stamps both on clients). NPCs are never
  registered, grouped or pathed; one stamped later drops out on the next pass.
- **Recovery after restarts.** Registration is keyed to a per-session token instead
  of a persistent `modData.rwzDelay` flag, which used to keep zombies with surviving
  modData out of wandering and hordes forever.
- **Gradual horde growth** (`client/ZWZ_HordeGrowth.lua`): a new horde starts as a
  seed, gathers nearby loners, then each leader recruits one loner per interval;
  loners next to a horde with room hold position; a size cap applies to recruiting
  and merging.
- **Horde cohesion** (`client/ZWZ_HordeCohesion.lua`): wandering hordes keep a
  heading, leaders wait for stragglers, stragglers get catch-up paths.
- **Server-side hordes** (`server/ZWZ_HordeBrain.lua`, see below): the server forms
  and leads hordes for every zombie, whichever client simulates it.

Growth and cohesion are configured on the sandbox page **"Wandering Zombies: Zondre
Hordes"** (`SandboxVars.ZondreHordes.*`, defaults in `shared/ZWZ_Config.lua`). With
both `Growth` and `Cohesion` off the mod behaves like upstream. Hordes themselves
still need the upstream option *Wandering Zombies: Hordes → Hordes* enabled.

### Server-side hordes

In B42 multiplayer a zombie is simulated by the client that owns it (the server
copy only mirrors it), so a path set on the server does not move it. Project
A-Life drives its NPCs the same way: the server decides, the owner executes.

```
server: ZWZ_HordeBrain                       owning client: ZWZ_HordeExecutor
  scans getCell():getZombieList()              finds the zombie by onlineID
  seeds hordes (densest spot leads),           applies the order if it owns the
  grows / merges / leads them (growth,   -->   zombie and it is idle -> wzDoPath
  cohesion, flee / homing / wander)            marks it managed (TTL 30 s)
  batches orders per getOwnerPlayer()    <--   reports zombies that got a target,
  pathes zombies nobody owns itself            were alerted or became NPCs ("busy")
```

- One horde can mix zombies of several players, and survives a change of owner:
  the brain notices the new `getOwnerPlayer()` and resends the current order.
- A leader that gets a target hands the horde over to its closest follower.
- Lone zombies keep the upstream client logic; a client leaves alone only the
  zombies the server manages (horde members and loners held for recruiting).
- If the server stops talking about a zombie (restart, mod off, new owner), the
  client lets go of it after 30 s and the loner logic takes over again.
- Busy reports are accepted only from the zombie's current owner.
- State is in memory only; after a restart hordes form again within seconds.
- Singleplayer runs the same brain, which applies its orders directly.

`ZondreHordes.ServerHordes` (sandbox *Server-Side Hordes*, on by default) switches
it. Off = upstream client-side hordes, where each client groups only the zombies
it owns: the fallback if server-led hordes misbehave on a live server, without
reinstalling the mod. Internal tuning (scan rate, intervals, TTLs) is
`ZWZConfig.server` in `shared/ZWZ_Config.lua`.

### Publish (combined package)

Use the combined [Workshop build](workshop/README.md), not an independent item
for this component. Resolve upstream permissions first, then upload ZondreExtra
and keep its one assigned Workshop ID for all future updates.

### Deploy to the server

In the server config (`servertest.ini`, or the env of the PZ service in Dokploy):

- remove Wandering Hordes: `WanderingHordesCore` and its preset from `Mods=`,
  `3759920384` from `WorkshopItems=`;
- remove the original Wandering Zombies if enabled: `WanderingZombies` /
  `2983905789`;
- add `ZondreWanderingZombies` to `Mods=` and the new Workshop ID to `WorkshopItems=`.

Existing `WanderingZombies` sandbox values stay valid; the `ZondreHordes` page
starts with its defaults.

The server log gets a line every minute from the horde brain:
`[ZondreHordes] tracked=N hordes=H members=M held=X busy=B managed=K orders=O messages=S sendErrors=E busyReports=R lapMs=L`
(`hordes > 0` and growing `messages` = hordes are led and orders reach clients;
`lapMs` = how long one pass over all loaded zombies takes, `sendErrors` should stay 0).
Each client's `console.txt` still prints the loner logic line every 10 s:
`zombies: N[...], hordeLeaders: X, hordeWaiting: Y` (leaders/waiting stay 0 with
server-side hordes).
