# ZondreExtra

Project Zomboid (Build 42.21) extensions for the Zondre server.

```
mods/                     one folder per Workshop item (B42 uploader layout)
  zondre-wandering-zombies/
    Contents/mods/ZondreWanderingZombies/{common,42}
    tests/                Lua tests for this mod
upstream/                 pristine third-party mods we fork (for diffs)
tools/
  lua-test.sh             runs every mods/*/tests/test_*.lua in Lua 5.1 (Docker)
  testlib/                dependency-free test runner + fake PZ runtime
alife/                    Project A-Life sources, local reference only (git-ignored)
```

## Tests

```bash
tools/lua-test.sh
```

Needs Docker only. The script builds a tiny `alpine + lua5.1` image on first run,
syntax-checks every Lua file (`luac -p`) and runs the suites. `VERBOSE=1` prints
the mods' own log output. A single file: `tools/lua-test.sh mods/<mod>/tests/test_x.lua`.

`tools/testlib/pz_env.lua` fakes the engine surface our mods use (Events, ModData,
SandboxVars, clocks, ZombRand, zombies with pathing/movement, players, SP / MP
server / MP client VMs with server→client commands, restart with persisted modData).
Fake objects answer unknown method calls with `nil`, so add explicit methods only
where a test needs real behaviour.

## Zondre Wandering Zombies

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

### Publish

1. Copy `mods/zondre-wandering-zombies` to `~/Zomboid/Workshop/` on a machine with
   Steam and PZ B42.21.
2. In game: *Workshop → Create and update items*, pick the item, upload. Keep it
   **Unlisted** (`workshop.txt`); the description credits the original author.
3. Note the Workshop ID it gets.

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
`[ZondreHordes] tracked=N hordes=H members=M held=X busy=B managed=K orders=O messages=S busyReports=R`
(`hordes > 0` and growing `messages` = hordes are led and orders reach clients).
Each client's `console.txt` still prints the loner logic line every 10 s:
`zombies: N[...], hordeLeaders: X, hordeWaiting: Y` (leaders/waiting stay 0 with
server-side hordes).
