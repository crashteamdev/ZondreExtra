# Zondre The Mutants

Local adaptation of [The Mutants by SiaCatty](https://steamcommunity.com/sharedfiles/filedetails/?id=3796669056),
manifest `5223251741816267292` (validated 2026-10-03). Mod ID: `ZondreTheMutants`.
Included in the single ZondreExtra Workshop package, not a separate item.

Component 0.1.2 (bundle 0.1.5) fixes accumulating client A-Life wrappers when
Blackout is enabled alongside this component. Shared weak-key provenance keeps
both loading orders stable, while detecting replacement A-Life functions/tables.
Special-action, sleep and NPC ownership fences are unchanged. Both 42.20 and
42.21 branches contain the fix. Clients must fully restart after the update.

Component 0.1.1 (bundle 0.1.4) fixes 148 XML GUID inheritance references to use
`ZondreTheMutants-<uuid>`. PZ registers fileGuidTable resources under the active
Mod ID; keeping the old GUID prefix broke animation loading in the 0.1.3 rollout.
Lua/item/outfit namespaces remain unchanged. The package builder now checks the
GUID namespace and resource target existence in both version branches.
Production was updated to bundle 0.1.4 and this component enabled on 2026-10-03.
The prepared 0.1.5 fix has not been uploaded or deployed yet. Engine fixtures do
not establish the exact live client FPS improvement or full visual correctness.

## Preserved gameplay

All six upstream types, models, sounds, animations, sandbox names and default
spawn chances remain unchanged: Puker, Husk, Skitter, Leaper, Wrecker, Weeper.
Both 42.20 and 42.21 branches are retained. The `PZTheMutants` Lua/API/item/outfit
namespace is intentionally preserved; Mod ID and outfit load-order recognition
use `ZondreTheMutants`. MoodleFramework remains an optional upstream dependency,
not bundled or required. No forced population changes or mid-save mass conversion.

## Integration

- A-Life ownership/actor/UID markers are checked before server classification,
  restoring an existing identity, client dressing, presentation and runtime use.
  Late ownership drops the mutant runtime without resuming vanilla AI on an NPC.
- Bandits runtime protection and the original outfit-source protection are retained.
- Blackout Volatiles are excluded by their live marker or persistent outfit.
  Blackout's public foreign-actor check already excludes established mutants.
  No cross-calling public APIs that would recurse.
- The Zondre Wandering Zombies ownership gate excludes established mutants even
  when Blackout is disabled; hordes cannot replace their individual AI.
- A-Life ordinary NPC pursuit/bites remain possible for awake, locally controlled
  mutants. Dormant Weepers, useless/remote instances and active special actions
  keep Mutants' control. Handoff removes only A-Life's bite/chase bookkeeping, not
  the special action's path/lease. Bridge installation is retryable/idempotent.

Special player-only abilities are **not** extended to A-Life NPC shells in this
version. NPCs can be hunted through normal A-Life combat, but this is not identical
to the player knockdown/puke/charge effect pipeline. Changing that requires a
separate damage/targeting design, not merely treating IsoZombie shells as players.

## Validation and rollout

`bash tools/lua-test.sh` includes 30 compatibility scenarios for both branches.
Native PZ Kahlua with actual A-Life helper code (engine objects/events are fixtures):

```bash
bash mods/zondre-the-mutants/tests/run-native.sh /path/to/pz-runtime
```

Read-only, networkless, resource-limited containers; no production data mounted.
These tests do not verify visual animation, real client packet races or an entire
live multiplayer session. A controlled client smoke test is required before
claiming full compatibility. No production server update is performed by building.

Never enable `PZTheMutants` beside this fork. Suggested combined Mod ID order:
`ZondreTheMutants;ZondreBlackoutPredators;ZondreWanderingZombies`, with Project
A-Life's dependencies in their usual order. Update the existing item `3812237939`,
not the original author's item. Existing servers need the new Mod ID explicitly
added after Workshop is updated; publishing alone does not enable the component.

## Credits / permission

Original code/resources: SiaCatty, with upstream sound-generation credit to
ElevenLabs. Zondre changes do not claim ownership of the original work. There is
no verified permission to redistribute; obtain the author's permission before
publishing this fork, even with visibility by link. Keep the repository private.
