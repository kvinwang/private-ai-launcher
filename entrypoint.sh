#!/usr/bin/env bash
# private-ai-launcher entrypoint.
#
# A public, auditable trust-root that boots the private-ai-gateway stack inside a
# dstack/TDX CVM by building it from source:
#
#   clone (pinned commits) -> build (cargo / npm / uv) -> supervise
#
# This script + the launcher image are public and measured into the attestation;
# everything it builds is cloned from the public gateway repo at a pinned commit
# (which also carries the gateway's vendored verifier package). See README.md.

set -euo pipefail

PROG=launcher
log() { printf '[%s] %s\n' "$PROG" "$*" >&2; }
die() { printf '[%s] error: %s\n' "$PROG" "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing tool: $1"; }
need git; need cargo; need node; need npm; need uv; need supervisord

# Read the gateway source pin from the mounted git-launcher config.
# /etc/git-launcher/gateway.conf is the single source of truth for the gateway
# source pin: the launcher clones REPO_URL@COMMIT_SHA from it, and the gateway
# binary reads the same file as its attested source provenance. The file is
# mounted by the compose `configs:` block and measured into the attestation.
GIT_LAUNCHER_CONF=${GIT_LAUNCHER_CONF:-/etc/git-launcher/gateway.conf}
[ -f "$GIT_LAUNCHER_CONF" ] || die "missing $GIT_LAUNCHER_CONF (mount it via compose configs)"
conf_value() { # key
  sed -n "s/^$1=//p" "$GIT_LAUNCHER_CONF" | head -n1 | tr -d '\r' \
    | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}
PRIVATE_AI_GATEWAY_REPO_URL=$(conf_value REPO_URL)
PRIVATE_AI_GATEWAY_REPO_COMMIT=$(conf_value COMMIT_SHA)
[ -n "$PRIVATE_AI_GATEWAY_REPO_URL" ] || die "REPO_URL missing in $GIT_LAUNCHER_CONF"
[ -n "$PRIVATE_AI_GATEWAY_REPO_COMMIT" ] || die "COMMIT_SHA missing in $GIT_LAUNCHER_CONF"
# The attestation-verification code ships inside the gateway repo (its vendored
# confidential_verifier package), so it is covered by the same pin — one repo,
# one provenance. No separate verifier checkout or PRIVATE_AI_VERIFIER_DIR.

WORK=${WORK_DIR:-/work}
SOCK=${PAG_SOCKET_DIR:-/run/pag}
CACHE=${CACHE_DIR:-/var/lib/pag/cache}
STATE=${STATE_DIR:-/var/lib/pag/state}
mkdir -p "$WORK" "$SOCK" "$CACHE" "$STATE"

export HOME=${HOME:-/root}
export CARGO_HOME=${CARGO_HOME:-$CACHE/cargo}
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$CACHE/target}
export npm_config_cache=${npm_config_cache:-$CACHE/npm}
export UV_CACHE_DIR=${UV_CACHE_DIR:-$CACHE/uv}
export UV_PYTHON_INSTALL_DIR=${UV_PYTHON_INSTALL_DIR:-$CACHE/uv-python}
export PATH="$CARGO_HOME/bin:$PATH"
mkdir -p "$CARGO_HOME" "$CARGO_TARGET_DIR" "$npm_config_cache" "$UV_CACHE_DIR" "$UV_PYTHON_INSTALL_DIR"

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

# Build from the pinned source with locked/frozen dependencies (cache-backed).
log "build gateway (cargo --release --locked)"
( cd "$WORK/gateway" && cargo build --release --locked --bin private-ai-gateway )
GATEWAY_BIN="$CARGO_TARGET_DIR/release/private-ai-gateway"
[ -x "$GATEWAY_BIN" ] || die "gateway binary missing at $GATEWAY_BIN"

log "build executor (npm ci + build)"
( cd "$WORK/gateway/middleware/executor" && npm ci --no-audit --no-fund && npm run build )

# The gateway runs the provider-verifier bridge itself, via `uv run` in its OWN
# project (scripts/private_ai_provider_verifier.py), so the env that must exist at
# runtime is the gateway's. requires-python is >=3.12 (see the gateway's
# pyproject.toml). Provision it here, while Python downloads are still allowed
# (UV_PYTHON_DOWNLOADS=never is exported below, for runtime only). The bridge
# imports its vendored confidential_verifier package from the gateway checkout, so
# no separate verifier env or PRIVATE_AI_VERIFIER_DIR is needed.
log "freeze gateway provider-verifier venv (uv sync --frozen)"
( cd "$WORK/gateway" && uv venv --python 3.12 .venv && uv sync --frozen --no-dev )

# Run under supervisord and hand off.
# supervisord manages the long-running processes: per-process autorestart on a
# crash + logs to the container stdout. The gateway reads its whole policy from
# the static config at $PRIVATE_AI_GATEWAY_CONFIG_PATH (mounted via compose
# `configs:`, set in the compose `environment:`); it also seeds upstreams from
# `upstream_config_seed_path` in that file. Here we only export what the
# supervisord programs need: build dirs/binary, and the executor sockets.
# Paths referenced from supervisord.conf as %(ENV_...)s.
export PAG_GATEWAY_DIR="$WORK/gateway"
export PAG_EXECUTOR_DIR="$WORK/gateway/middleware/executor"
export PAG_GATEWAY_BIN="$GATEWAY_BIN"
# Executor socket paths: the executor node process reads these env vars; they
# MUST match the `executor` section in the mounted gateway config (which the
# gateway binary reads). Keep both pointing at the same pair of sockets under $SOCK.
export PRIVATE_AI_GATEWAY_EXECUTOR_UDS_PATH="$SOCK/executor.sock"
export PRIVATE_AI_GATEWAY_BACKEND_UDS_PATH="$SOCK/backend.sock"
export UV_NO_SYNC=1 UV_PYTHON_DOWNLOADS=never

log "handing off to supervisord (gateway + executor)"
exec supervisord -c /etc/supervisord.conf
