# Validation — ZondreExtra 0.1.3 / ZondreTheMutants 0.1.0

- Upstream SteamCMD validate: manifest `5223251741816267292`; pristine source
  byte-for-byte matches the earlier research snapshot (diff -qr, no differences).
- Stock Lua: 111 passed, 0 failed, including 30 Mutants compatibility scenarios.
- Actual PZ Kahlua: 142 The Mutants Lua files compiled; 30 integration scenarios
  passed, including real installed A-Life HordeRelations helpers with engine fixtures.
- Actual PZ Kahlua: 23 Blackout integration tests and 7 client executor tests passed.
- All component/test Lua sources compiled: 181 files. Native environment has no next().
- Python package builder: 12 tests passed, including three components and validation
  of both numeric version branches.
- Final ZIP: integrity and every build-manifest SHA-256 verified. Compared to 0.1.2,
  no existing game files removed; only WZ ForeignActors and WZ mod.info changed,
  plus 414 files added under the new The Mutants component. Existing BP unchanged.
- Package content SHA-256:
  `22aedb688c35d9ea3ae582f87b17b80ae212c42993cbf66df5a34b7ebb3a84f5`
- ZIP SHA-256 (`dist/ZondreExtra-0.1.3.zip`, 23,771,667 bytes):
  `4027d4c09c5eecd09220d41e900b2b7cfc1a15dba1eeb036601bbd1125626a53`

Tests used isolated Steam/runtime files and read-only, networkless bounded
containers. No production world/config/service was changed or restarted.
No Workshop upload was performed. No visual/live multiplayer client smoke test.
Redistribution permission remains unverified. Player-only special abilities were
not extended to A-Life NPC shells; ordinary NPC pursuit is provided by A-Life.
