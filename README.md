# private-ai-launcher

A public, auditable **trust-root** image for running `private-ai-gateway` inside a
dstack/Phala **TDX confidential VM**. The image ships only build toolchains
(rust + node + uv) and an entrypoint — no application source. At boot it:

```
clone (pinned commits) → build (cargo / npm / uv) → supervise
```

cloning the gateway repo at the pinned `GATEWAY_*` commit, building it, and
running it under supervisord. The attestation-verification code is the gateway's
own vendored `confidential_verifier` package, so it is covered by the same gateway
commit — no separate verifier repo is cloned. Because the running bytes come from
an audited public commit and the image carries no source, the attestation covers a
fully open, reproducible build.

## Build the launcher image

The `build-launcher-image` GitHub Action builds `linux/amd64` reproducibly and
pushes to `ghcr.io/<owner>/private-ai-launcher`. Trigger it by pushing a version
tag or running it manually:

```bash
git tag 0.1.6 && git push origin 0.1.6   # or run the workflow from the Actions tab
```

The run prints the pushed `@sha256:` digest in its log. Pin that digest as the
launcher image in your app-compose. The `Dockerfile` already pins its base images
by digest; bump them deliberately.

## Deploy

Via a dstack/Phala **app-compose you maintain** (kept with your deployment, not in
this repo). In it:

1. Reference the launcher image by its `@sha256` digest (from the build workflow).
2. Set the pinned source `PRIVATE_AI_GATEWAY_REPO_URL` / `PRIVATE_AI_GATEWAY_REPO_COMMIT`
   (audited full SHA) as literal env — it is measured into the attestation and also
   pins the gateway's vendored verifier package.
3. Provide the runtime configuration as **dstack encrypted secrets** (`${VAR}`).
4. `phala deploy` it (+ secrets), then verify the attestation against the CVM URL.

## Notes
- Determinism: builds use `cargo --release --locked`, `npm ci`, `uv sync --frozen`;
  a persistent `pal-cache` volume makes reboots cheap.
- supervisord runs the built processes with per-process `autorestart` and streams
  their logs (and its own events) to the container stdout — `docker logs` and
  dstack's log view show them, `supervisorctl status` reports state. A
  container-level `restart: always` backstops supervisord/host failure.
