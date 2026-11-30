# Zombie Dismemberment (Zondre fork) 0.1.0

Fork of [Zombie Dismemberment [B42.21]](https://steamcommunity.com/sharedfiles/filedetails/?id=3811483602)
by ChokoGrimes, targeting PZ **42.21.0** multiplayer. Original snapshot, hashes and
the redistribution caveat: [UPSTREAM.md](../../upstream/zombie-dismemberment-3811483602/UPSTREAM.md).

- Mod ID `ZondreZombieDismemberment`, `incompatible=ZombieDismembermentB42`. Kept:
  item module and names (`ZombieDismemberment.ZD_*`), models, textures, clothing
  XMLs, Lua file names, `SandboxVars.ZombieDismemberment.*` (existing settings carry over).
- The Lua is rewritten (each file says why at the top); stump items moved to another
  body location (`media/scripts/ZD_items.txt`).

## What changed and why

Engine facts below were checked in the decompiled 42.21 `projectzomboid.jar`.

**Outfits changed on the corpse** (the Workshop comment "the clothing he's wearing
change too"). The original wore its stumps on `TorsoExtra` and put a second set of
"death bridge" stumps on `ForeArm_*` / `Calf_*` / `Neck`. When a zombie dies the game
turns its visuals into worn items (`IsoZombie.DoZombieInventory` →
`WornItems.setFromItemVisuals` → `setItem`), and `setItem` drops every item of a
location that is exclusive with the new one: a `TorsoExtra` stump threw bulletproof
and other vests, coveralls, full/hazmat suits, costumes, bath robes and bulky jackets
off the corpse; a `Neck` stump threw off hazmat suits and ghillie tops. One
`TorsoExtra` slot also kept only the last stump. On top of that, since `ForeArm_*`
renders *under* jackets (so the stump's mask could not hide the sleeve), the
original destroyed every long-sleeved shirt, sweater and jacket on death. A corpse
therefore often wore a visibly different outfit than the zombie a second before.

Now every stump is on `ZedDmg` (like vanilla zombie damage models): a multi-item
location, exclusive with nothing, rendered after all clothing, so its masks hide
sleeves and trousers on the corpse too. The same items are used alive and dead; no
clothing is destroyed on death. The original's `ZD_Corpse_*` items stay defined
(also on `ZedDmg`) only so that old corpses load.

**Multiplayer.**

- In 42.21 every player hit on a zombie is replayed on the server
  (`PlayerHitZombiePacket` → `WeaponHit.process` → `IsoZombie.Hit(..., remote)` fires
  `OnWeaponHitCharacter`), critical/shove flags come with the packet, and a zombie
  whose health is 0 after `OnWeaponHitCharacter` dies there (`hitConsequences` →
  `die()`). The server decides every cut, as in the original.
- The server never dresses a live zombie (it does so only on death, from the
  outfit id), so it no longer edits a live zombie's visuals at all. On death it puts
  the stumps and the gear of lost parts into the corpse; the corpse's inventory and
  worn items reach every client in `DeadZombiePacket`.
- State is pushed, not polled. The original made every client ask about every
  zombie it saw, and the server gave each of those zombies a persistent id, kept a
  record per id in global modData forever and then processed all of them every
  tick. Now: `State` right after a cut to players within 80 tiles, `Roster` every
  2 s to each player with the dismembered zombies within 80 tiles (players who come
  later, zombies that come back into view or that the client re-created catch up).
  Clients send nothing. Entries are matched by online id + outfit id (without the
  hat bit) + position, because online ids are reused.
- Crawling and staying down are done by the client that owns (simulates) the
  zombie: crawling/can-walk are taken from the owner's simulation, so the
  original's server-side and non-owner calls were overwritten anyway.
- Zombie modData does not survive unloading (the population manager keeps only
  position, outfit id and a few flags). The server remembers dismembered zombies
  by outfit id + last position and gives the cuts back when a zombie with that
  outfit is loaded within 60 tiles (also after a restart). Records are dropped on
  death and after *Remember dismembered zombies (days)*. The original's singleplayer
  map keyed by outfit id alone gave the stumps to any zombie with the same outfit
  variant ("zombies may spawn already dismembered").

**Other fixes and changes.**

- Project A-Life and Bandits NPCs are never dismembered (they kept shooting with a
  cut-off arm). The Mutants and Blackout Predators volatiles are skipped unless
  *Dismember special zombies* is on: their own full-body models break with stumps.
- Gear on a lost part (gloves, watches, rings, shoes/socks, hats, glasses...) goes to
  the corpse's inventory by default instead of being destroyed (*Gear on a lost
  body part*: in the corpse / destroyed / stays on the body).
- A decapitation no longer takes a hoodie or poncho with the hood up (the whole
  garment), and an item stuck in the head - a player's knife after a jaw stab - goes
  into the corpse instead of being deleted.
- A shove never cuts (the original skipped only shotgun shoves).
- Zombies that render their worn items (reanimated players, zombies that played
  dead) now get the stump too.
- *Zombies without both arms stay down* is a sandbox switch (the original always did).
- A server summary line every 10 minutes:
  `[ZondreDismemberment] live=N records=R cuts=C restored=X deaths=D states=S rosters=T entries=E sendErrors=0`.
  Errors are printed (at most 5 per kind) instead of being swallowed.

## Sandbox (page "Zombie Dismemberment")

Original options unchanged. New:

| Option | Default |
|---|---|
| `RemovedGear` (1 corpse inventory, 2 destroyed, 3 stays on the body) | 1 |
| `NoArmsStayDown` | true |
| `SpecialZombies` | false |
| `RememberDays` (0–365, 0 = forget on unload) | 30 |

EN, ES and RU sandbox texts.

## Tests

- `tools/lua-test.sh mods/zondre-zombie-dismemberment/tests/test_dismemberment.lua`:
  29 scenarios on a fake engine that follows 42.21 (`WornItems.setItem` exclusivity,
  death order, server not dressing live zombies): cuts and gear, corpses keeping
  their outfit (and the same death with the original's item script losing the vest,
  coveralls and jacket), decapitation, gear policies, crawling/staying down,
  re-applying stumps, NPC/special fence, memory across unloads and restarts, the
  multiplayer protocol (range, matching, pending zombies, owner-only crawling,
  clearing look-alikes, quiet server).
- `bash mods/zondre-zombie-dismemberment/tests/run-native.sh /path/to/pz-runtime`:
  `tests/native_checks.lua` in the game's own Kahlua (Java 25). It already caught
  one difference: Kahlua's `%` keeps the sign of a negative number, so the outfit id
  of female zombies needs `math.floor`.

## Not verified in a live game yet

1. Stumps look right alive and on corpses, sleeves/trousers hidden on corpses
   (`ZedDmg` render order and masks).
2. MP: a cut seen by the attacker and by a second player; a player arriving later
   sees it; a legless zombie crawls for everyone; decapitation kills at once.
3. Corpse loot holds the gear of the lost part; the corpse keeps vests/jackets.
4. A dismembered zombie that wandered away comes back dismembered (and after a
   server restart).
5. A-Life NPCs are never cut.
6. The server line `[ZondreDismemberment] ...` every 10 minutes, `sendErrors=0`.

## Deploy

Add `ZondreZombieDismemberment` to `Mods=` (it is inside the ZondreExtra Workshop
item, `WorkshopItems=` does not change). Do not enable the original
`ZombieDismembermentB42` together with it.
