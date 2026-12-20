# First-boot local AI models and key import (v2.6)

OverPulse OS v2.6 does **not** bake model weights into `system.img`. The
downloader `overpulse-fetch-models.sh` downloads the configured local Ultron
GGUF model into user data storage after boot. No API keys, tokens, or
`cloud-keys.env` file are in the image.

## What is in the image

- `/system/bin/overpulse-fetch-models.sh` and `/system/bin/overpulse-fetch-models`
  (also in `/system_ext/bin` and `/system/opt/overpulse-os/`), mode `0755`.
- `/system/etc/overpulse/models-manifest.json`, a non-secret JSON manifest.
- `/system/bin/curl` and `/system/bin/bash`, static ARM64 binaries added for
  the GSI (the Android 18 GSI has neither).
- `/system/etc/overpulse/cacert.pem`, the public Mozilla CA bundle used by the
  static curl for HTTPS verification.
- `/system/etc/resolv.conf`, a public DNS fallback (`8.8.8.8`, `1.1.1.1`) for
  the static curl in the GSI.

The init script `init.overpulse.rc` creates `/data/local/overpulse`, its
config, state, and temp folders, runs `overpulse-first-boot`, and copies the
helper and manifest into the user-data config folder. It also creates the
default model directory:

```text
/data/local/overpulse/.local/share/aicore/models
```

The downloader never writes to `/system`, `/system_ext`, `/product`, or
`/vendor`. If `$HOME` is not writable, it uses `/data/local/tmp/overpulse-models`.

## Manifest

`models-manifest.json` contains only public model details. No credentials or
credential fields are allowed. The default v2.6 model is:

| Field | Value |
| --- | --- |
| ID | `ultron-qwen2.5-0.5b` |
| File | `Qwen2.5-0.5B-Instruct-Q4_K_M.gguf` |
| Source | `https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf` |
| Size | `397808192` bytes (about 379 MiB) |
| SHA-256 | `6eb923e7d26e9cea28811e1a8e852009b21242fb157b26149d3b188f3a8c8653` |
| Minimum free space | `536870912` bytes (512 MiB) |

## Post-boot download steps

Connect to the booted VM or phone and open a shell:

```bash
adb shell
```

Use a writable user-data directory for an `adb shell` session:

```bash
export OVERPULSE_MODEL_DIR=/data/local/tmp/overpulse-models
overpulse-fetch-models.sh --check
overpulse-fetch-models.sh --dry-run
overpulse-fetch-models.sh --model ultron-qwen2.5-0.5b
```

Other commands:

```bash
overpulse-fetch-models.sh --list          # list models and installed state
overpulse-fetch-models.sh --check         # check tools, manifest, space, SHA-256
overpulse-fetch-models.sh --dry-run       # print the plan, download nothing
overpulse-fetch-models.sh --self-test     # run the built-in unit test
overpulse-fetch-models.sh --all           # select every non-optional model
overpulse-fetch-models.sh --force         # ignore active_workload deferral
```

Behavior:

- **Resume:** partial files are saved as `<file>.part` and continued with
  `curl -C -`. A complete partial file is verified and renamed.
- **Disk check:** free space is compared with `min_free_bytes` before each
  download. A shortfall stops the download and prints the needed space.
- **SHA-256 verification:** a finished download must match the manifest SHA-256
  and size, or it is removed and the command fails.
- **Active-workload deferral:** if
  `/data/local/overpulse/state/active_workload` or
  `$HOME/.local/state/aicore/active_workload` exists, downloads defer with a
  `deferred` status. Use `--force` only when you want to download during a
  workload. The bundled wrapper can also set `OVERPULSE_WORKLOAD_LOCK`.
- **Self-test:** runs 10 checks in a temporary directory with a fake curl; it
  does not use the network or touch `/system`.

After the download, point the local Ultron launcher at the model:

```bash
export OVERPULSE_ULTRON_MODEL=/data/local/tmp/overpulse-models/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf
overpulse-ultron-server --print
```

`overpulse-ultron-server` uses `llama-server` on `127.0.0.1:8080`. A local
`llama-server` binary must be present and executable (`OVERPULSE_ULTRON_BIN`
can set its path). The static curl and CA bundle only download the model; they
are not an inference runtime.

## Post-boot API key import (one time)

Never put API keys in the manifest, repository, image, ZIPs, or website. Enter
the key after boot with Agent Settings, or pipe one line to the helper:

```bash
printf '%s\n' "$NVIDIA_API_KEY" | overpulse-agent-save-key --stdin
overpulse-agent-save-key --status
overpulse-agent-save-key --clear
overpulse-agent-save-key --self-test
```

The helper accepts only one `nvapi-` line, rejects positional keys, and writes
`persist.overpulse.nvidia_api_key`. Shared non-secret property names, defaults,
and endpoints are in `/system/etc/overpulse/agent-settings.env`.

**SELinux note:** the fast GSI image injects the helper and configs, but it
does not compile new SELinux policy. If `setprop` is denied in Enforcing mode,
import the key through the OverPulse AI Agent Settings app after a full AOSP
build with the policy files, or use a root-enabled debug session. Do not set
SELinux to Permissive on a daily phone.
