#!/usr/bin/env bash
# Build the launcher image reproducibly for the CVM arch (linux/amd64) and push
# it, printing the digest to pin in app-compose.yaml.
#
# Usage: IMAGE=ghcr.io/<owner>/private-ai-launcher:<tag> ./build-image.sh
set -euo pipefail

IMAGE=${IMAGE:?set IMAGE=ghcr.io/<owner>/private-ai-launcher:<tag>}
PLATFORM=${PLATFORM:-linux/amd64}

# A container-driver builder is needed for --push and deterministic output.
BUILDER=${BUILDX_BUILDER:-pal-builder}
docker buildx inspect "$BUILDER" >/dev/null 2>&1 \
  || docker buildx create --name "$BUILDER" --driver docker-container >/dev/null

# Reproducible layer timestamps: BuildKit rewrites them to SOURCE_DATE_EPOCH when
# it is set in the environment (an unconsumed --build-arg would be a no-op).
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-0}

meta=$(mktemp)
docker buildx build \
  --builder "$BUILDER" \
  --platform "$PLATFORM" \
  --metadata-file "$meta" \
  --output "type=image,name=$IMAGE,push=true,rewrite-timestamp=true" .
echo "launcher image: $(jq -r '."containerimage.digest"' "$meta")"
rm -f "$meta"
echo "Pin this digest in app-compose.yaml."
