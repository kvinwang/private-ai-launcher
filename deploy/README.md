# Gateway deployments

The private-ai-gateway deployments that run this launcher, as measured:

| Directory | Hostnames | Compose hash |
|---|---|---|
| `stable/` | `api.redpill.ai`, `tee.redpill.ai`, `inference.phala.com` | `f7136328f40a78a102ecebf9ccdbfd5cdf7f446fb42ddfe0b41e3dc8ddd7ace1` |
| `beta/` | `inference-beta.phala.com`, `api-beta.redpill.ai`, `venice.phala.com` | `abdf722b606fd5cd0be0cddc82a0fdac3a26d1cc774f354235be428984616cd1` |

`app-compose.json` is the exact file each deployment boots. Its sha256 is the
`compose-hash` event in the deployment's attested boot log, so you can check
that this repo matches what runs:

```sh
curl -s https://api.redpill.ai/v1/aci/attestation \
  | jq -r '.attestation.evidence.event_log | (if type=="string" then fromjson else . end)
           | .[] | select(.event=="compose-hash") | .event_payload'
sha256sum deploy/stable/app-compose.json
```

`docker-compose.yaml` and `pre-launch.sh` are extracted from `app-compose.json`
for reading and diffing. Regenerate them with `./extract.sh`, which also prints
each compose hash. Secrets appear only as `${VAR}` placeholders; their values are
encrypted environment variables and are not measured.

Changes to a deployment land here first, then deploy. The release page for a
gateway version links the compose hash it ships with.
