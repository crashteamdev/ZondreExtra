#!/usr/bin/env bash
# Runs tests/native_checks.lua in the game's own Kahlua (projectzomboid.jar of
# 42.21 is built for Java 25). The runtime directory must contain
# projectzomboid.jar and stdlib.lua copied from the game or dedicated server.
# No game process, world, network or published ports; read-only mounts.
#
#   bash mods/zondre-zombie-dismemberment/tests/run-native.sh /path/to/pz-runtime
#
# Without Docker, from the runtime directory with a local JDK 25:
#   java -cp projectzomboid.jar <repo>/mods/zondre-zombie-dismemberment/tests/NativeDismembermentRunner.java run <repo>
set -euo pipefail
task_repo="$(cd "$(dirname "$0")/../../.." && pwd)"
task_runtime="${1:?Pass a directory containing projectzomboid.jar and stdlib.lua}"
task_runtime="$(cd "$task_runtime" && pwd)"
test -f "$task_runtime/projectzomboid.jar"
test -f "$task_runtime/stdlib.lua"
task_args=(--rm --network none --memory 768m --memory-swap 768m --cpus 1 --pids-limit 128
  --read-only --tmpfs /scratch:rw,size=128m,mode=1777 --tmpfs /tmp:rw,size=64m,mode=1777
  --workdir /runtime --cap-drop ALL --security-opt no-new-privileges
  -v "$task_repo:/repo:ro" -v "$task_runtime:/runtime:ro")
task_java=(eclipse-temurin:25-jdk timeout -k 3 90 java -Xmx384m -XX:ActiveProcessorCount=1
  -Djava.io.tmpdir=/scratch -Duser.home=/scratch -XX:-UsePerfData
  -cp /runtime/projectzomboid.jar /repo/mods/zondre-zombie-dismemberment/tests/NativeDismembermentRunner.java)
docker run "${task_args[@]}" "${task_java[@]}" --compile /repo
docker run "${task_args[@]}" "${task_java[@]}" run /repo
