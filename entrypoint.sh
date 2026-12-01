#!/usr/bin/env bash
# private-ai-launcher entrypoint.
#
# A public, auditable trust-root that boots the private-ai-gateway stack inside a
# dstack/TDX CVM by building it from source:
#
#   clone (pinned commits) -> build (cargo / uv) -> supervise
#
# This script + the launcher image are public and measured into the attestation;
# everything it builds is cloned from the public gateway repo at a pinned commit
# (which also carries the gateway's vendored verifier package). See README.md.

set -euo pipefail

PROG=launcher
log() { printf '[%s] %s\n' "$PROG" "$*" >&2; }
die() { printf '[%s] error: %s\n' "$PROG" "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing tool: $1"; }
need git; need cargo; need uv; need supervisord

# Resolve the gateway source pin from the launcher environment. REPO_URL and
# COMMIT_SHA are literals in the compose file (measured into the attestation);
# being in `environment:` they are part of Docker Compose's container config-hash,
# so bumping COMMIT_SHA forces a container recreate on redeploy and the new pin
# actually takes effect. The gateway binary reads its attested source provenance
# from $GIT_LAUNCHER_CONF, so this script materializes that file from the same
# single source below (see "write the git-launcher config").
PRIVATE_AI_GATEWAY_REPO_URL=${PRIVATE_AI_GATEWAY_REPO_URL:?set PRIVATE_AI_GATEWAY_REPO_URL}
PRIVATE_AI_GATEWAY_REPO_COMMIT=${PRIVATE_AI_GATEWAY_REPO_COMMIT:?set PRIVATE_AI_GATEWAY_REPO_COMMIT (full 40-hex sha)}
GIT_LAUNCHER_CONF=${GIT_LAUNCHER_CONF:-/etc/git-launcher/gateway.conf}
# The attestation-verification code ships inside the gateway repo (its vendored
# confidential_verifier package), so it is covered by the same pin — one repo,
# one provenance. No separate verifier checkout or PRIVATE_AI_VERIFIER_DIR.

WORK=${WORK_DIR:-/work}
CACHE=${CACHE_DIR:-/var/lib/pag/cache}
STATE=${STATE_DIR:-/var/lib/pag/state}
mkdir -p "$WORK" "$CACHE" "$STATE"

# The launcher commit this image was built from, baked in at image build time.
LAUNCHER_SOURCE=$(cat /etc/private-ai-launcher/source)
[[ $LAUNCHER_SOURCE =~ @[0-9a-f]{40}$ ]] || die "bad launcher source: $LAUNCHER_SOURCE"

# Empty the build caches on every boot, so the binary is a clean build of the
# pinned commit and nothing is reused from the unmeasured cache volume.
# Set here, not inherited: the rust base image points CARGO_HOME at its toolchain.
export HOME=${HOME:-/root}
export CARGO_HOME=$CACHE/cargo
export CARGO_TARGET_DIR=$CACHE/target
export UV_CACHE_DIR=$CACHE/uv
export UV_PYTHON_INSTALL_DIR=$CACHE/uv-python
rm -rf "$CARGO_HOME" "$CARGO_TARGET_DIR" "$UV_CACHE_DIR" "$UV_PYTHON_INSTALL_DIR"
mkdir -p "$CARGO_HOME" "$CARGO_TARGET_DIR" "$UV_CACHE_DIR" "$UV_PYTHON_INSTALL_DIR"

# Clone helper: fetch an exact commit, verify it, then drop the .git directory.
clone_at() { # url commit dest
  local url=$1 commit=$2 dest=$3
  log "clone $url @ ${commit:0:12} -> $dest"
  rm -rf "$dest"; mkdir -p "$dest"
  git -C "$dest" init -q
  git -C "$dest" remote add origin "$url"
  git -C "$dest" fetch -q --depth 1 origin "$commit"
  git -C "$dest" checkout -q FETCH_HEAD
  [ "$(git -C "$dest" rev-parse HEAD)" = "$commit" ] || die "$dest checkout != $commit"
  rm -rf "$dest/.git"
}

# Clone the pinned source (public repo). The gateway carries its own vendored
# verifier package, so this is the only checkout.
clone_at "$PRIVATE_AI_GATEWAY_REPO_URL" "$PRIVATE_AI_GATEWAY_REPO_COMMIT" "$WORK/gateway"

# Build from the pinned source with locked/frozen dependencies.
log "build gateway (cargo --release --locked)"
( cd "$WORK/gateway" && cargo build --release --locked --bin private-ai-gateway )
GATEWAY_BIN="$CARGO_TARGET_DIR/release/private-ai-gateway"
[ -x "$GATEWAY_BIN" ] || die "gateway binary missing at $GATEWAY_BIN"
BUILD_OUTPUT_SHA256=$(sha256sum "$GATEWAY_BIN" | cut -d' ' -f1)

# The gateway runs the provider-verifier bridge itself, via `uv run` in its OWN
# project (scripts/private_ai_provider_verifier.py), so the env that must exist at
# runtime is the gateway's. requires-python is >=3.12 (see the gateway's
# pyproject.toml). Provision it here, while Python downloads are still allowed
# (UV_PYTHON_DOWNLOADS=never is exported below, for runtime only). The bridge
# imports its vendored confidential_verifier package from the gateway checkout, so
# no separate verifier env or PRIVATE_AI_VERIFIER_DIR is needed.
log "freeze gateway provider-verifier venv (uv sync --frozen)"
( cd "$WORK/gateway" && uv venv --python 3.12 .venv && uv sync --frozen --no-dev )

# Write the git-launcher config the gateway reads for its attested source
# provenance: the gateway pin, the launcher image source, and the hash of the
# binary built above. The path is fixed in the gateway binary, which parses
# REPO_URL/COMMIT_SHA and ignores other keys.
mkdir -p "$(dirname "$GIT_LAUNCHER_CONF")"
cat > "$GIT_LAUNCHER_CONF" <<EOF
REPO_URL=$PRIVATE_AI_GATEWAY_REPO_URL
COMMIT_SHA=$PRIVATE_AI_GATEWAY_REPO_COMMIT
WORK_DIR=$WORK/gateway
LAUNCHER_SOURCE=$LAUNCHER_SOURCE
BUILD_OUTPUT_SHA256=$BUILD_OUTPUT_SHA256
EOF

# Run under supervisord and hand off.
# supervisord manages the long-running processes: per-process autorestart on a
# crash + logs to the container stdout. The gateway reads its whole policy from
# the static config at $PRIVATE_AI_GATEWAY_CONFIG_PATH (mounted via compose
# `configs:`, set in the compose `environment:`); it also seeds upstreams from
# `upstream_config_seed_path` in that file, and consults the control plane
# in-process via its `middleware` config section. Here we only export what
# supervisord needs: the gateway dir + binary.
# Paths referenced from supervisord.conf as %(ENV_...)s.
export PAG_GATEWAY_DIR="$WORK/gateway"
export PAG_GATEWAY_BIN="$GATEWAY_BIN"
export UV_NO_SYNC=1 UV_PYTHON_DOWNLOADS=never

log "handing off to supervisord (gateway)"
exec supervisord -c /etc/supervisord.conf
