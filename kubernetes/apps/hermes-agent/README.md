# hermes-agent

[Hermes Agent](https://hermes-agent.nousresearch.com/) (Nous Research) — an agent that runs as a single K8s pod on the Evo-X2 worker. Exposes an **OpenAI-compatible HTTP API** on port 8642 so Open WebUI (and anything else that speaks OpenAI's API) can talk to it.

It searches the web, answers email questions, remembers things, reads and adds to Obsidian notes and controls Home Assistant. It can **read Grafana**
and nothing else in the homelab: no SSH key, no cluster access, and no Proxmox or backup logins. See [Network limits](#network-limits).

## What's in here

| File | What |
|---|---|
| `namespace.yaml` | Namespace with `pod-security.kubernetes.io/enforce: baseline` (Hermes runs as root + needs unrestricted shell for subagents) |
| `rbac.yaml` | ServiceAccount only: no roles and no API token in the pod |
| `pvc.yaml` | 10 Gi `hermes-data` PVC (local-path on the Evo-X2 worker). Holds config, sessions, skills, memories. |
| `secret.enc.yaml` | SOPS-encrypted credentials. Only `API_SERVER_KEY`, `HASS_TOKEN` and `OBSIDIAN_API_KEY` are used |
| `secret.example.yaml` | Plaintext template documenting every key |
| `configmap-hermes.yaml` | Seed `~/.hermes/config.yaml` — model wiring, fallback, timeouts, platforms |
| `deployment.yaml` | Single replica, `nodeSelector: tier=ai-worker`, init container syncs config + skills on every rollout and deletes the old homelab skills and SSH key from the volume. It leaves other skill folders alone |
| `service.yaml` | ClusterIP `:8642` for in-cluster OpenAI-compat API |
| `kustomization.yaml` | Includes everything + generates the skill ConfigMaps |
| `skills/web-search/` | How to search the web and read a page (`searxng_query.py`) |
| `skills/email-bank/` | Answers email questions from the summaries in the Hindsight bank `emails` (read only) |
| `skills/system-administrator/` | The old admin skill. **Not given to Hermes any more**, see its README |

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

## Speed

Ollama serves one request at a time and must read the whole prompt before the first word, so the config keeps prompts short and predictable:

- **Thinking is off** (`agent.reasoning_effort: "none"`), also for side tasks. A client can ask for it per request.
- **Short tool list** (`platform_toolsets.api_server`): `web_search`, terminal, skills, plus the MCP servers and the `ha_*` tools. No browser,
  file, cron, subagent, code, to-do, image or session-search tools. Add a toolset name to the list to get one back.
- **MCP tools are called directly** (`tools.tool_search.enabled: "off"`). This only works with short `tools.include` lists; add tools with care.
- **No model calls after a chat**: generated titles and the background review are off.
- **Bundled skills are disabled** by name (`skills.disabled`). Nothing is deleted from the volume.

## Email

Another agent writes one short summary per important email to the Hindsight bank `emails`. Hermes gets three read
tools for it (`mcp_servers.emails.tools.include`). The old `himalaya` and `email-summaries` skills are switched off.

## Obsidian notes

Hermes can list, read and search the whole vault and append to notes (`mcp_servers.obsidian`), through the
[Local REST API](https://github.com/coddingtonbear/obsidian-local-rest-api) plugin (5.6.0) in the hosted Obsidian. `vault_append` creates a
missing note and never overwrites one. The API key itself allows more than that, and Hermes' terminal can read it, so treat the include list
as a guard against mistakes, not as a security boundary.

1. On **every device** that syncs hidden files with LiveSync, first add the ignore pattern `\/obsidian-local-rest-api\/` (LiveSync settings →
   Selector → Hidden Files → Ignore patterns; needs Advanced features). Otherwise the plugin, its key and its open port are copied to them.
   `community-plugins.json` still syncs; a device without the plugin's folder ignores the entry.
2. Recreate the `obsidian` container so that `192.168.4.12:27124` is published.
3. In the hosted Obsidian: install and enable the plugin, set the binding host to `0.0.0.0`, keep the non-encrypted server off and turn signed
   URLs off.
4. Put the plugin's API key in `OBSIDIAN_API_KEY` and restart the pod.

Without the key, or while Obsidian is down, only these tools are missing.

## Calendar

Hermes reads Google Calendar through Home Assistant (`mcp_servers.home`), with one read-only tool, `calendar__get_events` (from now to midnight,
or the next 7 days). In Home Assistant:

1. Add the **Google Calendar** integration. Publish the Google OAuth app ("In production"), otherwise the login expires after 7 days.
2. Settings → Voice assistants → Expose: add the calendars.
3. Add the **Model Context Protocol Server** integration. Hermes uses the Assist URL (`/api/mcp/assist`), which needs no admin account.
4. Put a token of a user without admin rights in `HASS_TOKEN` and restart the pod.

Tools are read at the start of the pod, so do 1 to 3 first.

## Home Assistant devices

The same connection reads and switches devices: `homeassistant__GetLiveContext`, `intent__HassTurnOn`, `intent__HassTurnOff`, `light__HassLightSet`.

- It reaches only what is exposed under Settings → Voice assistants → Expose. **Turning on a cover opens it**, and covers and switches can be exposed
  by default, so first take out garage doors, locks, the alarm, and plugs or fans that servers depend on.
- That list guards against mistakes. It is not a security boundary: the token itself can control more, and Hermes' terminal can read it.

## Grafana

Hermes reads metrics, logs and alert rules through Grafana's own [MCP server](https://github.com/grafana/mcp-grafana), which runs as a second
container in the same pod (`mcp_servers.grafana`). Proxmox sends its VM and container status to the same metrics, so it needs no login of its own.

- Read only: write tools are switched off in the server (`--disable-write`). Give the service account the role **Viewer** as well.
- The token (`GRAFANA_TOKEN`) goes to that container only, not to Hermes. The server listens on `127.0.0.1` inside the pod.

## Web search

Searching uses Hermes' built-in `web_search` tool, which finds SearXNG through `SEARXNG_URL`. SearXNG cannot read pages, so `web_extract` does
not work here. To read a page, the `web-search` skill runs `searxng_query.py fetch <url>`.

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
# edit secrets.yaml — set API_SERVER_KEY; HASS_TOKEN and OBSIDIAN_API_KEY are optional
```

| Set this | To unlock |
|---|---|
| `API_SERVER_KEY` | **required** — Hermes refuses to bind 0.0.0.0 without it; same value as Open WebUI's `OPENAI_API_KEY` |
| `HASS_TOKEN` | Calendar tool, and the `ha_*` tools (4) when the Home Assistant plugin is installed |
| `OBSIDIAN_API_KEY` | Obsidian tools (4) — list, read, search, append |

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
   ├─→ email-bank skill      (Hindsight bank `emails`, read only)
   ├─→ Hindsight memory      (bank `deep`)
   ├─→ Obsidian vault        (hosted Obsidian on CT 202: read, search, append)
   ├─→ Google Calendar       (through Home Assistant, read only)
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
