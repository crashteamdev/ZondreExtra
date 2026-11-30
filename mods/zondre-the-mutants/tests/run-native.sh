#!/usr/bin/env bash
# Runtime directory must contain projectzomboid.jar copied read-only from PZ.
# No game process, world, production data, published ports or network access.
set -euo pipefail
task_repo="$(cd "$(dirname "$0")/../../.." && pwd)"
task_runtime="${1:?Pass a directory containing projectzomboid.jar}"
task_runtime="$(cd "$task_runtime" && pwd)"
test -f "$task_runtime/projectzomboid.jar"
test -f "$task_runtime/stdlib.lua"
test -f "$task_repo/alife/ProjectALifeNPCs/42.20/media/lua/client/ProjectALife/Combat/ALifeHordeRelations.lua"
task_args=(--rm --network none --memory 512m --memory-swap 512m --cpus 1 --pids-limit 64
  --ulimit cpu=40 --ulimit fsize=16777216 --ulimit nofile=256 --read-only
  --tmpfs /scratch:rw,size=64m,mode=1777 --tmpfs /tmp:rw,size=16m,mode=1777
  --user linuxgsm --workdir /runtime --cap-drop ALL --security-opt no-new-privileges
  -v "$task_repo:/repo:ro" -v "$task_runtime:/runtime:ro" --entrypoint /usr/bin/env)
task_java=(gameservermanagers/gameserver:pz -i PATH=/usr/bin:/bin
  /usr/bin/timeout -k 3 45 /usr/bin/java -Xmx256m -XX:ActiveProcessorCount=1
  -Djava.io.tmpdir=/scratch -Duser.home=/scratch -XX:-UsePerfData
  -cp /runtime/projectzomboid.jar /repo/mods/zondre-the-mutants/tests/NativeMutantsRunner.java)
docker run "${task_args[@]}" "${task_java[@]}" --compile
docker run "${task_args[@]}" "${task_java[@]}"
