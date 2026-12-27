# system-administrator skill (retired)

Hermes no longer gets this skill. Nothing in this folder is deployed, and the init container in [`deployment.yaml`](../../deployment.yaml)
deletes the copy that older versions left on the Hermes volume.

| Path | Status |
|---|---|
| `scripts/ssh_run.py`, `scripts/ssh_exec.py` | **Never ship these to Hermes.** For an admin machine only: they read `HERMES_SSH_KEY`, `HERMES_SSH_KNOWN_HOSTS` and `HERMES_AUDIT_LOG` |
| other files in `scripts/` | Unused |
| `skill-content.enc.yaml` | Unused: the old encrypted instructions |
