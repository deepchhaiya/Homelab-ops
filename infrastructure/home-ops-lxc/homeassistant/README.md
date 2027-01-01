# Home Assistant config (CT 203 · home-ops LXC)

Config-as-code snapshot of the Home Assistant instance running in the home-ops
LXC (`/var/lib/homeassistant/config` on the host, `/config` in the container).
**Nothing here is applied automatically** — HA owns the live files. These are
committed so the automations and the Reolink blueprint are reviewable and
restorable, because they were previously untracked and existed only on the host.

| File | What it is |
|---|---|
| `configuration.yaml` | Main config: Envisalink alarm, Reolink `shell_command` helpers (GIF/MP4 via ffmpeg, retention cleanups), `allowlist_external_dirs`, media dirs |
| `automations.yaml` | **20 automations** as currently running (UI-managed file); 3 are instances of the Reolink blueprint |
| `blueprints/automation/reolink_motion_notify_gif.yaml` | The custom Reolink motion → snapshot/GIF/MP4 notification blueprint (Phase 13). The critical piece: the three camera automations are useless without it |
| `aarlo.yaml` | Arlo (`aarlo`) tuning — timeouts, reconnect intervals, media retry. No credentials (those live in `.storage` via the config flow) |
| `scenes.yaml` | Empty (no scenes defined) |
| `secrets.yaml.example` | Keys the redacted `configuration.yaml` expects |

## ⚠️ Alarm credentials are redacted here — and inline in the live config

The committed `configuration.yaml` references `!secret envisalink_user`,
`!secret envisalink_password` and `!secret envisalink_code`. **The live file still
has these inline as plaintext**, including the alarm disarm code. That is why this
file could not be committed verbatim to a public repo.

To fix it on the host:

```bash
# in CT 203, /var/lib/homeassistant/config/secrets.yaml
envisalink_user: "…"
envisalink_password: "…"
envisalink_code: "…"
```

then replace the three inline values in `configuration.yaml` with the same
`!secret` references and restart HA. Until that is done, this repo's copy and the
live copy differ by design.

## Deliberately not committed

| Path | Why |
|---|---|
| `.storage/` | OAuth tokens, long-lived access tokens, credentials, entity/device registry. **Never commit.** |
| `secrets.yaml` | Secrets by definition |
| `home-assistant_v2.db*` | ~443 MB recorder database |
| `custom_components/` | HACS-managed third-party integrations; reinstall via HACS |
| `blueprints/automation/SgtBatten/`, `blueprints/{script,template}/homeassistant/` | Third-party and stock blueprints. The SgtBatten Frigate blueprint is referenced by **zero** automations (Frigate was removed in Phase 13); stock blueprints ship with HA |
| `backups/`, `themes/`, logs, `*.bak*` | Regenerated, or large, or machine-local |

Note `configuration.yaml` does `frontend: themes: !include_dir_merge_named themes`,
so a restored config needs a `themes/` directory to exist (it may be empty).

## Voice (speech to text and back)

Two official containers in `../docker-compose.yml`, CPU only, no cloud:

| Container | Job | Address for Home Assistant |
|---|---|---|
| `whisper` | speech to text | `127.0.0.1`, port `10300` |
| `piper` | text to speech | `127.0.0.1`, port `10200` |

The Wyoming protocol they speak has no encryption and no login. Both therefore listen on `127.0.0.1` only. Do not open these ports on the LAN.

**Engine:** without `--model`, the image uses Fluid Speech Pro for English (0.85 GB download, about 1 GB memory). Its authors measured 2.0 % wrong words on
short commands and 0.33 s for a 3 s command on a Raspberry Pi 5. Whisper Large V3 Turbo is one commented line away in the compose file. It needs more CPU time and
memory, but can be given the names of devices with `--initial-prompt`. Not measured on this host yet.

**First start**

1. On the Proxmox host: `pct set 203 --memory 6144` (works while it runs). The container had 1.8 GB free at its lowest before this.
2. In CT 203: `cd /root/Homelab-ops && git pull`, then in `infrastructure/home-ops-lxc`: `docker compose up -d whisper piper`. Only these two start.
3. `docker compose ps whisper piper` shows `healthy` once the models are downloaded, about 1 GB in total.
4. Home Assistant: Settings > Devices & services > Add integration > Wyoming Protocol, once per row of the table above.
5. Settings > Voice assistants > Add assistant: conversation agent Home Assistant, speech to text and text to speech from step 4.

A voice assistant can switch everything on the Expose page. Keep garage doors and locks off that list: "turn on" opens a garage door.

**Way back:** delete the two Wyoming integrations, `docker compose rm -sf whisper piper`, remove `/var/lib/wyoming-whisper` and `/var/lib/wyoming-piper`.

## Restore outline

1. Recreate the container per `infrastructure/home-ops-lxc/docker-compose.yml`.
2. Drop these files into `/var/lib/homeassistant/config/`, create `themes/`, and
   write a real `secrets.yaml` from the example.
3. Reinstall HACS integrations, then re-link Arlo/Reolink via their config flows
   (`.storage` is not in this repo, so device auth must be redone).
4. Start HA and confirm the three Reolink automations resolve the blueprint.
