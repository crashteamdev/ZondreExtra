# Changelog

## Unreleased

- ZondreExtra 0.1.18 includes WhiteChor 0.5.16 as an optional component. Enable
  `WhiteChor` after `ProjectALifeNPCs`. Existing choir saves and sandbox options
  use the same keys as the standalone mod. See the [migration guide](mods/white-chor/README.md#подключение-на-сервере).

- ZondreExtra 0.1.17 targets Project Zomboid 42.22.2. Settlement 0.13.1
  declares its Project A-Life dependency and leaves crew members in their A-Life
  seats, including when A-Life takes a seat during settlement boarding. Existing
  settlement passengers continue their trips using their saved records.
  Equipment loads its A-Life weapons dependency during server Lua initialization.
  The Workshop archive includes the animation directories scanned by the 42.22
  loader. All twelve Puker floor sprites retain their original tile definition (7015).

- **ZondreSettlement: followers ride along.** When the leader gets into a
  stopped vehicle, settlers following them within 20 tiles walk (or run) to the
  door of the nearest free passenger seat, the door opens, they get in with the
  passenger's enter sound and the door shuts; when the leader gets out they get
  out one after another by their own doors (another door if blocked), facing
  away from the car, and follow on foot again. Never the driver's seat; a seat
  with a player or things on it is taken; a locked door is waited at ("It's
  locked! Open the door.", 20 s); no room or a car that drives off leaves them
  on foot with a word. A new order on the way gets them out at the next stop.
  An A-Life NPC is a zombie shell and cannot sit, so a rider is its record:
  parked through A-Life's own `SpawnService.dehydrate` (equipment and health
  kept), moved with the car, held out of A-Life's population
  (`Population.nearEnough` hook), and spawned at the door with
  `SpawnService.request`. Door state goes through `transmitPartDoor`; the door
  animation/sound and passenger sounds, which the game does not sync, are sent
  to clients within 60 tiles (`rideFx`, client `ZS_RideFx`). Vehicle speed is
  measured from its movement (a dedicated server does not drive a client's
  car). Rides persist in the ledger: after a restart they continue in the car
  the leader sits in; a leader who logs off in the car leaves riders waiting
  5 minutes. A bitten rider turns only after getting out. Sandbox
  `FollowersRide` (default on), panel tag "in the car", 27 tests in
  `tests/test_ride.lua`. Vanilla calls checked with javap on 42.21; not yet run
  on a live server (README checklist 44).

- **ZondreSettlement: the settlement counts everything on its territory.**
  Storage is every container on the territory, on every floor and in the
  basement (B42 chunk min/max level), plus the trunks of cars parked inside,
  bags dropped on the floor and the bags inside containers (3 deep); the marked
  storage and depot still come first and still receive the finds. Container,
  water and car spots are found by a walk over the whole territory, kept in
  memory and refreshed every 3 game hours. Water now comes from wells (they were
  taken for rain collectors and missed), barrels, collectors and plumbing with
  water in the pipes through the game's `hasWater/getFluidAmount/useFluid` (which
  also syncs the object); puddles and lakes are left out, tainted water is drunk
  only when there is a stove. The daily building scan no longer stops after
  ~3000 tiles and sees every floor. Tile properties use the 42.21
  `PropertyContainer:has/get` (the old `Is/Val` silently failed, so beds by
  `BedType`, workbenches by `CustomName` and walls by flags were never seen).
  In MP a bag lying in a crate is resent whole after something is taken from
  it. Not yet run on a live 42.21 server (README checklist 42).

- **ZondreExtra 0.1.16 / ZondreSettlement 0.13.0: measurable Laya decisions.**
  Full validated choice distributions (mailbox schema 2), normalized entropy and
  relative margin replace fixed winner thresholds for the new protocol. Distinct
  instructions for home, road and nearby decisions; no board priority/personal-fit
  numbers in model option descriptions. Occupied reply slots are all polled every
  500 ms. Uncertain home choices and timeout/IO/backoff/queue failures use fresh,
  eligible board work; orders, cancellation, danger and stale generations never
  trigger that fallback. Comparable work uses normalized board score + 0.10 log p;
  cognitive/contextual choices are not put on that numeric scale.
  Persistent world counters and bounded member outcome provenance; private audit
  links inference, actual application, task/context start and real completion.
  Audit is two 5-MiB files plus 128 overwritten event slots, with no raw state or
  credentials. Read-only report separates proposal disagreement, executed choice,
  fallback source and missing/rotated outcomes. These are observational measures,
  not a claim of model quality or a causal A/B test. Update the private worker
  alongside Workshop; no live-server hot patches or new enemy/zombie adapters.

- **ZondreExtra 0.1.15 / ZondreSettlement 0.12.0: nearby reasoning and equipment.**
  Laya can select bounded tactical intentions while following or freely near an
  owner: spacing, close protection, withdrawal, self dressing, brief recovery,
  help with real dressings, room inspection and one native local supply search.
  Detours need no per-action permission, but danger, moving/running owner, floors,
  range, group cover, orders and TTL are checked again before/during execution.
  Native A-Life combat and emergency safety remain authoritative.
  Owner-only weapon/ammunition handover uses real item IDs, native selection,
  actual loaded/reserve ammunition and bounded generation-bound replication.
  Wrong-caliber native reserve slots are not converted into free ammunition.
  The private bridge additionally accepts `settlement_context`.

- **Blackout Predators 0.1.6: Volatiles no longer walk around by day in MP.**
  The owning client only knew a zombie was a Volatile from the server's
  record; without it (late/lost sync, expired probe hold, lost identity after
  virtualization, outfit-pool impostor) the zombie ran vanilla AI, and the
  server never applies sun damage to client-owned zombies. Outside Volatile
  hours the owner now keeps any Volatile-looking zombie passive and burns it
  outdoors; hunting hours hand it back to vanilla AI. Needs the Workshop update
  on server and clients (shared + client Lua).

- **ZondreExtra 0.1.14 / ZondreSettlement 0.11.0: four cognition extensions.**
  Contextual existing road choices with player-first cancellation and timeout
  fallback; physically confirmed social support/reconciliation/distance/help;
  persistent care/home-preparation intentions; bounded knowledge separating
  hearsay, testimony and observation. Hidden rumor truth stays out of model
  context. One-off safe cache verification, source trust and uncertainty warnings.
  Private bridge supports `settlement_story`. Critical settlement work takes
  precedence over new social/rumor goals. No third-party NPC source modifications.

- **ZondreExtra 0.1.13 / ZondreSettlement 0.10.0: all six smart-NPC improvements.**
  - Concrete goals replace five-minute role leases: two selected windows, one
    specific crop/patient, one perimeter circuit, the next meal/radio report/farm
    yield or energy recovery to 60. Native failures and stalled movement never count
    as success. Existing work/resource handlers still perform the actual effects.
  - Shared priority board, exclusive target reservations and staffing quotas;
    dangerous wounds outrank low-priority chores. Active patrol/radio work yields
    to substantially more urgent needs. Player orders are always authoritative.
  - Last eight outcomes persist per member; failed target/context gets a bounded
    retry cooldown. Changed supplies unlock resource-related retry immediately.
  - Courage/sociability/diligence and skill affect a deterministic top-three task
    shortlist AND Laya context; secret motives, hidden bites and player data are
    not exposed in task diagnostics or sent to the model.
  - Changed stock, wounds, energy bands, roster, day/night/weather, raids and task
    results invalidate stale pending choices and debounce a new plan. Cached target
    scans are bounded; no new per-tick world-wide scanning or blocking HTTP.
  - NPC panel shows goal/progress, task basis, status and last outcome; settlement
    panel shows priorities/reserved targets/resource blockers. No generated rationale
    is presented as an actual explanation of the model's thinking.
  - Startup-only `SmartNPCEnabled=false` remains server-wide. Restart discards old
    physical tasks/directives, preserving outcome memory; old 0.9 role leases restore
    to idle. No live game update or third-party A-Life source patch is included.

- **ZondreSettlement 0.9.0: the cleaner.**
  - New role "Keep the base clean" (skill `clean`). Bodies are carried to a dump the
    owners mark outside the territory (mouse tool, `DumpMaxDistance`), after
    `CleanerCorpseDelayHours` so they can be searched first. Blood and grime are washed
    off with bleach or cleaning liquid and a mop, broom, sponge or rag from the storage;
    junk (empty cans, broken glass, litter) goes into garbage bags; graffiti comes off
    with petrol (`CleanerGraffiti`). The amounts match the vanilla cleaning actions.
  - Server-side engine calls that sync themselves: `removeBlood`, `removeGrime`,
    `removeGraffiti`, `becomeCorpseItem`, `tryAddCorpseToWorld`,
    `transmitRemoveItemFromSquare`. The territory is swept a slice at a time, and only
    while someone is a cleaner.
  - Panel: mess counters, the dump on the Territory tab and on the map, "what is missing",
    a hint for bodies lying around. EN/RU.
  - Smart NPCs: a `clean_up` offer with up to three reserved dirty spots (bodies first);
    a body counts only once it is at the dump; not offered without supplies or a dump.

- **ZondreExtra 0.1.12 / ZondreSettlement 0.9.0: Laya integration.**
  - `SmartNPCEnabled=false`: one server-startup setting for all settlements;
    no per-NPC or player-owned toggles. With it off there is no mailbox IO or inference.
  - Eligible idle residents at home choose temporary jobs (rest, patrol, farming,
    cooking, medical help, boarding or radio), constrained by actual prerequisites
    and existing role quotas. Explicit orders, follow, quarantine, supply runs,
    raids, exhaustion and combat are not delegated to the model.
  - Generic bounded server decision mailbox, private single-flight Laya bridge,
    choice/probability checks, generation/session/TTL validation, cancellation,
    timeout/backoff and ordinary A-Life fallback. No HTTP on the game thread,
    no API keys/endpoints in client Lua or Workshop. Startup restores saved leases.
  - Settlement diagnostic includes inference counters. Engine is reusable for
    future adapters, but enemies and zombies are not enabled in this release.
  - Native Kahlua queue tests, real A-Life settlement tests and Python worker tests.

- **ZondreSettlement 0.8.2: the recruit as a companion.**
  - A recruit who said yes now actually follows. On a live MP server they used to
    "do their own thing": a refused path returned nothing and A-Life's own stance /
    idle life took over; a new member kept the plan A-Life had for them; an alarm or
    support call of their old outpost ran before every module. Now the follower
    tries the leader's spot and half the way, then waits (`follow_wait`); a new
    member drops the old plan; old-outpost calls are wiped on the server and on
    the executing client.
  - Bodyguard: a zombie going for the leader (or within 6 tiles of them) is the
    follower's threat even unseen; the follower stays on a 12-tile leash around
    the leader and follows again after the fight.
  - Home on their own: a member with a home role outside the territory walks home
    in 30-tile legs while loaded, or appears at home after distance / 300 tiles
    per hour while unloaded (journal entry). A follower who lost the leader
    (offline or 150+ tiles away for half a game hour) heads home.
  - Traitors: a striking or fleeing follower is no bodyguard (no leash, no guard
    threats, not led, not "lost", not walked home); stealing and casing the
    storage need the schemer on the territory (no more emptying it from afar).
  - Betrayal on the road (`TraitorRoadBetrayal`, on by default): a schemer
    following an owner alone, far from the base (60+ tiles, no settler within 25),
    best at night or with the owner hurt: an infiltrator turns on them (after
    probation), a thief (even on probation) or a non-violent infiltrator slips away.
  - Diagnostics: `[ZS] module <side> <uid> <reason>` once per member and reason,
    a daily `[ZS] module ... why=...` summary. New suite `test_follow` runs the
    real A-Life decision loop (SP and an MP executing client).

## 0.1.11 — 2026-10-05

- Replaces unpublished 0.1.10 daylight deletion with physical retreat and
  native solar death. Blackout component 0.1.5 stops hunting 60 game minutes
  before the earlier of configured day start and the engine's seasonal sunrise.
- Nest creatures return home; stuck creatures and ambient creatures seek nearby
  loaded interiors. No daytime distance/timeout removal or teleportation.
- Outside during the engine's solar day: progressive health loss, full health
  lasts 10 game minutes by default. Native simulation owner applies damage and
  Kill, normal death cooldown applies. Server mirrors/remote clients do not
  duplicate damage. Indoor rooms protect; lost health is not restored.
- Does not ignite creatures/buildings, simulate window shadows or attenuate
  damage for clouds. Two sandbox options tune retreat lead and lethal exposure.
- A-Life hunting, old client roam records and UV prediction cannot override
  pre-dawn retreat. Native Kahlua and stock Lua tests cover the new lifecycle.

## 0.1.10 — 2026-10-05 (unpublished, superseded by 0.1.11)

- Blackout Predators component 0.1.4: strict daylight confinement. Outdoor
  creatures retire immediately, including UV/alert/sleeping states restored
  from a save. Nest creatures keep their exact slot for concealed recovery;
  ambient/debug creatures no longer walk through the one-hour flee grace.
- No daytime spawning at outdoor nest coordinates. Indoor nest sleep and
  intrusion response, nighttime hunting and A-Life ownership fences remain.
- Added stock Lua and native Kahlua regression coverage. Publication and a
  coordinated server/client update are required; no production hot patch.

## 0.1.9 — 2026-10-05

- New component **ZondreZombieDismemberment 0.1.0** (Mod ID `ZondreZombieDismemberment`,
  fork of Zombie Dismemberment [B42.21] by ChokoGrimes; do not enable with
  `ZombieDismembermentB42`):
  - corpses keep their outfit: stumps moved to the `ZedDmg` body location, so they
    no longer push vests, coveralls, full suits, costumes and bulky jackets off the
    corpse, and long-sleeved clothes are no longer destroyed on death;
  - multiplayer: the server decides cuts and pushes them to players within 80 tiles
    (on the cut and every 2 s), clients only listen; the owning client makes a
    legless zombie crawl; dismembered zombies are remembered after unloading and
    server restarts (outfit + position, 30 days by default);
  - Project A-Life / Bandits NPCs are never cut, The Mutants and volatiles only with
    a sandbox switch; gear of a lost part goes to the corpse's inventory (sandbox);
    a knife stuck in the jaw is never destroyed; a shove never cuts; stumps on
    reanimated players' zombies;
  - new sandbox options: gear on a lost part, armless zombies stay down, special
    zombies, remember days. RU sandbox texts.
- Other components unchanged.

## 0.1.8 — 2026-10-05

- New component **ZondreHereGoesTheSun 0.1.0** (Mod ID `ZondreHereGoesTheSun`,
  fork of Here Goes the Sun 2.1 by Bass, god rays by SportXAI; do not enable with
  `HereGoesTheSun`):
  - god rays fixed for 42.21: they were squeezed into a 640×480 square ending in
    the middle of the screen (stale screen size from `OnResolutionChange`);
  - storm mood rewritten: follows rain intensity, grey and daylight dimming are
    sandbox percentages relative to vanilla (defaults 40% / 10%, the original
    was 60–100% grey), nights stay dark (the original pinned daylight at 0.85),
    colours come back after *Storm Mood: max hours* (default 6) of rain; uses the
    engine's modded climate channel instead of saved admin overrides;
  - sunset/sunrise palettes are re-picked daily on a dedicated server too.
- Other components unchanged.

## 0.1.7 — 2026-10-04

- New component **ZondreSettlement 0.8.0** (Mod ID `ZondreSettlement`, own mod,
  soft dependency on Project A-Life): claim a house + yard (and extra areas),
  vanilla safehouse members become co-owners; A-Life treats the territory as a
  player base. Recruit A-Life NPCs through the Talk window or the context menu:
  the NPC weighs stance, faction reputation, past help/gifts, its needs, hidden
  character and group ties, and answers yes / yes-if / no.
- Roles: follow, free time, rest, guard post, perimeter patrol, farmer, supply
  runs for a chosen category (live A-Life looting near players, simulated runs
  with wounds/deaths off-screen). Two meals a day and water from the settlement
  storage, morale, people leaving. Hidden thieves/infiltrators who give
  themselves away, can be confronted and may redeem. Farmers water vanilla crops
  (abstract yield if the farming system is not found). Settlement panel and
  journal, EN/RU.
- The settlement lives in a world that comes to it: **fame** (settlers, stored
  wealth, renown from runs/raids/guests, A-Life base heat) brings **guests to the
  gate** (refugees, the wounded with pursuers on their heels, traders with
  one-off swaps, spies sent by raiders who slip away and bring the raid) and
  **raids** (watchers out past the fence that guards may spot and you can kill,
  then a night attack in waves through A-Life's own spawner; fought off-screen
  when the owners are away, a lost raid costs supplies). Fame also feeds
  A-Life's own raid chance through `BaseHeat.target`. Morale now includes
  **memories** of recent events (a death, a beaten raid, a good meal, a gift,
  being accused) that fade over days and are shown in the panel.
- **Inner life**: settlers like or dislike each other (character, shared work,
  a raid survived together): friends and couples lift each other's spirits,
  grieve hard and leave together; rivals quarrel, fight and issue "either they
  go or I do" ultimatums that the owners can defuse by making peace. A wounded
  settler may hide a **bite**: signs in the journal, examine, quarantine (new
  role and spot), or they turn into a zombie at the base. **Personal requests**
  (an item, a talk, a keepsake from their old house, finding a relative who
  then joins as family). A bold, unhappy settler may **challenge** the owners,
  gather supporters, argue with orders and walk out with them unless talked
  down or made deputy. Four new sandbox switches.
- **Supply runs as stories**: while a runner is away something happens on the
  road (a survivor in hiding, a locked store, a horde, a gang's toll, a trader);
  the owners answer from the Settlement menu or the runner decides by character.
  A run gone wrong may leave the runner **trapped**: the A-Life NPC really waits
  at that spot for a day, zombies gather when help comes near, an owner or a
  settler sent to the rescue brings them home. **Rumors** from runners and guests
  (untouched stashes, A-Life's own gang dens, someone signalling for help; some
  false) to send runners to or check yourself. Back home the runner **reports**
  what happened; a new Runs tab in the panel. Four more sandbox options.
- **Traitors 2.0**: every journal line that names someone is a clue against
  them (a witness counts double); clues fade after about six days and the owners
  can only confront a settler with enough of them (`ConfrontEvidence`). Clues
  can be wrong: an honest settler up at night, or a schemer framing a rival or
  the guard in the way (the wrongly accused points back at them). Two schemers
  may team up: alibis, whispers, a faster plan, a joint strike, and a confession
  names the partner. While raiders are coming a schemer may sell the base out:
  on raid night they unlock and open the doors on the raiders' side, then turn
  on the owner or rob the storage. A cornered traitor may bargain: their crew's
  den (an A-Life gang den, or a lie) for their freedom, and an inside man gives
  the raid away. Five more sandbox options.
- **Deeper work**: settlers bring **skills** from their past life (A-Life's
  dialogue register: a soldier keeps watch, a rescuer treats wounds, a worker
  builds) that grow with the work and change the results (loot and risk of runs,
  watering and harvest, raid defense, spotting watchers). New roles: **medic**
  (treats the hurt with the storage's supplies, may find a hidden bite), **cook**
  (needs a stove: the food goes further, hot meals lift the mood), **builder**
  (boards up the territory's windows with planks from the storage), **radio
  operator** (needs a radio: rumors and raiders' chatter), **night watch**
  (sleeps by day, keeps watch at night, raises the alarm). **Fatigue**: work
  tires, tired settlers work worse and grumble, the exhausted sleep it off.
  The base is **recognised from its objects**: beds, kitchen, running generator,
  rain collectors (their water now counts), radio, workbench, infirmary, the
  fence and boarded windows add comfort, safety and raid defense. **Farmers
  harvest** ripe crops into the storage when the game's farming system allows
  it (checked at runtime). Recruitment: hunger is what the NPC carries, only
  NPCs in the fight count your help, and a **group's leader may bring the whole
  group** (a higher bar, room for all, more hidden risk, a former leader who
  argues with orders). The panel's orders are a menu now; skills, rest and the
  base are shown. Four more sandbox options.
- **UI**: the settlement window has real tabs, with a new **Relationships** tab
  (every pair, what it means, "Make peace" for rivals). Territory tab: co-owners
  are added by name and removed from a list, a co-owner can **leave the
  settlement** (only the founder can abandon it). Members tab: **find on the
  map**, **send on a run to a point picked on the map**, repeat runs on/off.
  The vanilla **world map** shows the territory, where the settlers are, where
  runners went, who is trapped, rumors and the places of personal requests
  (drawn over the map, nothing is added to the player's own map). **Russian
  typed text** in A-Life's Talk is turned into the English A-Life understands
  (greetings, questions, orders, trade and the settlement's own lines).
- **Easier to get into**: the settlement window opens with a key (`;` by
  default, rebindable) or a house button on the left of the screen, with a badge
  counting what waits (unread journal, answers, trapped runners, an alarm); without
  a settlement it opens on a new **Guide** tab. **First steps** (found, storage,
  invite, orders, guard post, supply run) tick themselves off as the player does
  them; one-time **hints** when something happens for the first time say where to
  look without giving away hidden mechanics. Only important journal events pop
  up, the rest is counted as unread on the Journal tab. Orders that cannot work
  are greyed out (or marked) with the reason; the members list shows status tags;
  the Territory tab starts with what the settlement lacks. New sandbox option
  `Tutorial`; each player can turn hints and pop-ups off in the Guide tab.
- Fixed after the first live run: the game's Lua compiler mangles every
  non-ASCII character of a `.lua` file, so Russian lines showed as gibberish and
  Russian typed text was never recognised. Russian lines moved to
  `Translate/RU/UI.json`; on a server NPC speech now travels as a key and each
  client renders it in its own language (the Talk reply is swapped too); the
  Russian Talk dictionary works on transliterated code points. A test keeps every
  Lua file of the mod ASCII-only. The settlement window sizes itself to its tabs
  and the screen, buttons fit their text (wrapping into a second row), text is
  larger, and the hint window is easier to notice.
- **Growing the territory**: right-click outside the settlement, "Expand the
  settlement to here", stretches the nearest area to that tile (inside, the same
  menu pulls the nearest edge in), with a preview of the new border and a
  confirmation; any co-owner can do it. The size limit counts overlapping areas
  once, an area lying wholly inside another (a house claimed twice) is dropped,
  and the Territory tab shows "size X of Y". Defaults raised: `MaxTerritoryArea`
  10000 tiles (was 2500, max 60000), `MaxRects` 10 (was 6). The territory on
  the world map follows its real shape on B42's isometric map too (it was drawn
  as a thin box between two projected corners).
- Fixed: sandbox booleans set to `false` (`Enabled`, `TraitorViolence`,
  `RealFarming`, ...) were read as their defaults.
- A-Life integration only by wrapping its public tables (`ZS_Hooks`); settlers
  never use up A-Life's persistent-group cap. Details and the live-server
  checklist: `mods/zondre-settlement/README.md`.
- Wandering 0.1.4, Blackout 0.1.3, Mutants 0.1.2 unchanged.
- Passed 321 Lua regressions (190 for ZondreSettlement against the real A-Life
  sources). Native Kahlua not run for ZondreSettlement (no matching game JAR
  locally); no live multiplayer test yet.

## 0.1.6 — 2026-10-03

- Fix dedicated-server horde discovery: network mirrors update current/movingSq
  but may lack the legacy square used by `isExistInTheWorld()`. The cell-list
  scanner now supplies its membership proof; validity still requires a current
  square, a live actor and no foreign ownership. Outside the scan, server
  presence checks moving-square membership or the loaded cell list.
- Keep client and singleplayer presence/ownership behaviour unchanged. No new
  zombies, population changes, world reset or live hotfix.
- Preserve A-Life, Blackout and Mutants exclusions. Blackout's WZ wrapper now
  forwards a rejection reason as well as the boolean result.
- Add cumulative discovery/rejection counters to `[ZondreHordes]` to distinguish
  unloaded, dead, foreign/special and external-wrapper refusals. These counters
  count observations, not unique zombies; busy actors remain valid/tracked.
- Regression coverage includes unloaded/removed actors, native-compatible
  presence checks, constant-cost scanner discovery and cross-owner MP execution
  with an absent server legacy square.
- Components: Wandering 0.1.4, Blackout 0.1.3, Mutants 0.1.2. Includes all 0.1.5
  improvements; publication and production deployment remain separate steps.
- Passed 131 Lua regressions. Native Kahlua: 12 Wandering presence/executor scenarios, 24 Blackout scenarios,
  36 Mutants scenarios; compiled the mod Lua sources. Package-builder tests: 13.
  Engine-method diagnosis used the matching production JAR in a separate
  networkless container. Multiplayer formation/execution tests use mocked
  engine objects and do not replace a post-deployment live smoke test.

## 0.1.5 — 2026-10-03

- Fix progressive client AI overhead when Blackout Predators and The Mutants are
  enabled together. Their 300-tick retry hooks previously wrapped each other's
  outer functions indefinitely. Shared weak-key provenance now records which
  component has already contributed to a chain, with separate numeric contexts
  for replaced A-Life tables (no strong metadata back-reference to a table).
- Preserve external wrappers, native helper return values and arguments, NPC
  ownership protection, Blackout UV/night rules and Mutants action/sleep leases.
- Cover both branch versions and loading orders, 1000 alternating retries,
  replaced functions/tables and opaque external wrappers. Such an external
  replacement may require one fresh outer adaptation; it does not cause
  repeated growth on subsequent retries.
- Blackout/Mutants components: 0.1.2; Wandering component/gameplay unchanged.
- Passed: 117 Lua tests; native Kahlua compiled 142 Mutants Lua files and passed
  36 Mutants scenarios plus 23 Blackout scenarios; 13 package-builder tests.

Publication and production update are separate steps. Upload to the existing
Workshop item **3812237939**, update the server, and fully restart clients.
This release does not clear an already-running client's old wrappers, reset
the world, change population settings or apply an unpublished server hotfix.
