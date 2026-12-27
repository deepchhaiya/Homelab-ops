---
name: ask-claude
description: "Ask Claude (through Claude Code, on the owner's plan) when a question is hard: careful writing, reviews, design choices, difficult analysis, or when the user asks for Claude."
version: 1.0.0
platforms: [linux]
---

# Ask Claude

Claude is the first choice for hard questions. Do simple questions, lookups and lab status checks yourself.

Run this with the terminal tool, with the full question between the markers:

```
python3 /opt/data/skills/ask-claude/ask_claude.py <<'QUESTION'
<the question, with every fact Claude needs; it cannot see this chat, the lab or any file>
QUESTION
```

Rules:
- NEVER send email content, money or health matters, family details, passwords, keys or tokens. Answer those yourself.
- One question per task. There is a small daily limit, and it counts towards the owner's plan.
- Give Claude's answer to the user and say that it came from Claude.
- If it prints CLAUDE UNAVAILABLE, answer yourself and say that Claude did not answer. Do not retry.
- Never run `claude` directly, never look inside its home folder, and never use a Claude API key.
