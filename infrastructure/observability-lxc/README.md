# Observability LXC (CT405, Evo-X2)

Tier-1 monitoring stack for the homelab, running on **CT405 `hl-observability-lxc`** on the
Evo-X2 (Debian 13, Docker Compose). Part of Phase 21 Part 3.

- **VictoriaMetrics** (`:8428`) — metrics store; scrapes node_exporters and receives
  `remote_write` from the K8s **vmagent** (`kubernetes/apps/monitoring`).
- **Loki** (`:3100`) — log store (+ Grafana Alloy shipper).
- **Grafana** (`:3000`) — dashboards; VictoriaMetrics + Loki datasources auto-provisioned.
- **node-exporter** (`:9100`) — this LXC's OS metrics.

**Beszel stays** as the lightweight at-a-glance view; this stack adds history, logs,
dashboards, and real alerting (alerting/SMART/speedtest come in Tier 2).

## Host

- CT405 on Evo-X2, DHCP (reserve MAC `BC:24:11:56:BC:A2` in OPNsense for a stable IP).
- 4 cores / 4 GB / 40 GB, unprivileged, `nesting=1`.

## Deploy

```bash
# inside CT405
git clone https://github.com/deepchhaiya/Homelab-ops.git
cd Homelab-ops/infrastructure/observability-lxc
cp .env.example .env            # optionally set GRAFANA_ADMIN_PASSWORD (else admin/admin, change on first login)
bash grafana/provisioning/dashboards/fetch-dashboards.sh   # before the first start: downloads the two gitignored community dashboards
docker compose up -d
docker compose ps
```

> Data lives in Docker named volumes inside the LXC rootfs (captured by the CT405 vzdump backup). Metrics retention 90d, logs 30d.

> `fetch-dashboards.sh` downloads Node Exporter Full (gnet 1860) and Logs / App (gnet 13639), latest
> revision, into the provisioned `json` folder. If you skipped it, run it later: Grafana rescans that
> folder every 30 s, so dashboards need no restart.

## Scrape targets

node_exporter on: this LXC, Evo-X2 host, Peladn host, CT202, CT203 (see `scrape.yaml`).
K8s pod/node metrics arrive via the vmagent `remote_write`.

## Access

Put Grafana behind NPM (e.g. `grafana.dkghar.duckdns.org` → `192.168.4.66:3000`).
VictoriaMetrics/Loki stay internal-only.

## Secrets

No secrets committed. `GRAFANA_ADMIN_PASSWORD`, the five `GOTIFY_TOKEN_*` alert
tokens, `GRAFANA_SMTP_USER`, `GRAFANA_SMTP_PASSWORD` (Gmail app password), `ALERT_EMAIL_TO` and `DEADMAN_PING_URL` live in a gitignored `.env`, decrypted from SOPS `.env.enc.yaml`. Everything else is non-sensitive config.

## Dashboards (provisioned from `grafana/provisioning/dashboards/json`)

| Dashboard | Source | Shows |
|---|---|---|
| OPNsense Network | Telegraf | WAN/LAN throughput, CPU/mem/disk, speedtest |
| **OPNsense Firewall** | filterlog (Loki) + Alloy counters + opnsense-exporter | block/NAT rates, **rule matches** (rule # + tracker), top blocked sources/ports/destinations, top NAT talkers, firewall log, new LAN devices (hostwatch) |
| **OPNsense Health** | opnsense-exporter + Telegraf Unbound + DNS log | gateway status/RTT/loss, WireGuard peers, services, firmware/reboot, pf states, mbufs, DNS rates/rcodes/top names/clients, TCP states, ARP, temps, auth & system logs |
| OPNsense Suricata IDS | Suricata EVE (Loki) | alerts, signatures, sources |
| **Kubernetes Cluster** | kubelet/cAdvisor + kube-state-metrics + node-exporter + apiserver + CoreDNS + events | `kubectl top nodes/pods` equivalents, requests vs allocatable, unhealthy pods, restarts, OOM reasons, PVCs, control plane, Flux, warning events, error-log rates |
| **Kubernetes Workloads** | same + pod logs | per namespace/pod: CPU/mem vs request/limit, throttling, restarts, events, logs with search |
| Homelab Backups | textfile metrics | backup freshness |
| **Proxmox** | PVE built-in metric server (InfluxDB line protocol → VM `:8428`) | per host: CPU, memory, load, IO wait, NICs, swap, root disk, last seen; per guest: status, CPU, memory, LXC disk, net/disk IO, PSI; storages: used/free/state |

### Proxmox metric server

Each PVE host pushes to VictoriaMetrics through Datacenter → Metric Server (`/etc/pve/status.cfg`,
not in git): type InfluxDB, HTTP, server `192.168.4.66`, port `8428`. VictoriaMetrics ignores the
organization and bucket fields. Labels:

- Host series (`object="nodes"`): `host` is the PVE node name. `prop` = peladn, `pve` = evox2,
  `dkghar-server` = i9 (WOL, often silent), plus `dell-r610` and `proi`.
- Guest series (`object="qemu|lxc"`): `host` = guest name, `nodename`, `vmid`. VM IDs repeat across
  nodes, so always key on `nodename` + `vmid`.
- Storage series (`object="storages"`): `host` = storage name, `nodename`, `type`.
- Text fields (`status`, `name`, `tags`) arrive as `0`; use `system_uptime > 0` for "running".
- `system_*` names overlap with OPNsense Telegraf; filter on `object`.
- Host node-exporters stay: alert rules use them for temps, SMART/NVMe, systemd, read-only
  mounts and backup ages, none of which the PVE metric server sends.

`kubectl top` reads metrics-server, which keeps only the latest sample in memory. The
Grafana "top" panels read the same kubelet/cAdvisor data from VictoriaMetrics, with 90 d
of history.

## Log-derived metrics (`config.alloy` → `alloy:12345/metrics`, job `alloy-observability`)

| Metric | Labels |
|---|---|
| `opnsense_filterlog_entries_total` | action, iface, dir, proto, ipversion |
| `opnsense_dns_replies_total` | rcode, cached |
| `opnsense_suricata_alerts_total` | alert_severity |
| `opnsense_hostwatch_new_stations_total` | iface |

The counters are cheap to query over long ranges, so stat and rate panels use them. IPs,
ports and rule ids stay as Loki **structured metadata** (`src_ip`, `dst_ip`, `src_port`,
`dst_port`, `proto`, `rule`, `tracker`), never labels. The counters start at zero when this
config is deployed. The Loki-backed tables only get the new fields for lines ingested after
the rollout.

## OPNsense exporter (one-time setup)

1. **System › Access › Users → add** `svc-exporter` with a random password, no shell, and
   these privileges only: *Diagnostics: ARP Table, Diagnostics: Firewall statistics,
   Diagnostics: Netstat, Lobby: Dashboard, Reporting: Traffic, Services: Unbound (MVC),
   Status: DHCP leases, Status: DNS Overview, Status: Services, System: Firmware,
   System: Gateways, System: Settings: Cron, System: Status, VPN: WireGuard*.
   (No Kea privilege: DHCP is dnsmasq, and the Kea collectors are disabled.)
2. On that user, under **API keys**, click **+** to download `apikey.txt`.
3. Put `key=` into `OPNSENSE_API_KEY` and `secret=` into `OPNSENSE_API_SECRET` with
   `sops edit .env.enc.yaml` (on the Mac), then delete the downloaded file.
   CT405 has no Age key, so decrypt on the Mac and pipe the plaintext in:
   ```bash
   git show origin/main:infrastructure/observability-lxc/.env.enc.yaml \
     | sops -d --input-type yaml --output-type dotenv /dev/stdin \
     | ssh evox2 'pct exec 405 -- sh -c "umask 077; cat > /root/Homelab-ops/infrastructure/observability-lxc/.env"'
   ```
   (`.env.enc.yaml` is a YAML map, so plain `sops -d` gives YAML that compose can't read.)
4. Unbound DNS › Advanced: enable **Extended Statistics**.

## OPNsense remote logging (System › Settings › Logging › Remote)

Over the last 30 days only `filterlog`, `suricata`, `hostwatch` and `wireguard` reached
Loki. To fill the **auth / system log** panels, add these applications to the 1514 TCP
target: `audit` (GUI logins, config changes), `sshd`, `lighttpd`, `dpinger` (gateway
alarms), `configd`, `dnsmasq` (DHCP leases: parsed into `opnsense_dhcp_messages_total`
and the DHCP row on OPNsense Health; also enable DHCP logging in the dnsmasq settings). Only `block` and `nat` show up in filterlog. To count
**pass** matches for a rule, tick *Log packets that are handled by this rule* on that rule.
Do this only on rules you care about: pass logging is high volume.

## Rollout / verify

```bash
# on CT405, after git pull
docker compose run --rm --no-deps alloy fmt /etc/alloy/config.alloy   # syntax check before restart
docker compose up -d                       # (re)creates services whose compose definition changed
# Single-file bind mounts (scrape.yaml, loki.yaml, config.alloy) keep pointing at the OLD
# file after `git pull` (git replaces the file, the mount holds the old inode), and
# VictoriaMetrics' configCheckInterval rereads that stale copy. Restart whatever changed:
docker compose restart victoriametrics alloy grafana   # + loki if loki.yaml changed
curl -s localhost:8428/api/v1/targets | grep -o '"job":"[a-z-]*","health":"[a-z]*"' | sort -u
```

## Alerting (`grafana/provisioning/alerting/`)

Every rule in `rules.yaml` carries `severity` (critical|warning) and `category`
(kubernetes|network|infra|security). `policies.yaml` routes them to one Gotify app per
type, so the phone can mute or prioritise each type separately:

| Match (first wins) | Delivered to | Night mute 23:00–07:00 |
|---|---|---|
| `heartbeat="true"` | dead-man switch only (`DEADMAN_PING_URL`, every 5 min) | no |
| `severity=critical` | Grafana · Critical **and** e-mail (`ALERT_EMAIL_TO`) | no |
| `severity=critical`, `category=infra` | also Grafana · Infrastructure | no |
| `category=security` | Grafana · Security | no |
| `category=kubernetes` | Grafana · Kubernetes | yes |
| `category=network` | Grafana · Network | yes |
| `category=infra` / anything else | Grafana · Infrastructure | yes |

Grafana posts to Gotify directly (`http://192.168.4.13:8800`), not through NPM.

- `templates.yaml` formats the message: summary, the `description` hint (the first thing
  to check), start time, dashboard link and silence link. Firing alerts in a group are
  collapsed into one message (`[FIRING x3] …`).
- `mute-timings.yaml` defines `night` (America/Chicago). Muted alerts aren't dropped: they
  are sent at 07:00 if they're still firing.
- Tokens are Gotify **app** tokens and live in `.env.enc.yaml`. Grafana expands them from
  the container env at provisioning time, so restart grafana after changing them.
- A new rule needs a `category` label, or it falls through to Infrastructure.
- Coverage (40 rules, `rules.yaml`):
  - **kubernetes**: nodes, pods, workloads, OOM, Flux, failed Jobs, kubelet certs, error-log spikes.
  - **network**: gateway down/loss/latency, pf states, services, CPU temp, disk, memory, and
    "OPNsense logs stopped arriving" (catches broken remote syslog).
  - **infra**: exporters, disk full (85% warn / 95% crit / full within 24h), external DAS/USB
    mount missing, read-only filesystem, memory, sustained CPU heat (95 °C for 1 h), disk
    temperature, SMART failure and bad sectors, failed systemd units, overdue backups, and
    stale textfile metrics (the backup/SMART collectors stopped).
  - **security**: Suricata severity 1–2, CrowdSec blocking a LAN host, LAN port scans.
  - **liveness**: PBS container, failed notifications, and the always-firing heartbeat.
- Grafana can't alert about itself. The n8n **Monitoring Watchdog**
  (`kubernetes/apps/n8n/workflows/monitoring-watchdog.json`, on the RPi4) probes Grafana,
  VictoriaMetrics, Loki and Gotify every 5 min and alerts by e-mail, plus Gotify when it
  answers. It also alerts when fewer than 38 active rules are loaded: deleting the
  Homelab folder in Grafana deletes the provisioned rules until
  `docker restart grafana`. If the rule count changes a lot, update `MIN_RULES` in the
  workflow's *Probe failure* node. In return, Grafana's *Monitoring exporter down* rule covers `up{job="n8n"}`.
- Loki's `/ready` can stay 503 ("waiting for 15s after being ready") while Loki works.
  Probe `/loki/api/v1/labels` instead.
- Gotify retention for these apps (90 d) is set in `../home-ops-lxc/gotify/prune.py`.

### Absent data is a failure

Always-on things are **listed by name** in the rule expressions (`k8s-node-not-ready`,
`monitoring-exporter-down`, `key-guest-down`; Talos IPs in `scrape.yaml` job `talos-node`).
A rule written only as `metric == 0` goes quiet when the thing that reports the metric dies.
Add new always-on nodes and services to those lists.

### What still results in silence

| Failure | Who tells you |
|---|---|
| Gotify / CT203 / DAS / Peladn | e-mail |
| Gmail SMTP login revoked | Gotify ("cannot deliver") |
| RPi4 | Grafana (node rule) |
| CT405, Evo-X2, Grafana, rule folder deleted | dead-man switch (heartbeat stops), n8n watchdog |
| WAN or whole-home power | dead-man switch only, by e-mail, to a phone on mobile data |
| The Apps Script (or its Google account) **and** CT405 together | nobody |

### Verifying

Contact point **Test** buttons only prove the token. Prove detection with a real failure:
stop `prometheus-node-exporter` on a host (critical in three places within about 5 min),
stop the `gotify` container while that alert is firing (the e-mail still arrives), and stop the
`grafana` container (the dead-man switch mails within about 20 min, and so does the n8n watchdog).

## Dead-man switch (`deadman/Code.gs`)

A Google Apps Script web app, the only part of the alerting path outside the house. Grafana
POSTs `{}` to it about every 5 minutes; after 15 minutes of silence it e-mails, repeats
hourly, and mails again on recovery. Google receives the empty body, the token, the time and
the home's public IP. Run it in a Google account **other than** the recipient's, so the mail
is not "from yourself" and notifies.

1. In that account open https://script.google.com, **New project**, name it
   `homelab-deadman`, replace `Code.gs` with `deadman/Code.gs`, save.
2. **Project Settings** (gear) > **Script properties** > add `TOKEN` (`openssl rand -hex 24`)
   and `ALERT_EMAIL` (the recipient).
3. **Editor** > pick `setup` in the function list > **Run** > authorise (for your own
   unverified script: **Advanced** > **Go to homelab-deadman**). A "switch armed" mail arrives.
4. **Deploy** > **New deployment** > type **Web app**, *Execute as* **Me**, *Who has access*
   **Anyone** > **Deploy**. Copy the URL ending in `/exec`.
5. `DEADMAN_PING_URL` = that URL + `?token=<TOKEN>`.

After changing the code: **Deploy** > **Manage deployments** > edit > **New version** (the URL
stays the same).

**Test it alone** (before Grafana uses it): do nothing after `setup` and a `[DOWN]` mail
arrives in 15 to 20 minutes. Then `curl -sL -d x "$DEADMAN_PING_URL"` (no `-X POST`; it
must follow the redirect) prints `ok`, and `[RECOVERED]` follows within 5 minutes. Once
Grafana is deployed, script property `LAST_BYTES` should read `2`.

## Next (Tier 2)

smartctl_exporter (drive temps incl. the 26 TB/2 TB externals, `-d sat,16`),
vmalert → Gotify (temp/host alerts), speedtest-exporter. Tier 3: n8n LAN-device watcher.
