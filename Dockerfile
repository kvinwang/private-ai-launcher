# syntax=docker/dockerfile:1.7
#
# private-ai-launcher image — the public, auditable trust-root that boots the
# private-ai-gateway stack from source inside a dstack/TDX CVM.
#
# It ships only build toolchains (rust + uv) + git + the entrypoint.
# It contains NO application source — the gateway (and its vendored verifier
# package) are cloned at a pinned commit at runtime.
#
# Base images are pinned by @sha256 digest (the multi-arch index digest) for a
# reproducible, attestable launcher image. Bump deliberately; re-resolve a digest
# with `docker buildx imagetools inspect <image:tag>`.

FROM ghcr.io/astral-sh/uv:latest@sha256:b46b03ddfcfbf8f547af7e9eaefdf8a39c8cebcba7c98858d3162bd28cf536f6 AS uv

FROM rust:1.94-bookworm@sha256:6ae102bdbf528294bc79ad6e1fae682f6f7c2a6e6621506ba959f9685b308a55 AS launcher
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates supervisor \
 && rm -rf /var/lib/apt/lists/*

# uv (Python project/venv manager for the gateway's provider-verifier bridge).
# The astral uv image keeps the binary at /uv.
COPY --from=uv /uv /usr/local/bin/uv

COPY entrypoint.sh /usr/local/bin/launcher
COPY supervisord.conf /etc/supervisord.conf
RUN chmod +x /usr/local/bin/launcher

# Verify the build toolchain is present. (No app source is baked in — the image
# only COPYs entrypoint.sh; everything else is cloned at runtime.)
RUN uv --version && cargo --version && supervisord --version

EXPOSE 8086
ENTRYPOINT ["/usr/local/bin/launcher"]
