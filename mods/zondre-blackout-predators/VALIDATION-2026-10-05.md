# Dawn retreat and sunlight — component 0.1.5 / bundle 0.1.11

The existing logic suppressed daylight attacks but deliberately kept ambient
creatures fleeing for up to one game hour and nest creatures walking home.
The unpublished 0.1.10 deletion approach has been replaced. Creatures now
physically retreat 60 game minutes before the earlier of configured DayStartHour
and seasonal sunrise. Nest creatures return home; blocked routes and ambient
creatures search nearby loaded indoor squares. Outdoor spawning stops during
retreat; no distance/timeout daylight removal or teleportation remains.

Seasonal sunrise/sunset comes from ClimateManager.getSeason().getDawn/getDusk,
verified against the installed game's Java API. Sunlight removes health on the
native simulation owner only (10 game minutes from full health by default).
Kill(nil) follows native corpse/death replication and normal OnZombieDead nest
cooldown, not concealed recovery. Indoor rooms stop damage but do not heal.
It deliberately does not use vanilla fire, clouds or graphical window shadows.

Verified locally on 2026-10-05:

- Whole repository: **384 Lua 5.1 tests passed, 0 failed**; Lua syntax checks pass.
- Native Project Zomboid Kahlua: **16 Blackout Lua files compiled** and
  **43 Blackout tests passed**, using the existing Java 25 image in an isolated,
  networkless, read-only container with mocked engine objects.
- Regressions cover fractional/wraparound/seasonal dawn, physical shelter routes,
  cumulative damage/native death, indoor protection, sunset, normal nest death
  cooldown, remote/server-mirror exclusion, ownership/generation changes, stale
  client night-roam records and A-Life ownership exclusion.
- Workshop builder: **13 tests passed**.
- Combined `dist/ZondreExtra.zip` built as version **0.1.11**, Blackout **0.1.5**.
- Content SHA-256: `de09410559f09a33c2fc50f693d14750b64e7080b0653d35fa8e717951c74bcf`.

No Workshop upload or production changes were performed. A real multiplayer
sunrise/stream-in/reconnect smoke test remains necessary after publication and
a coordinated server/client update. These fixtures do not establish graphical
path reachability, native corpse replication or multiplayer performance. Smoke
test pursuit-to-retreat, a blocked door, sunrise outdoors, indoor arrival,
corpse/slot persistence, owner handoff and reconnect after publication.

Existing unrelated working-tree changes were retained in the combined build.
