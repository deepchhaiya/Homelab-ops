#!/usr/bin/env python3
"""Ask Claude one question through the real Claude Code program, on the owner's plan. Question on stdin, answer on stdout.

Claude Code keeps the login in its own home folder and is started with no tools, no API keys and no connectors. Run it
where Hermes' own user cannot read that folder: otherwise a tricked Hermes could copy the login or skip these limits.
At most ASK_CLAUDE_DAILY questions a day (default 5), because they count towards the plan's limits. Every question is
logged in asked.jsonl in that folder. Answers must never become training data for a local model.
Exit 1 means Claude did not answer; the message says why. Then answer with the local model.
"""
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HOME = Path(os.environ.get("ASK_CLAUDE_HOME", "/opt/data/claude-home"))
DAILY = int(os.environ.get("ASK_CLAUDE_DAILY", "5"))
ENV = {"HOME": str(HOME), "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "LANG": "C.UTF-8"}     # nothing else

# The model does not reliably follow "never send private things", so the obvious cases are refused here.
# This is a safety net, not a guarantee: it cannot recognise private text without these signs.
PRIVATE = re.compile(
    r"[\w.+-]+@[\w-]+\.\w+|\b(e-?mails?|inbox|bank|balance|salary|payslip|mortgage|loan|tax(es)?|invoice|insurance|ssn|"
    r"social security|credit card|password|passphrase|api key|secret|token|private key|diagnos\w+|prescription|"
    r"doctor|medical|my (wife|husband|daughter|son|kids?|child(ren)?|mom|mother|dad|father))\b", re.I)


def stop(why):
    print(f"CLAUDE UNAVAILABLE: {why}. Answer with the local model and say that Claude did not answer.", file=sys.stderr)
    sys.exit(1)


def main():
    question = sys.stdin.read().strip()
    if not question:
        stop("no question on stdin")
    if hit := PRIVATE.search(question):
        stop(f"this looks private (found {hit.group(0).split('@')[0][:20]!r}), so it stays on the local model")
    exe = shutil.which("claude", path=ENV["PATH"])
    if not exe:
        stop("Claude Code is not installed")
    try:
        login = json.loads(subprocess.run([exe, "auth", "status"], env=ENV, capture_output=True, text=True, timeout=30).stdout)
    except (ValueError, OSError, subprocess.TimeoutExpired):
        stop("could not read the login status")
    if login.get("authMethod") != "claude.ai" or login.get("apiProvider") != "firstParty":
        stop("not signed in with a Claude plan, so a call could be billed")

    HOME.mkdir(mode=0o700, parents=True, exist_ok=True)
    count_file = HOME / f"asked-{datetime.date.today()}"
    asked = int(count_file.read_text()) if count_file.exists() else 0
    if asked >= DAILY:
        stop(f"today's limit of {DAILY} questions is used")
    count_file.write_text(str(asked + 1))       # counted before the call, so a crash loop cannot exceed the limit
    with open(HOME / "asked.jsonl", "a", encoding="utf8") as fh:
        fh.write(json.dumps({"at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"), "question": question}) + "\n")

    with tempfile.TemporaryDirectory() as empty:
        try:
            p = subprocess.run([exe, "-p", "--model", "sonnet", "--output-format", "json", "--tools", "",
                                "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence"],
                               input=question, env=ENV, cwd=empty, capture_output=True, text=True, timeout=240)
            answer = json.loads(p.stdout)
        except (ValueError, OSError, subprocess.TimeoutExpired) as e:
            stop(f"{type(e).__name__}")
    if answer.get("is_error") or not answer.get("result"):
        stop(str(answer.get("result") or answer.get("subtype"))[:200])
    print(answer["result"])


if __name__ == "__main__":
    main()
