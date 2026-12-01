# Gateway deployments

The private-ai-gateway deployments that run this launcher. Each directory holds the compose its deployment runs, or will run once the latest change here is deployed:

| Directory | Hostnames | Compose hash |
|---|---|---|
| `stable/` | `api.redpill.ai`, `tee.redpill.ai`, `inference.phala.com` | `5f0aa2c45f6e00cb831186f12c086c15c326dc807eedb2751fd8ec6277ce1786` |
| `beta/` | `inference-beta.phala.com`, `api-beta.redpill.ai`, `venice.phala.com` | `619005f1d9aa1be6e79e14b248ef936addbeb7d31762bb7f50d1377a4980d741` |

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
