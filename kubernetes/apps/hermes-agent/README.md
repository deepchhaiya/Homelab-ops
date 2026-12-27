# hermes-agent

[Hermes Agent](https://hermes-agent.nousresearch.com/) (Nous Research) — an agent that runs as a single K8s pod on the Evo-X2 worker. Exposes an **OpenAI-compatible HTTP API** on port 8642 so Open WebUI (and anything else that speaks OpenAI's API) can talk to it.

It searches the web, answers email questions, remembers things, controls Home Assistant and can **look at** the homelab, not change it. There is
no SSH key, and its cluster, Grafana, Beszel and Proxmox logins must have read-only roles. See [Lab lookups](#lab-lookups-read-only).

## What's in here

| File | What |
|---|---|
| `namespace.yaml` | Namespace with `pod-security.kubernetes.io/enforce: baseline` (Hermes runs as root + needs unrestricted shell for subagents) |
| `rbac.yaml` | ServiceAccount + ClusterRole `hermes-agent-reader`: get/list/watch on pods, logs, services, nodes, events, deployments etc. No secrets, no configmaps |
| `pvc.yaml` | 10 Gi `hermes-data` PVC (local-path on the Evo-X2 worker). Holds config, sessions, skills, memories. |
| `secret.enc.yaml` | SOPS-encrypted credentials (API key, HA token, read-only Proxmox, Beszel and Grafana access) |
| `secret.example.yaml` | Plaintext template documenting every key |
| `configmap-hermes.yaml` | Seed `~/.hermes/config.yaml` — model wiring, fallback, timeouts, platforms |
| `deployment.yaml` | Single replica, `nodeSelector: tier=ai-worker`, init container syncs config + skills on every rollout and deletes the old admin skill and SSH key from the volume |
| `service.yaml` | ClusterIP `:8642` for in-cluster OpenAI-compat API |
| `kustomization.yaml` | Includes everything + generates the skill ConfigMaps |
| `skills/lab-read/` | Read-only lab lookups. Its scripts are in `skills/system-administrator/scripts/` |
| `skills/web-search/` | How to search the web and read a page (`searxng_query.py`) |
| `skills/email-bank/` | Answers email questions from the summaries in the Hindsight bank `emails` (read only) |
| `skills/system-administrator/` | The old admin skill, replaced by `lab-read`. Only seven of its scripts are still shipped, see its README |

## Models

| Slot | Model | How it's reached |
|---|---|---|
| Primary | `qwen3.6:35b-a3b` (Q4 MoE) | Ollama on the Evo-X2 **host** at `http://192.168.4.84:11434/v1` (Phase 22a — not in K8s) |
| Compression and other side tasks | `qwen3.6:35b-a3b` | Same Ollama |

Local only: there is no cloud fallback and no Gemini key in this pod. This Hermes reads the owner's email
summaries, and a fallback would send the whole chat, email text included, to the cloud. When Ollama is down,
chats and jobs fail with an error. (The family Hermes has no email access and keeps free Gemini as its last resort.)
Hermes never uses a Claude login or API key as a model provider (`auth.adopt_external_logins: false`).

In-session mid-conversation overrides via `/model <provider>:<model>` — see Hermes docs.

## Email

Another agent writes one short summary per important email to the Hindsight bank `emails`. Hermes gets three read
tools for it (`mcp_servers.emails.tools.include`). The old `himalaya` and `email-summaries` skills are switched off.

## Web search

Searching uses Hermes' built-in `web_search` tool, which finds SearXNG through `SEARXNG_URL`. SearXNG cannot read pages, so `web_extract` does
not work here. To read a page, the `web-search` skill runs `searxng_query.py fetch <url>`.

## Lab lookups (read only)

| Script | What it reads | What keeps it read only |
|---|---|---|
| `k8s_status.py` | Pods, restarts, nodes | ClusterRole with get/list/watch only |
| `grafana_query.py` | Alerts, dashboards, annotations | Service account with the Viewer role |
| `proxmox_status.py` | Hosts, VMs, containers | API token with Privilege Separation and the PVEAuditor role |
| `beszel_query.py` | Host and container load | User with the read-only role |
| `vm_query.py`, `loki_query.py` | Metrics, logs | The script only sends queries |
| `service_health.py` | Health pages | The script only sends GET requests |

The skill tells Hermes never to change or repair anything. The SSH scripts and the SSH key are not in the pod.

## Network limits

Hermes has a terminal tool in its own pod, and nothing limits that pod's outgoing connections yet. The cluster uses Flannel with Talos' default
settings, which accepts a NetworkPolicy but does not enforce it, so there is none here. Talos 1.13 and later can enforce policies with Flannel
(`kubeNetworkPoliciesEnabled`); add an egress policy once that is on.

## Quick start

### 0. Generate API key

```bash
openssl rand -hex 32   # save this; goes in BOTH hermes-credentials and open-webui-credentials Secrets
```

### 1. Fill in real values (do not commit plaintext)

```bash
cp secret.example.yaml secrets.yaml
# edit secrets.yaml — at minimum set API_SERVER_KEY; the rest unlocks more features
```

| Set this | To unlock |
|---|---|
| `API_SERVER_KEY` | **required** — Hermes refuses to bind 0.0.0.0 without it; same value as Open WebUI's `OPENAI_API_KEY` |
| `HASS_TOKEN` | `ha_*` tools (4) — list entities, get/set state, call services |
| `PROXMOX_TOKEN_ID/VALUE` | `proxmox_status.py` |
| `BESZEL_USER/PASSWORD` | `beszel_query.py` |
| `GRAFANA_TOKEN` | `grafana_query.py` |

### 2. Encrypt + commit

```bash
cp secrets.yaml secret.enc.yaml
sops --encrypt --in-place secret.enc.yaml
git add secret.enc.yaml
# DO NOT commit secrets.yaml
```

### 3. Push — Flux applies

```bash
git commit -m "hermes-agent: rotate credentials"
git push
kubectl annotate -n flux-system kustomization/apps reconcile.fluxcd.io/requestedAt=$(date +%s) --overwrite
```

## Operate

| Want | How |
|---|---|
| Use Hermes from a browser | `kubectl -n open-webui port-forward svc/open-webui 8080:80` → http://localhost:8080 → pick `hermes-agent` |
| Interactive CLI (Git Bash) | `kubectl -n hermes-agent exec -it deploy/hermes-agent -c hermes -- sh -c hermes` |
| Interactive CLI (PowerShell) | `kubectl -n hermes-agent exec -it deploy/hermes-agent -c hermes -- hermes` |
| Tail logs | `kubectl -n hermes-agent logs -f deploy/hermes-agent -c hermes` |
| Rollout-restart (after skill edits) | `kubectl -n hermes-agent rollout restart deploy/hermes-agent` |
| Test the API directly | `curl -H "Authorization: Bearer $KEY" http://hermes-agent.hermes-agent.svc:8642/v1/models` |

## How it all wires together

```
Browser
  ↓ port-forward
Open WebUI (Evo-X2)
  ├─→ Ollama @ host (qwen3.6:35b-a3b)       — direct chat with the model
  └─→ Hermes API (this app)                  — agent mode (skills + tools)
        ↓
   ├─→ web_search            (SearXNG, in-cluster)
   ├─→ lab-read skill        (Kubernetes, Grafana, metrics, logs, Beszel, Proxmox; read only)
   ├─→ email-bank skill      (Hindsight bank `emails`, read only)
   ├─→ Hindsight memory      (bank `deep`)
   └─→ ha_* tools            (Home Assistant)
```

## Notes / gotchas

- The image's default entrypoint launches the **interactive CLI**, which exits immediately on no-TTY (`fd=0 is not a terminal`). Always run with `args: ["gateway", "run"]` (set in `deployment.yaml`).
- `gateway run` refuses to start if any messaging platform is **enabled but not configured**. WhatsApp/Signal/Telegram/Discord are intentionally `enabled: false` in the configmap — Open WebUI is the user-facing surface; messaging is optional.
- Probes call `/health` on `:8642`. The older `pgrep` probes stopped matching in v0.22.5.
- Field-manager ownership: don't `kubectl apply` this Secret manually. Flux owns it. If you did, delete the Secret first then let Flux re-apply it from `secret.enc.yaml`.
- Init container **always overwrites** `/opt/data/config.yaml` and the skill files. Hermes' own runtime `/model` mutations get lost on rollout — by design, GitOps edits propagate cleanly.

## See also

- [Phase 22 implementation doc](../../../../Phase-22-Part-1%20-%20hermes-agent-design-research.md) — design rationale + alternatives considered
- [Ollama-on-host README](../../../infrastructure/ollama-host/README.md) — the LLM backend
