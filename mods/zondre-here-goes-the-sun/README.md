# Here Goes the Sun (Zondre fork) 0.1.0

Fork of [Here Goes the Sun [B42MP]](https://steamcommunity.com/sharedfiles/filedetails/?id=3618557184)
2.1 by Bass (god rays by SportXAI), branch `42.15`, targeting PZ **42.21.0**.
Original snapshot, hashes and the redistribution caveat:
[UPSTREAM.md](../../upstream/here-goes-the-sun-3618557184/UPSTREAM.md).

- Mod ID `ZondreHereGoesTheSun`, `incompatible=HereGoesTheSun`: the Lua file
  names, `media/sunshine` textures and `SandboxVars.HereGoesTheSun.*` are kept.
- Layout: `Contents/mods/ZondreHereGoesTheSun/{common,42}`, `versionMin=42.15`.
- Changes in upstream files are marked `-- Zondre:`.

## What changed and why

**God rays drawn as a square in the middle of the screen (42.21).** The original
cached the screen size when the file loaded and in `OnResolutionChange`, whose
arguments are `(oldW, oldH, newW, newH)`, so it kept the *old* size. On 42.21 that
was 640×480: the 1920×1080 ray texture was squeezed into the top-left 640×480,
and its glow ended up in the middle of a bigger screen. The size is now read from
`getCore()` every frame.

**Storm mood was too grey and lit up stormy nights.** The original pinned
`DESATURATION` and `DAYLIGHT_STRENGTH` through the admin override at fixed values
(grey 0.60 / 0.85 / 1.00 by preset, daylight 0.85) whenever rain intensity
passed 0.30, for as long as it rained. In 42.21:

- `DAYLIGHT_STRENGTH` is 0 at night and feeds the lighting (`LightingJNI`,
  `RenderSettings`), so a night storm was pushed towards 0.85, i.e. lit up, and a
  storm that started in the day kept the daylight through the night;
- admin values are saved into the world, and `transmitClientChangeAdminVars()`
  from the server is a no-op (it is a client→server packet); clients only got the
  result through the regular climate sync. The client script called
  `ClimateManager:update()` twice per second on top of the game's own update.

Now (`shared/HGTS_StormMoodCore.lua`, `shared/HGTS_StormMood.lua`):

- runs on `OnClimateTick` where climate is simulated (singleplayer, server),
  through the engine's *modded* channel of `ClimateFloat` (not the admin
  override, not saved, released when the mood is over);
- strength follows rain intensity: nothing below 0.15, full at 0.75; snow is
  ignored; fades in/out over ~40 game minutes;
- grey and dimming are relative to the vanilla values of that minute: grey goes
  up to *Storm Mood: colour loss* (default 40%, never less grey than vanilla fog),
  daylight is multiplied by `1 − dimming` (default 10%), so nights stay dark;
- *Storm Mood: max hours* (default 6): after that many storm hours the colours
  come back even if it keeps raining; the mood can return after about half that
  time of clear weather. 0 = no limit;
- the old `StormMoodPreset` option is gone (Soft/Recommended/B&W = 60/85/100%
  colour loss).

**Sunsets did not change daily on a dedicated server.** In MP the server computes
the sky colours and syncs them to clients, but the original picked the server's
palettes only on `OnWeatherPeriodStart` (`OnGameStart`/`OnLoad` never fire on a
dedicated server). It now also picks on `OnServerStarted` and every new world day.
Clients use the world day as well (the original compared the day of month).

## Sandbox (page "Here Goes The Sun")

| Option | Default |
|---|---|
| `HereGoesTheSun.EnableGodRays` | true |
| `HereGoesTheSun.EnableStormMood` | true |
| `HereGoesTheSun.StormMoodDesaturation` (0–100 %) | 40 |
| `HereGoesTheSun.StormMoodDarkening` (0–50 %) | 10 |
| `HereGoesTheSun.StormMoodMaxHours` (0–72, 0 = no limit) | 6 |

God rays are client-side; storm mood and sunset colours come from the server.
The server log gets `[HGTS] storm mood on` / `off` / `long storm: colours return`.

## Tests

`tools/lua-test.sh mods/zondre-here-goes-the-sun/tests/test_here_goes_the_sun.lua`:
storm mood against a fake `ClimateFloat` that follows 42.21's `calculate()`
(drizzle vs downpour, nights, fog, sandbox percentages, long rain relief,
switching off, snow, time jumps, MP client), daily palettes on the server, and
god rays after a resolution change (the latter fail on the original files).
Not yet checked in a live game: the look of the defaults and MP sync.

## Deploy

Part of the combined ZondreExtra item. On the server add `ZondreHereGoesTheSun`
to `Mods=`; remove `HereGoesTheSun` / `3618557184` if present. Do not enable
together with SportXAI's Sunlight (both draw the same rays and change the same
colours).
