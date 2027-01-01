# Qwen4-35B-A3B on the Evo-X2 host

Chat model for both Hermes agents, Hindsight (retain, reflect) and the curator brief. Replaces `qwen3.6:35b-a3b` on Ollama (2026-12-31).

**Why not Ollama:** 0.33.3 cannot load Qwen4, and newer versions still had open Qwen4 bugs. llama.cpp b13876 with Vulkan ran it without
trouble: 36 tokens/s, 12 of 12 test questions answered, 83 C at most. Ollama stays for `qwen3.5:9b` (curator scoring, digest) and
`qwen3:4b-instruct` (Hindsight consolidation). When Ollama runs Qwen4 well, moving back is a change of address and model name.

| What | Value |
|---|---|
| Address | `http://192.168.4.84:8099/v1` (OpenAI style), LAN only through nftables, no key: the same as Ollama |
| Model name | `qwen4:35b-a3b` |
| Context | 131,072 tokens, one request at a time |
| Thinking | `reasoning_effort`: `none`, `low`, `high`, `xhigh`. **Not `medium`**, that is refused. Unset means `high` |
| Images | yes, through `mmproj-F16.gguf` |

**Mesa is unpacked in `/opt/qwen4/mesa`, never installed on the host.** Ollama picks up every Vulkan driver it finds, so an installed
Mesa could make it leave ROCm.

**Measured 2026-12-31:** 45.3 of 51.5 GB GPU memory in use with this and both small Ollama models loaded, nothing on the CPU. A 79,000-token
prompt takes 110 s to read. A 15,000-token prompt takes 20 s the first time and 3 s when it comes back after another job.

## Files in `/opt/qwen4`
| File | Source |
|---|---|
| `Qwen4-35B-A3B-UD-Q4_K_XL-0000{1,2}-of-00002.gguf`, `mmproj-F16.gguf` | `unsloth/Qwen4-35B-A3B-GGUF` on Hugging Face, revision `e1bd2361e113c6445bcacb4f1f9c8b99e46a2dda` |
| `llama/` | llama.cpp release b13876, Linux x64 Vulkan build |
| `mesa/`, `radeon.json` | Debian's `mesa-vulkan-drivers`, unpacked with `dpkg-deb -x`, and a driver file that points into it |

## Install
```bash
cp qwen4.service /etc/systemd/system/ && cp ../ollama-host/nftables-ollama.conf /etc/nftables.d/ollama.conf
nft -f /etc/nftables.d/ollama.conf
systemctl daemon-reload && systemctl enable --now qwen4
curl -s http://127.0.0.1:8099/health          # {"status":"ok"} after about 20 s
```

## Way back
`qwen3.6:35b-a3b` stays on disk in Ollama until Qwen4 has proven itself. Revert the commit that switched the apps, then
`systemctl disable --now qwen4`. Never run both at once: they do not fit in 48 GB of GPU memory together with the two small models.
