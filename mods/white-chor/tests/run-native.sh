#!/usr/bin/env bash
set -euo pipefail
task_root=$(cd "$(dirname "$0")/.." && pwd)
task_repo=$(cd "$task_root/../.." && pwd)
task_research=$(cd "${PZ_RESEARCH:?Set PZ_RESEARCH to the directory containing projectzomboid.jar and stdlib.lua}" && pwd)
task_alife=$(cd "${ALIFE_LUA_DIR:-$task_repo/alife/ProjectALifeNPCs/42.20/media/lua}" && pwd)
task_java=${PZ_JAVA:-java}
task_lua="$task_root/Contents/mods/WhiteChor/42/media/lua"
cd "$task_research"
# Separate VM: optional modules already cached when the controller is loaded.
"$task_java" -cp projectzomboid.jar "$task_root/tests/runtime/CheckLua.java" \
    "$task_root/tests/lua/setup-tests.lua" \
    "$task_lua/shared/GloomBox/WhiteChorShared.lua" \
    "$task_lua/shared/GloomBox/WhiteChorLetters.lua" \
    "$task_lua/server/GloomBox/WhiteChorExperience.lua" \
    "$task_lua/server/GloomBox/WhiteChorRituals.lua" \
    "$task_lua/server/GloomBox/WhiteChorCorrespondence.lua" \
    "$task_lua/server/GloomBox/WhiteChorPlanner.lua" \
    "$task_lua/server/GloomBox/WhiteChorWorld.lua" \
    "$task_lua/server/GloomBox/WhiteChorDefense.lua" \
    "$task_lua/server/GloomBox/WhiteChorCity.lua" \
    "$task_lua/server/GloomBox/WhiteChorCaravans.lua" \
    "$task_lua/server/GloomBox/WhiteChorResupply.lua" \
    "$task_lua/server/GloomBox/WhiteChorCityBackground.lua" \
    "$task_lua/server/GloomBox/WhiteChorBackground.lua" \
    "$task_lua/server/GloomBox/WhiteChorRhythm.lua" \
    "$task_lua/server/GloomBox/WhiteChorPacts.lua" \
    "$task_lua/server/GloomBox/WhiteChorMarket.lua" \
    "$task_lua/server/GloomBox/WhiteChorCouncil.lua" \
    "$task_lua/server/GloomBox/WhiteChorTales.lua" \
    "$task_lua/server/GloomBox/WhiteChorStories.lua" \
    "$task_lua/server/GloomBox/WhiteChorDemography.lua" \
    "$task_lua/server/GloomBox/WhiteChorSafety.lua" \
    "$task_lua/server/GloomBox/WhiteChorProcessions.lua" \
    "$task_lua/server/GloomBox/WhiteChorPresence.lua" \
    "$task_lua/server/GloomBox/WhiteChorRecruitment.lua" \
    "$task_lua/server/GloomBox/WhiteChorSociety.lua" \
    "$task_lua/server/GloomBox/WhiteChorObservers.lua" \
    "$task_lua/server/GloomBox/WhiteChorServer.lua" \
    "$task_root/tests/lua/startup-order-tests.lua"
"$task_java" -cp projectzomboid.jar "$task_root/tests/runtime/CheckLua.java" \
    "$task_root/tests/lua/setup-tests.lua" \
    "$task_alife/shared/ProjectALife/Records/ALifeRecordCodec.lua" \
    "$task_alife/shared/ProjectALife/Records/ALifeCustomFactions.lua" \
    "$task_alife/shared/ProjectALife/Records/ALifeCustomProfiles.lua" \
    "$task_lua/shared/GloomBox/WhiteChorShared.lua" \
    "$task_lua/server/GloomBox/WhiteChorExperience.lua" \
    "$task_lua/server/GloomBox/WhiteChorPlanner.lua" \
    "$task_root/tests/lua/experience-legacy-fixture.lua" \
    "$task_lua/server/GloomBox/WhiteChorRituals.lua" \
    "$task_lua/server/GloomBox/WhiteChorCorrespondence.lua" \
    "$task_lua/server/GloomBox/WhiteChorWorld.lua" \
    "$task_lua/server/GloomBox/WhiteChorTales.lua" \
    "$task_lua/server/GloomBox/WhiteChorStories.lua" \
    "$task_lua/server/GloomBox/WhiteChorServer.lua" \
    "$task_lua/server/GloomBox/WhiteChorSafety.lua" \
    "$task_root/tests/lua/server-tests.lua" \
    "$task_root/tests/lua/population-start.lua" \
    "$task_lua/server/GloomBox/WhiteChorProcessions.lua" \
    "$task_root/tests/lua/world-tests.lua" \
    "$task_root/tests/lua/story-tests.lua" \
    "$task_root/tests/lua/tales-tests.lua" \
    "$task_lua/client/GloomBox/WhiteChorClient.lua" \
    "$task_root/tests/lua/client-tests.lua" \
    "$task_root/tests/lua/population-start.lua" \
    "$task_lua/server/GloomBox/WhiteChorDemography.lua" \
    "$task_root/tests/lua/demography-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorPresence.lua" \
    "$task_root/tests/lua/presence-tests.lua" \
    "$task_lua/shared/GloomBox/WhiteChorLetters.lua" \
    "$task_lua/server/GloomBox/WhiteChorRecruitment.lua" \
    "$task_root/tests/lua/recruitment-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorSociety.lua" \
    "$task_root/tests/lua/society-tests.lua" \
    "$task_root/tests/lua/refinement-tests.lua" \
    "$task_root/tests/lua/behavior-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorObservers.lua" \
    "$task_root/tests/lua/observer-tests.lua" \
    "$task_root/tests/lua/experience-tests.lua" \
    "$task_root/tests/lua/ritual-tests.lua" \
    "$task_root/tests/lua/planner-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorDefense.lua" \
    "$task_root/tests/lua/defense-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorCity.lua" \
    "$task_root/tests/lua/city-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorCaravans.lua" \
    "$task_root/tests/lua/caravan-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorResupply.lua" \
    "$task_lua/server/GloomBox/WhiteChorCityBackground.lua" \
    "$task_lua/server/GloomBox/WhiteChorBackground.lua" \
    "$task_root/tests/lua/background-tests.lua" \
    "$task_root/tests/lua/city-background-tests.lua" \
    "$task_root/tests/lua/growth-tests.lua" \
    "$task_root/tests/lua/resupply-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorRhythm.lua" \
    "$task_root/tests/lua/rhythm-tests.lua" \
    "$task_root/tests/lua/caravan-tests.lua" \
    "$task_lua/server/GloomBox/WhiteChorPacts.lua" \
    "$task_lua/server/GloomBox/WhiteChorMarket.lua" \
    "$task_lua/server/GloomBox/WhiteChorCouncil.lua" \
    "$task_root/tests/lua/pact-tests.lua"
task_cache=$(mktemp -d "${TMPDIR:-/tmp}/white-chor-verify.XXXXXX")
trap 'rm -rf "$task_cache"' EXIT
bash "$task_repo/tools/build-workshop.sh" --output "$task_cache/ZondreExtra.zip"
python3 -m zipfile -e "$task_cache/ZondreExtra.zip" "$task_cache"
"$task_java" -Djava.awt.headless=true -cp projectzomboid.jar "$task_root/tests/runtime/CheckPackage.java" "$task_cache/ZondreExtra" "$task_cache"
