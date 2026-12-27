# system-administrator skill (retired)

Replaced by [`lab-read`](../lab-read/SKILL.md), which only reads. The init container in [`deployment.yaml`](../../deployment.yaml) deletes the
old copy of this skill from the Hermes volume.

| Path | Status |
|---|---|
| `service_health.py`, `vm_query.py`, `loki_query.py`, `grafana_query.py`, `beszel_query.py`, `k8s_status.py`, `proxmox_status.py` in `scripts/` | Shipped to Hermes as part of `lab-read` |
| `scripts/ssh_run.py`, `scripts/ssh_exec.py` | **Never ship these to Hermes.** For an admin machine only: they read `HERMES_SSH_KEY`, `HERMES_SSH_KNOWN_HOSTS` and `HERMES_AUDIT_LOG` |
| `scripts/repo_read.py`, `scripts/git_propose.py` | Unused |
| `skill-content.enc.yaml` | Unused: the old encrypted instructions |
