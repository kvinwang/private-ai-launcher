#!/usr/bin/env bash
# Regenerate the readable files from each measured app-compose.json and print
# the compose hash a deployment of it attests (sha256 of the exact file bytes).
set -euo pipefail
cd "$(dirname "$0")"
for dir in stable beta; do
  jq -j '.docker_compose_file' "$dir/app-compose.json" > "$dir/docker-compose.yaml"
  jq -j '.pre_launch_script // ""' "$dir/app-compose.json" > "$dir/pre-launch.sh"
  echo "$dir compose-hash $(sha256sum "$dir/app-compose.json" | cut -d' ' -f1)"
done
