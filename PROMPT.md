<!--
  Generated from 20-ubuntu-spec.md in the maintainer's private meta repository
  (Local-LLM-Stack-Meta) by tools/export_prompt.py. Do not edit here:
  change the spec there and export again.
-->

> **About this file.** This is the complete specification Linux-Local-LLM-Stack is built
> from: give it to Claude with an empty folder to rebuild the repository,
> or with this repository to change it. It names some companion documents
> (`01-shared-core.md`, `40-ci-and-testing.md`, `50-release-runbook.md`,
> `60-lessons-learned.md`, `80-backlog.md`). Those live in the maintainer's
> private meta repository. The rules they share with this spec are copied
> in below; the rest are the maintainer's working notes.

# 20 — Rebuild spec: Linux-Local-LLM-Stack (`llmstack-ubuntu.sh` v1.5.2)

**Use this prompt to rebuild the repository from an empty folder, or to change it.**
- Give the whole file to Claude with the instruction: *"Build (or update) the repository described here. Follow it exactly; where it is silent, ask."*
- It is self-contained. The `SHARED` blocks are kept identical to `01-shared-core.md`.
- Pair it with `50-release-runbook.md` to ship, and with `60-lessons-learned.md` to avoid repeating mistakes.

| | |
|---|---|
| Repository | `cautionespn/Linux-Local-LLM-Stack` (public, GPL v3) |
| Current version | 1.5.2 (2026-12-14), tag `1.5.2` |
| Catalogue generation | 3.4.0 |
| Verified on | CI only: real installs on GitHub `ubuntu-24.04` (amd64, both runtimes) and `ubuntu-24.04-arm`; unit tests on 24.04 and in an `ubuntu:26.04` container |
| Not verified | real GPU hardware, a real 26.04 install, `ubuntu-drivers install` |

---

## 1. Objective

The deliverables are:
- one shell script that provisions the stack on Ubuntu;
- a GitHub-style README;
- workflows that lint the script, unit-test it with stubbed hardware and services, and **really install** it on hosted runners.

## 2. Target environment

- **Ubuntu 24.04 LTS and 26.04 LTS**, amd64 and arm64.
  - Read `/etc/os-release` as data, never by sourcing it.
  - Refuse anything else in preflight; 22.04 is out of scope.
- **bash.** The script is run by a normal user with sudo rights, or by root, and calls `sudo` only where needed through `as_root`.
- **systemd** must be PID 1 (`/run/systemd/system`). Refuse containers and WSL without systemd.
- Fresh server installs, administered over SSH, no desktop.
- Nothing site-specific.
- **Test hooks:**
  - `LLMSTACK_CONFIG_DIR` overrides `/etc/llmstack`.
  - `LLMSTACK_ROOT` prefixes every hardware read (`/sys`, `/proc`, `/dev`, `/etc/os-release`, `/usr/share/vulkan`) so detection can run against a fake tree.
  - `LLMSTACK_BLOBS_DIR` replaces the store's `blobs` folder for the saved-progress reader only. Nothing else uses it, and it is only read.

## 3. Deliverables

1. **`llmstack-ubuntu.sh`:** one file. The installer has no companion scripts.
2. **`README.md`.**
3. **`tests/unit.sh`:** about 240 checks (224 as root, which skips the two hidden-store cases), needing no root and no network (§14).
4. **`.github/workflows/ci.yml`** and **`.github/workflows/release-asset.yml`:**
   - The release workflow attaches the script and refuses a tag ≠ `SCRIPT_VERSION`.
   - The Quick start downloads `releases/latest/download/llmstack-ubuntu.sh`.
5. **`.shellcheckrc`:** the only lint config, with `external-sources=true` and nothing disabled globally. The inline directives, each with its reason:
   - `SC2016` on `STATUS_BODY` and the `sudo_line` command template
   - `SC2086` on the unquoted conflict-package list
   - `# shellcheck source=/dev/null` on the config `source`
6. **`LICENSE`:** GPL v3, stated in the script header and the README.
7. **`PROMPT.md`:** this file, exported with `tools/export_prompt.py` from the meta repo (a short preamble says the files it names live in the maintainer's private meta repo). Never edit it by hand; change this spec and export again.

## 4. Stack

| Component | How it runs |
|---|---|
| Ollama | systemd `ollama.service` (official unit, `WantedBy=multi-user.target`), user `ollama` |
| Open WebUI | `--webui-runtime docker` (default): official container via Compose; `--webui-runtime venv`: uv-managed Python 3.11 venv under systemd `llmstack-openwebui.service`, user `open-webui` |
| SearXNG | `docker.io/searxng/searxng:latest` container on `127.0.0.1:<port>:8080`, or remote via `--searxng-url` |
| Docker Engine | Docker's apt repository (deb822 `docker.sources`), only when a container is needed |
| uv | `/usr/local/bin/uv`, venv runtime only |

**Why Docker is the default:** Open WebUI supports Python 3.11–3.12 only, and Ubuntu 26.04 ships 3.14. The venv runtime gets 3.11 from uv and never touches the system Python.

## 5. Ollama

**Installation.** Skipped when Ollama is already installed and matches any `--ollama-version` pin; `--update` always reinstalls. Downloads use `curl -fL --max-time 3600`, with `--progress-bar` on a TTY and `-sS` otherwise. Use Ollama's **manual install**:
1. Download `https://ollama.com/download/ollama-linux-${ARCH}.tar.zst`, adding `?version=X.Y.Z` when `--ollama-version` is given.
2. Stop the service.
3. `rm -rf /usr/local/lib/ollama`, as the official instructions require.
4. `tar -C /usr/local --zstd -xf` the archive.
5. On amd64 with an AMD GPU, also extract `ollama-linux-amd64-rocm.tar.zst`.

**Never use `install.sh`.** It installs NVIDIA's CUDA driver whenever it finds an NVIDIA GPU without working `nvidia-smi`, with no opt-out. This was verified in v0.35.0's source.

**The service account and unit.**
- Create the user with `useradd -r -s /bin/false -U -m -d /usr/share/ollama ollama`.
- Add it to the `render` and `video` groups when they exist.
- The unit file `/etc/systemd/system/ollama.service` contains:
  - `ExecStart=/usr/local/bin/ollama serve`
  - `User=ollama`, `Group=ollama`
  - `Restart=always`, `RestartSec=3`
  - a `PATH` environment line
  - `WantedBy=multi-user.target`
- Settings go only in the drop-in `/etc/systemd/system/ollama.service.d/llmstack.conf`: `Environment="OLLAMA_HOST=127.0.0.1:11434"`.
- Then `daemon-reload`, `enable`, `restart`, and wait up to 30 s for `/api/version`.

**The NVIDIA driver.**
- When a card with vendor `0x10de` exists but `nvidia-smi` does not work, explain and ask, defaulting to no.
- Yes runs `apt-get install -y ubuntu-drivers-common` and then `ubuntu-drivers install`, and reports that a reboot is needed.
- `--nvidia-driver install|skip` answers the question in advance. `--yes` never does.

**AMD and Intel.**
- AMD: no driver installation. Report whether `/dev/kfd` exists (ROCm). AMD lists ROCm 7 for 24.04; on 26.04, Vulkan is the path.
- Intel: Vulkan only. Integrated GPUs need `OLLAMA_IGPU_ENABLE=1`, which the script does not set.

## 6. Open WebUI and SearXNG

**Docker runtime.**
- One Compose project at `/opt/llmstack/compose.yaml` (`name: llmstack`), regenerated on every install.
- Service `open-webui`:
  - `ghcr.io/open-webui/open-webui:main`, container name `llmstack-open-webui`, `network_mode: host`, `restart: unless-stopped`
  - `env_file: /etc/llmstack/openwebui.env`
  - environment: `PORT`, `OLLAMA_BASE_URL=http://127.0.0.1:11434`, `DATA_DIR=/app/backend/data`, `ENABLE_WEB_SEARCH=true`, `WEB_SEARCH_ENGINE=searxng`, `SEARXNG_QUERY_URL=<url>/search?q=<query>`
  - volume `/var/lib/llmstack/open-webui:/app/backend/data`
- Host networking means it reaches Ollama on loopback, and **ufw rules apply**. Ports published by Docker bypass ufw.

**venv runtime.**
- Create the system user with `useradd -r -s /usr/sbin/nologin -d /var/lib/llmstack/open-webui -M -U open-webui`.
- Install uv, if it isn't already on PATH, with `curl -LsSf --max-time 120 https://astral.sh/uv/install.sh | sudo env UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh`.
- Run every uv command as root with `UV_PYTHON_INSTALL_DIR=/opt/llmstack/python` and `UV_CACHE_DIR=/opt/llmstack/.uv-cache`:
  1. `uv venv --python 3.11 /opt/llmstack/openwebui-venv`, only if `bin/python` is missing.
  2. `uv pip install --python /opt/llmstack/openwebui-venv/bin/python --upgrade torch --index-url https://download.pytorch.org/whl/cpu`
  3. `uv pip install --python /opt/llmstack/openwebui-venv/bin/python --upgrade-package open-webui open-webui`. This keeps the CPU torch (open-webui#29490).

  Without `--python`, uv run as root does not target the venv.
- `chown -R` the data directory and the package's `open_webui/static` folder to `open-webui`. Open WebUI rewrites `static` at every start.
- The unit `llmstack-openwebui.service`:
  - `User=`/`Group=open-webui`
  - `WorkingDirectory` set to the data dir
  - `EnvironmentFile=/etc/llmstack/openwebui.env`
  - `Environment=` lines: `DATA_DIR`, `OLLAMA_BASE_URL` and the web-search variables
  - `ExecStart=<venv>/bin/open-webui serve --host 0.0.0.0 --port <port>`
  - `Restart=always`, `RestartSec=5`, `LimitNOFILE=65536`
  - `After=network-online.target ollama.service`, `Wants=network-online.target`, `WantedBy=multi-user.target`
- **Switching from venv to docker** (`WEBUI_RUNTIME=docker` and the unit file exists), before the containers start:
  1. `systemctl disable --now llmstack-openwebui`, delete the unit file, `systemctl daemon-reload`. Always: the unit is regenerated if the runtime switches back.
  2. Still inside that "unit file exists" branch, so it is asked once, at the switch: if any of `$VENV_DIR`, uv's Python (`$UV_PYTHON_DIR`, `/opt/llmstack/python`) or uv's cache (`/opt/llmstack/.uv-cache`) exists, say their combined size (`du -sch`), that switching back rebuilds them and that the data is shared and untouched. Then ask `Delete the venv Open WebUI install (<size>)?` with `confirm` (defaults to no; `--yes` never answers it). Yes deletes all three; no prints the `sudo rm -rf` line for later. The cache must go too: uv hard-links packages from it into the venv, so deleting only the venv frees little.
  - Open WebUI data in `/var/lib/llmstack/open-webui` is shared by both runtimes and is never touched. The `open-webui` system user and `/usr/local/bin/uv` stay; `--uninstall` offers to remove them.
- Switching from docker to venv needs nothing extra: the regenerated compose file no longer has `open-webui`, and `up -d --remove-orphans` removes its container.

**The secret.**
- `/etc/llmstack/openwebui.env` (0600, root) holds `WEBUI_SECRET_KEY=$(openssl rand -hex 32)`.
- It is created once and reused.

**SearXNG settings** (`/etc/llmstack/searxng/settings.yml`, written once, never overwritten):
- `use_default_settings: true`
- `server.secret_key` generated
- `limiter: false` (a private instance needs no Valkey)
- `image_proxy: true`
- `search.formats: [html, json]` (Open WebUI needs json)

**Container settings.**
- SearXNG is a **second service, `searxng`, in the same `llmstack` Compose project**:
  - `container_name: llmstack-searxng` (CI asserts this name)
  - `restart: unless-stopped`
  - ports `127.0.0.1:<port>:8080`
  - env `SEARXNG_BASE_URL=http://127.0.0.1:<port>/`
  - volume: the directory `/etc/llmstack/searxng` at `/etc/searxng`
- The Compose file is written when the runtime is docker **or** SearXNG is local, so venv plus local SearXNG still uses Compose. When neither applies, the file is deleted.
- `--searxng-url` uses a remote instance and installs no SearXNG container. Docker is then needed only for the docker runtime.

**Web-search settings** are Open WebUI ConfigVars, applied at first launch only. The README says the admin page is authoritative afterwards.

**On Linux, containers restart at boot with nobody logged in.** The macOS reboot limitation does not exist here.

**Docker Engine install.**
- If `docker` and `docker compose` already work, use them.
- If `docker` and `docker compose` already work, also run `systemctl enable --now docker`.
- Otherwise, remove conflicting distro packages, **only after the user confirms**: `docker.io docker-compose docker-compose-v2 docker-doc podman-docker containerd runc`. Answering no aborts the install with an error.
- If any apt source already points at `download.docker.com/linux/ubuntu`, reuse it. Two sources with different `Signed-By` values make apt refuse to run.
- Otherwise add the keyring at `/etc/apt/keyrings/docker.asc` and the deb822 `/etc/apt/sources.list.d/docker.sources`, using `UBUNTU_CODENAME` and `dpkg --print-architecture`.
- Install `docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin`, then `enable --now docker`.
- **Never add anyone to the `docker` group** (root-equivalent).

## 7. Files and commands

| Path | Contents |
|---|---|
| `/etc/llmstack/config` | `WEBUI_RUNTIME`, `SEARXNG_MODE`, `SEARXNG_URL`, `SEARXNG_HOST_PORT`, `WEBUI_PORT`, `LLMSTACK_SCRIPT` (0644) |
| `/etc/llmstack/models.catalog` | catalogue (0644) |
| `/etc/llmstack/openwebui.env` | secret (0600) |
| `/etc/llmstack/searxng/settings.yml` | SearXNG |
| `/opt/llmstack/` | `compose.yaml`, or `openwebui-venv/` plus `python/` |
| `/var/lib/llmstack/open-webui/` | data; backups sit beside it as `open-webui.backup-YYYYMMDD-HHMMSS` |
| `/usr/share/ollama/.ollama/models` | models |
| `/usr/local/bin/llm{status,start,stop,upgrade}` | small scripts, not rc-file functions |

**The `llm*` commands.**
- `llmstatus` embeds `STATUS_BODY`, the same string `--status` evals.
- The other three call `sudo` when not root:
  - `llmstart` starts `ollama` and, in the venv runtime, `llmstack-openwebui`, then runs `docker compose up -d`.
  - `llmstop` stops them.
  - `llmupgrade` never calls sudo; it execs the recorded `LLMSTACK_SCRIPT --update "$@"`, or prints where to download the script.

**Root-owned catalogue.**
- Every write goes through `as_root` or `put_file` (`install -D -m`).
- When a user without cached sudo runs `--recommend` and no catalogue exists, the script writes the built-in catalogue to a temporary file, uses it, and deletes it on exit. It never prompts for a password.
- `settle_catalog` writes the real file once the install has sudo.

## 8. Modes and CLI

**Modes:**
- `--install` (default)
- `--update` (alias `--upgrade`)
- `--status`
- `--recommend`
- `--sync-models`
- `--benchmark`
- `--uninstall`
- `--check-models`
- `--refresh-catalog`
- `--refresh-catalog-apply`
- `--adopt TAG` (repeatable, or comma-separated)
- `--adopt-fitting`
- `--version`
- `--help` (also `-h`)

**Options:**
- `--webui-runtime docker|venv` (remembered)
- `--searxng-url URL` (must start with `http://` or `https://`)
- `--searxng-port PORT` (default 8888)
- `--webui-port PORT` (default 8080)
- `--model TAG`
- `--no-model`
- `--ollama-version X.Y.Z` (`^[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?$`)
- `--nvidia-driver install|skip`
- `--yes`
- `--discover`
- `--accept-new`

Settings come from `/etc/llmstack/config` first; flags override them.
- `--searxng-port` also forces local mode and a `127.0.0.1` URL.
- `--searxng-url` forces remote mode, and wins if both are given.

**Install flow.**
1. Preflight: OS, architecture and systemd.
2. Print the detected system, the runtime and the SearXNG mode.
3. Port checks with `ss -ltnpH`, warning with the owning process. Holders matching `open-webui`, `python` or `docker` on the WebUI port, and `docker` on the SearXNG port, are expected on a re-run and not warned about.
4. Model choice: the daily pick, else the light pick, else none. `--model` skips the fit checks; `--no-model` skips the download.
5. A disk warning if free space is less than the model plus 10 GB.
6. `confirm_install` (`--yes` answers it).
7. `sudo -v` up front, then `settle_catalog`.
8. `apt-get install curl ca-certificates zstd openssl`.
9. The NVIDIA question.
10. Ollama.
11. Directories, the secret, Docker if needed, SearXNG settings, the venv if chosen, `compose up -d --remove-orphans` if needed.
12. Wait up to 60 s for SearXNG JSON.
13. Write the config and the commands.
14. Pull the model, trapping Ctrl-C.
15. Wait up to 240 s for Open WebUI.
16. The `SETUP COMPLETE` summary, plus a reboot note if a driver was installed.

An `EXIT` trap during install prints the exit code, the log commands (`journalctl -u ollama`, `journalctl -u llmstack-openwebui`, `docker compose logs`) and that re-running is safe.

**`--update`:**
- `sudo -v`.
- Back up the data dir with `cp -a`; abort if that fails.
- Force-reinstall Ollama.
- Venv runtime: stop the service, run the torch-then-open-webui upgrade, then start it, even if the upgrade failed.
- `compose pull` and `compose up -d --remove-orphans`.
- Wait 180 s.
- Run the catalogue age report and `--check-models`.
- Print the daily pick and point at `--sync-models`.

**`--uninstall`.** Begin, then nine steps. Each asks, defaulting to no:
1. Services, units and the drop-in.
2. Images.
3. `/opt/llmstack`.
4. Data (two confirmations), then the backups, then remove `/var/lib/llmstack` if it is empty.
5. Models.
6. Ollama binary, libraries and user, keeping `/usr/share/ollama` if the models were kept.
7. The `open-webui` user.
8. The commands.
9. `/etc/llmstack`.

Then two optional steps:
- **uv.**
- **Docker Engine:** purge the packages and the source and keyring, keeping `/var/lib/docker`.

NVIDIA drivers are never touched.

**`--benchmark`:**
- Requires `/api/version`. If none of the picks is installed and no `--model` is given, warn and exit 0.
- For each installed current pick, or `--model`: warm up with `num_predict 1`, then generate 128 tokens at temperature 0.
- tok/s = `eval_count / (eval_duration / 1e9)`.
- GPU share comes from `/api/ps` as `size_vram × 100 / size`. Strip the nested `details` object before splitting the JSON on `{`.
- Verdicts:
  - `SPILLS to CPU (<n>% on GPU)` when a GPU sizes the picks and the share is under 100%.
  - `SLOW: below 8 tok/s` for dense models.
  - `OK` otherwise.

<!-- SHARED:sync -->
### `--sync-models` (shared contract)

This mode brings installed models in line with the current picks. **The safety property is order: every chosen pull must succeed before anything is removed.** Every change needs a yes, every prompt defaults to no, and bare Enter means no.

1. **Daemon check.** `ollama list` must succeed. Otherwise say "Cannot reach Ollama. Start the stack (llmstart), then re-run. Nothing was changed." and exit 1.
2. **Catalogue lineage.** If the `Catalogue-Generation` marker is missing or older than the built-in generation:
   - Explain that newer models will not appear until the catalogue is replaced.
   - Say that a backup is kept and hand-added rows can be copied back.
   - Say that adding the current marker line stops the offer.
   - Then ask "Back up your catalogue and replace it with the built-in one?"
3. **Picks.** Compute every role's pick and collapse them to one line per unique tag, listing every role it serves. Treat a tag with no `:` as `:latest` everywhere. Show each pick as:

   ```
     <tag padded 30> <size> GB  <arch>  <state>  <roles>
   ```

   The state is one of:
   - `not installed`
   - `current`: the `ollama list` ID matches what the registry serves for the tag, asked with `Accept: application/vnd.ollama.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json`:
     - a **single manifest**: the ID equals the first 12 hex characters of its SHA-256;
     - a **manifest list** (a body with a `"manifests"` array and the media type `application/vnd.ollama.manifest.list.v2+json`, one entry per build, such as GGUF for llama.cpp and MLX safetensors): the ID equals the first 12 hex characters of **any** entry's digest. Ollama pulls one entry of its own choosing (MLX on deepthought with Ollama 0.40.22) and its ID is that entry's digest, so any entry is a current build of the tag.
   - `outdated`: no match.
   - `unchecked`: the registry was unreachable, the manifest could not be fetched, or a list had no entry digests.

   Before macOS 3.11.2 and Ubuntu and Windows 1.5.2 the check asked for the Docker manifest only. For a tag the registry also serves as a list, that is the GGUF entry, so an MLX pull was always `outdated` and its update downloaded nothing (deepthought, LLM-019 to LLM-021, 2026-12-14: Ollama 0.40.22 pulled `qwen4:35b-a3b` as MLX, ID `8669a5d169d3`, the list's second entry). Registry probes and the refresh's alias IDs still ask for the Docker manifest only.

   If no role has a pick, warn "Nothing in the catalogue fits this machine, so there is nothing to sync." and exit 0, before any registry check.

   Otherwise check reachability once. If the registry is unreachable, print "(Registry unreachable: installed picks were not checked for newer builds.)" and carry on.

   Then print the **pending suggestions** report (registry block), which also follows the "Nothing in the catalogue fits" warning.
4. **Choose.** Go through the picks in order:
   - For each `not installed` pick: "Pull <tag> (about <size> GB) for: <roles>?"
   - For each `outdated` pick: "Update <tag> for: <roles>? Your build is older than the registry's (download up to <size> GB)."
5. **Removal candidates** are installed models that are no current pick. Declining a pick's pull never makes it a removal candidate. If nothing is chosen and there are no candidates, say "Nothing to do: ..." and exit 0.
6. **Disk check.** Updates count at full size. If free disk is less than the chosen sizes plus 10 GB:
   - Warn, and say "Nothing was changed. To free space first, run --sync-models again, decline every pull, and answer yes to the removals you want."
   - Exit 1.
7. **Pull** everything chosen. On Ctrl-C during a pull or a resume pause, say "Pull interrupted. Nothing was removed. Re-run to resume the download." and stop: bash traps `INT`; PowerShell, where a stop skips `catch` but runs `finally`, prints it from a `finally` guarded by "not done and no ordinary error", around the whole resume loop. If any pull fails, list the failures, say "no models were removed", and exit 1.

   **Resume a cut-off pull.** When a pull fails, probe its tag's manifest once with the registry check. Only a 200 means the download was cut off; then pull the tag again automatically, measuring how much Ollama has saved between attempts. Any other answer stops resuming that tag at once.
   - **Saved progress** is read from the `blobs` folder of the platform's model store; each spec names the store and how it is read. It is the sizes of finished blob files (read so that the user's environment can't rescale them: GNU `ls` obeys `BLOCK_SIZE` and `LS_BLOCK_SIZE`) (`sha256-` and 64 hex digits, no suffix) plus the `Completed` values in Ollama's part files (`sha256-<64 hex>-partial-<n>`, one JSON object each). Ollama discards the bytes of a reset connection and saves a part's progress only when its connection ends cleanly or the pull stops, so this is exactly what the next attempt keeps. It is Ollama's internal format, not an API (checked against `server/download.go` on main, 2026-10-19). If the folder is missing or can't be read, or a part file has no `Completed` number, progress is **unknown**.
   - Measure before the first attempt and after each failed one, then print one line and pause before the next attempt. Amounts are `<x.x> GB` (10^9 bytes), or `<n> MB` under 1 GB:
     - progress grew: "Attempt <n> was cut off; <amount> more is saved. Resuming in <pause> s (Ctrl-C stops)."
     - no growth: "Attempt <n> was cut off and saved nothing new (<k> of 3 in a row). Resuming in <pause> s (Ctrl-C stops)." On the third such attempt in a row, print "No progress in 3 attempts in a row; giving up on <tag> for now." instead, and stop. Growth resets the count.
     - unknown (before or after the attempt): "Attempt <n> of 10 was cut off (saved progress can't be read here). Resuming in <pause> s (Ctrl-C stops)." On the tenth attempt or later (attempts are counted from the first, known progress included), print "Giving up on <tag> for now after <n> attempts." instead, and stop.
   - A tag that stops resuming is a failed pull. There is no cap while progress grows; the download's size bounds it.
   - Constants: `RESUME_STALL_LIMIT=3`, `RESUME_BLIND_LIMIT=10`, `RESUME_PAUSE_S=10` (PowerShell: `$Script:ResumeStallLimit`, `$Script:ResumeBlindLimit`, `$Script:ResumePauseS`). Test hook: `LLMSTACK_RESUME_PAUSE=<seconds>` replaces the pause when it is all digits, with nothing else (not even a trailing newline); anything else is ignored. It is not in the help.

   **Say why each pull failed.** Ollama's own error does not tell a missing tag from a dropped connection, so probe each failed tag's manifest once with the registry check (the same endpoint and timeout) and print it with a reason:
   - 200: `download failed (the tag is in the registry)`
   - 404: `tag not found in the registry`
   - anything else: `registry unreachable`

   Then print one hint for each reason that occurred, in that order:
   - "The registry has the tag, so the download itself was cut off. A VPN, proxy or security software between this machine and the registry may be resetting long downloads. Downloaded parts are kept, so re-running resumes them."
   - "Check the tag at https://ollama.com/library."
   - "The registry did not answer. Check this machine's network, then re-run."

   Never suggest checking the tag when the registry served it (MBP5800, 2026-10-05: Zscaler reset every blob download while the manifests loaded, and the old message blamed the tags).
8. **Remove**, one model at a time:
   - Show the model's name and size.
   - If `ollama show` lists an `embedding` capability, warn that Open WebUI may use it for document search.
   - Ask "Remove <model>?"
9. **Summary.** Print a `SYNC COMPLETE` banner, then the Pulled, Updated, Removed and "Kept, not a current pick" lists, each showing `(none)` when empty. If anything was removed, add a reminder to choose a new default model in Open WebUI.

When stdin is a list of answers, as in tests, loops that prompt must not consume that list. In bash, iterate over fd 3.
<!-- /SHARED:sync -->

**Resuming on Ubuntu.** The store is `/usr/share/ollama/.ollama/models`. Its owner is the `ollama` user, and Ubuntu's default home mode usually makes it unreadable to anyone else.
- `_saved_bytes` reads the `blobs` folder directly when it can (always as root). Otherwise it reads through `sudo -n`, which never prompts. Without either, progress is unknown and the 10-attempt limit applies.
- The helpers match macOS: `_saved_bytes`, `_pull_resuming`, `_human_bytes`.

<!-- SHARED:registry -->
### Registry checks and catalogue maintenance (shared contract)

**Endpoint.** `https://registry.ollama.ai/v2/library/<name>/manifests/<tag>`, with header `Accept: application/vnd.docker.distribution.manifest.v2+json`.
- 200 means live and 404 means dead; no auth is needed.
- Any other status, a timeout or a network error means **unknown**.

**Fail-soft, always.**
- An unknown never changes the catalogue.
- Every call has a timeout of 8–15 s.
- Reachability is checked once up front by probing `llama3.3:70b`. **Any 200 or 404 counts as reachable**, so the check survives that tag being retired. If the registry is unreachable, the mode reports that and exits 0 with nothing written.
- CI depends on this.

**`--check-models`.**
- Probes every tag and prints a LIVE/DEAD/???? line for each, then a summary.
- **Only if at least one VERIFIED value changes** (200 sets `yes`, 404 sets `no`), it takes a timestamped backup (`models.catalog.backup-YYYYMMDD-HHMMSS`) and rewrites the file.
- Otherwise, if any tag is dead, it points at `--refresh-catalog`.

**`--refresh-catalog`.** Writes `models.catalog.proposed` beside the live file and never touches the live file.
- Walk the live file **in order**. Comments and blank lines pass through untouched, so headings keep their rows.
- A live row is rewritten with `VERIFIED=yes`. MIN_RAM, ARCH, ROLE and NOTES are preserved verbatim; they are human judgment.
- A dead row is commented out **in place**: `# DEAD (404 at registry, review/remove): <row with VERIFIED=no>`.
- An unknown row passes through unchanged.
- **Candidates come from the tags each family actually publishes.** The registry has no tag-list endpoint (`/v2/library/<name>/tags/list` returns 404; checked on deepthought, 2026-11-28, LLM-017), so the source is the family's tags page, `https://ollama.com/library/<family>/tags` (timeout 15 s). Collect every `href="/library/<family>:<tag>"` on it.
  - The page is HTML, so it is fail-soft. For a catalogue family whose page can't be fetched or lists no tag at all, fall back to probing `<family>:<size>` and `<family>:<size>-instruct` for the sizes 1.5b 3b 4b 7b 8b 9b 11b 12b 14b 22b 27b 30b 32b 34b 70b 72b. A page that loads but whose tags are all removed by the filter below (only `latest`, say) simply has nothing new: no fallback.
  - Print one progress line per family: `  [<i>/<n>] <family>: <k> new candidate(s)`. After a fallback the line continues `. Tags page unavailable for <family>; probed common sizes instead.`; a discovered family whose page can't be read prints `  [<i>/<n>] <family>: tags page unavailable`.
- **One candidate per model, not one per build.** From a page's tags:
  1. Drop `latest`.
  2. Drop every **hosted** tag: one with a `-`-separated token `cloud` (`cloud`, `27b-cloud`, `1017-cloud`). It runs on ollama.com, not on this machine, and its 0.1 GB manifest "fits" any machine (deepthought, 2026-12-14).
  3. Drop every tag with a **build token**. Split the tag on `-`; a build token matches, case-insensitively, `q[0-9].*`, `iq[0-9].*`, `int[0-9].*`, `f16`, `f32`, `fp8`, `fp16`, `fp32`, `bf16`, `nvfp4`, `mxfp8`, `qat`, `mlx.*`, `mtp.*` or `dflash.*`. So `27b-coding-mtp-q4_K_M`, `35b-a3b-mlx-bf16`, `125b-mlx`, `35b-a3b-int8`, `26b-a5b-iq4_NL`, `40b-a2b-qat-int4` and `12b-it-qat` are dropped, and `35b-a3b-coding` is kept. Before macOS 3.10.0 and Ubuntu and Windows 1.4.0, `int*`, `iq*`, `f16`/`f32`/`fp8`/`fp32` and `qat` were not build tokens, so `qwen3.5:35b-a3b-int8` (37.8 GB) became a live row and outranked `qwen3.6:35b-a3b` (23 GB) on size alone (deepthought, 2026-12-14).
  4. If nothing survives step 3, keep instead the tags whose only build token is a final `q4_K_M` (`qwen3.8-flash-next` publishes only builds such as `125b-a6b-q4_K_M`, 2026-11-28).
  5. Probe each survivor's manifest, longest tag first; only a 200 counts. Skip a tag already in the catalogue or already suggested, and skip a tag whose manifest ID (the first 12 hex characters of the SHA-256 of the manifest served for the Docker media type only) equals that of a catalogue tag or `# REVIEW:` suggestion of the same family, or of a candidate already kept: it is an alias (`qwen3.6:35b` serves the same model as `qwen3.6:35b-a3b`). Longest-first keeps the more explicit name. Pending suggestions must seed the IDs, or the alias of a suggestion still waiting for review is suggested on the next refresh (independent review, 2026-11-28).
  6. Skip a tag that is **another build** of a model already present. Its **model key** is the part after the colon, split on `-`, with build tokens and the tokens `it` and `instruct` removed (case-insensitive), the rest joined by `-`. A candidate is skipped when its model key equals that of a **different** tag that is a catalogue tag or `# REVIEW:` suggestion of the same family, or a candidate already kept: `gemma4:26b-a4b` beside the catalogue's `gemma4:26b-a4b-it-qat`, `qwen3.6:27b` beside a suggested `qwen3.6:27b-instruct`. Different manifests are not enough to make two builds two models. When several seeded tags share a key, the first in catalogue order (catalogue rows, then pending suggestions, then kept candidates) holds it, so two pending builds of one model can't block each other. Every pending suggestion seeds the keys, including those re-vetted under `--accept-new` (only the alias IDs leave those out), so a pending `27b` is accepted and a longer `27b-instruct` on the same page is skipped, not the reverse (independent review, 2026-12-14).
  - Families are always read from the live catalogue file: a family whose rows were all rejected or are dead is still scanned, so its models can come back (independent review, 2026-12-14). Tags, alias IDs and model keys come from the re-vetted proposal.
  - A `# REVIEW:` line is matched by its trimmed tag everywhere (suggested-before checks, `--adopt`, the report), as the catalogue allows padded fields.
- **`--discover`** also reads `https://ollama.com/library?sort=newest` (timeout 15 s) and takes the first `DISCOVER_NEWEST=60` distinct family names (`$Script:DiscoverNewest` on Windows) not already in the catalogue. Each is handled exactly like a catalogue family, except that a family whose tags page fails yields nothing (no size fallback: it would cost about 30 probes per family). A family does **not** need a `:latest` tag; requiring one hid `qwen3.8-flash-next` (LLM-016). The scrape is fragile HTML, so it is wholly optional and fail-soft: if the index can't be fetched, say "Could not fetch the library index; skipping discovery." and carry on.
- **Every field of a candidate is filled in by the program** (Chris, 2026-11-28: suggestions must not need hand-editing):
  - **SIZE** is the sum of the `size` fields of the manifest's config and layers, in GB (10^9 bytes), rounded **up** to one decimal place (22,621,314,381 bytes → `22.7`). If it can't be read, `REVIEW`.
  - **MIN_RAM** is the smallest machine class in `4 8 16 24 32 48 64 96 128 192 256 512` (GB) with SIZE ≤ 72% of the class (`MIN_RAM_FIT_PCT=72`; `$Script:MinRamFitPct` on Windows). This reproduces every built-in row (2.2→4, 3.4→8, 6.6 and 7.6→16, 15 and 16→24, 18 and 23→32), and CI checks that it still does. Above 512 GB, or with SIZE `REVIEW`, it is `REVIEW`.
  - **ARCH** is `moe` when a `-`-separated token of the tag matches `a<digits>b` (`35b-a3b`, `26b-a4b-it-qat`) or when the `arch` shown on the tag's page, `https://ollama.com/library/<family>:<tag>`, contains `moe` (`qwen35moe`). Otherwise `dense`. The page's `arch` names some MoE models without "moe" (`gemma4`, `gpt-oss`, `qwen4exp`, checked 2026-11-28), so such a model counts as dense: the stricter choice, since the dense speed gate then applies. The page is read only when the tag has no `a<digits>b` token. Parse the `arch` value as the text of the span that follows `<span class="hidden sm:block">arch</span>`, allowing whitespace and line breaks between and inside the spans, and trim it: a line break must never reach NOTES (independent review, 2026-11-28).
  - **ROLE** comes from the family page, `https://ollama.com/library/<family>`, whose capability badges are spans with class `bg-indigo-50` reading `vision`, `tools`, `thinking`, `audio` or `embedding` (checked 2026-11-28):
    - a family with the `embedding` capability yields **no** candidates;
    - a **coding model** gets one row, role `coding`. It is one whose family or tag contains `coder`, `coding` or `devstral`, or has a token (splitting on `-`, `:` and `.`) that begins with `code`: `qwen3-coder`, `starcoder2`, `codestral`, `codellama`, `north-mini-code-1.0`, `qwen3.6:27b-coding`. Before macOS 3.10.0 and Ubuntu and Windows 1.4.0 only `coder`, `codestral` and `devstral` counted, so `qwen3.6:27b-coding` became daily, vision and reasoning rows (deepthought, 2026-12-14);
    - any other gets a `daily` row, plus a `vision` row when the family lists `vision` and a `reasoning` row when it lists `thinking`, in that order;
    - if the family page can't be read, the candidate gets a `daily` row only and NOTES say `capabilities unknown`; with `--accept-new` such a family's candidates stay comments, because their roles may be incomplete.
  - **NOTES** is `Auto-added <YYYY-MM-DD> by --refresh-catalog (arch <page arch, trimmed, or "from tag" or "unknown">; <capabilities, comma-separated, or "no capabilities listed" when the page lists none, or "capabilities unknown" when it can't be read>). Edit freely.`
  - VERIFIED is `yes`.
- One row per role, so one candidate can give up to three lines.
- **Without `--accept-new`**, each row is appended **only as a comment**: `# REVIEW: <MIN_RAM>|<tag>|<SIZE>|<ARCH>|<ROLE>|yes|<NOTES>`.
  - The first one is preceded by `# --- Suggested by --refresh-catalog: run --adopt <tag>, or delete '# REVIEW: ' to adopt a row ---`. No second `# --- Suggested by --refresh-catalog` header is ever added (an older header, of any wording, counts).
  - A tag already present in a `# REVIEW: <anything>|<tag>|` line (the old all-REVIEW form included) is not suggested again.
- **With `--accept-new`** (refresh modes only; `-AcceptNew` on Windows), candidates from the catalogue's **own families** become **live rows**, appended under `# --- Added by --accept-new on <YYYY-MM-DD>: generated rows, edit freely ---`. Candidates found by `--discover` are still only `# REVIEW:` comments: an unfamiliar family must not become a pick unseen.
  - Pending `# REVIEW:` tags of the catalogue's own families are vetted again (not skipped as "already suggested"), and when one is accepted every `# REVIEW:` line for its tag is removed. A pending tag that is not accepted (gone from the page, no longer live, SIZE or MIN_RAM `REVIEW`) keeps its existing comment and gets **no** new one, so comments never pile up.
  - Pending tags of the family that are not on this run's candidate list still seed the alias IDs, so the alias of a pending tag that has dropped off the page is not accepted beside it.
  - A candidate whose SIZE or MIN_RAM is `REVIEW` is never made live; it stays a `# REVIEW:` comment.
  - Picks stay "the largest that fits", so an accepted model can become a pick. That is the point of the switch, and why `--refresh-catalog-apply` still shows the diff and asks once, defaulting to no.
- **Generated rows are re-vetted on every refresh** (with or without `--accept-new`). A live row whose NOTES still read as generated — they begin `Auto-added ` and end `Edit freely.` — is the program's, not a person's, so the current candidate rules apply to it again. It needs no network. Walking the file in order, such a row is commented out in place as `# REJECTED (<reason>): <row as read>` when:
  - its tag is hosted: reason `hosted on ollama.com, not local`;
  - its tag has a build token, other than a lone final `q4_K_M` (the form step 4 keeps for a family that publishes only builds): reason `a build, not a separate model`;
  - its model key equals that of a kept live row of the same family with a different tag — any row a person wrote (wherever it is in the file), or a generated row earlier in the file that was not rejected: reason `another build of <that tag>`;
  - it is a coding model and its ROLE is not `coding`, or it is not a coding model and its ROLE is `coding`: reason `role <ROLE> does not fit this model`.

  A rejected row is not probed. A row whose NOTES a person has changed is never re-vetted: it is human judgment. A tag with no row left live counts as **absent** for this run's candidates, so a model the rules still allow comes back correctly in the same run (`qwen3.6:27b-coding` returns as one `coding` row: live with `--accept-new`, else a `# REVIEW:` comment). Before macOS 3.10.0 and Ubuntu and Windows 1.4.0 nothing re-checked generated rows, so the 3.9.0 rules' mistakes stayed live (deepthought, 2026-12-14).
- **Pending suggestions are re-vetted the same way.** A `# REVIEW:` line is dropped from the proposal when its tag is hosted, has a build token (the same lone-`q4_K_M` exception), already has a live row (so a tag half-adopted by hand is not counted forever), or has the model key of a live row of its family with a different tag, or when its ROLE is not `REVIEW` and does not fit the coding rule. A tag whose lines are all dropped counts as absent, so it is suggested again, correctly, if the rules still allow it. These lines are generated comments, so nothing a person wrote is lost.
- The proposal's summary line reads `Summary: <live> live, <dead> dead, <s> new suggestion(s) added as "# REVIEW:" comments, <a> new live row(s), <r> generated row(s) rejected, <p> suggestion line(s) dropped.`
- The proposal leaves `Last-Updated` alone.
- Field trimming must not mangle apostrophes. In bash that means parameter expansion, never `xargs`.

**`--refresh-catalog-apply`.**
- Builds a proposal **in this run**. A leftover `.proposed` file from an earlier run is never applied, notably when the registry is now unreachable.
- **When the proposal is identical to the live file** (compared line by line with carriage returns removed, so a missing final newline or CRLF line endings don't count as a change), it prints `No changes: the proposal matches your catalogue.` and asks `Mark the catalogue as reviewed today (sets Last-Updated)?`, defaulting to no. On yes it backs up and sets `Last-Updated` to today, nothing else. Either way it deletes the proposal. Before macOS 3.10.0 and Ubuntu and Windows 1.4.0 it showed an empty diff, asked to replace the file with itself, and stamped the date as if rows had been reviewed (deepthought, 2026-12-14).
- **Setting `Last-Updated`** (here, on any confirmed apply, and on `--adopt` and `--adopt-fitting`) replaces the `# Last-Updated:` line, or adds `# Last-Updated: <today>` as the first line when the file has none, so the success message is always true.
- Otherwise it shows the diff and asks, defaulting to no.
- On yes: backs up, replaces the live file, sets `Last-Updated` to today, and deletes the proposal.

**`--adopt <tag>`** (`-Adopt <tag>` on Windows) makes pending suggestions live, by name. It is how a `--discover` find becomes a pick: a person names it, so no unfamiliar family becomes a pick unseen.
- It is a mode of its own. It takes one or more tags, by repeating the option or separating tags with commas (on Windows, a string array). `--discover` and `--accept-new` do not apply to it. A value that leaves no tag (`,`, a blank) stops with `--adopt needs a tag` and exit 1.
- On Windows, it checks that it can write the catalogue (Administrator) before showing the diff or asking.
- Every `# REVIEW:` line of each named tag is taken. A tag is refused, with its reason, when:
  - it has no `# REVIEW:` line: `not a pending suggestion`;
  - it already has a live row: `already in the catalogue`;
  - any of its lines has MIN_RAM, SIZE, ARCH or ROLE `REVIEW`: `has unfilled fields; run --refresh-catalog first, or edit the row by hand`;
  - it is hosted, or has a build token (the same lone-`q4_K_M` exception): the re-vetting reason.

  If any tag is refused, it prints every refusal, changes nothing, and exits 1, so a typo can't half-apply a list.
- It needs no network: the suggestion was vetted when it was made, and `--check-models` or a refresh re-checks it later.
- The new catalogue removes the tags' `# REVIEW:` lines and appends their rows as live rows, unchanged and in the order they appeared, under `# --- Adopted by --adopt on <YYYY-MM-DD> ---`. NOTES stay as generated, so later refreshes re-vet these rows like any other generated row.
- It shows the diff and asks `Adopt <n> model(s) into the live catalogue?`, defaulting to no. On yes it backs up, replaces the live file, sets `Last-Updated` to today (a person chose these rows), and prints the **pick changes** (below). On no nothing changes and it exits 0.

**`--adopt-fitting`** (`-AdoptFitting` on Windows) adopts, in one step, every pending suggestion that could be picked on this machine (Chris, 2026-12-14: "is there a way to adopt all at once?"). It is a mode of its own and takes no value. The adopt modes refuse to be combined with any other mode (`--help` and `--version` included), or with each other, stopping with `Choose one mode` and exit 1 before anything else runs, on every platform; an option's value (`--model --status`) is not a mode (the bash scripts otherwise let the last mode win, which here would silently drop a list of named tags).
- It detects the machine as `--recommend` does, then takes every tag in the report's "Would fit" list, which by construction holds only tags `--adopt` would accept.
- When no tag qualifies it prints `No pending suggestion fits this machine; nothing to adopt.` and exits 0, changing nothing.
- Otherwise it prints `These <n> model(s) fit this machine:` and one line per tag, `  <tag> (<size> GB, <arch>, <roles>)`, then writes the catalogue exactly as `--adopt` with those tags would (same header, `# --- Adopted by --adopt-fitting on <YYYY-MM-DD> ---`), shows the diff, asks the same question, and on yes prints the pick changes.
- Adopting by size alone can put an unfamiliar model in place of a curated pick, because each role picks the largest that fits; the pick changes are printed so that is never silent.

**Pick changes.** After a confirmed `--adopt` or `--adopt-fitting`, the script computes each role's pick before and after the change, on this machine, and prints:

```
Picks on this machine:
  daily:     qwen3.6:35b-a3b -> qwen4:35b-a3b
  reasoning: qwen3.8:27b (unchanged)
  ...
Run <script> --sync-models to pull the new picks.
```

Roles are listed in the usual order; a role with no pick shows `(none)`, so `(none) -> <tag>` and `<tag> -> (none)` are possible. The last line is printed only when at least one pick changed; otherwise it prints `No pick changed.`

**Pending suggestions.** `--recommend` (after its picks) and `--sync-models` (after its picks in step 3, or after its "Nothing in the catalogue fits" warning) count the `# REVIEW:` lines in the live catalogue. When there are any, they print:

```
<n> suggested model(s) in the catalogue await review (# REVIEW: lines). They are never picked until reviewed.
  Would fit this machine: <tag> (<size> GB), <tag> (<size> GB)
  To adopt one: run <script> --adopt <tag>, or delete the leading "# REVIEW: " from its rows in <catalogue path>.
  To adopt every one that would fit: run <script> --adopt-fitting.
  <k> of them are from families already in your catalogue: <script> --refresh-catalog-apply --accept-new adopts those.
```

When none of them fits, the lines after the count are replaced by:

```
<n> suggested model(s) in the catalogue await review (# REVIEW: lines). They are never picked until reviewed.
  None of them fits this machine: <reasons>.
  Nothing to do: they stay in the catalogue as comments.
```

- `<n>` counts distinct tags, not lines (one tag can have a line per role).
- "Would fit" lists distinct tags, in catalogue order, with a line whose SIZE and MIN_RAM are numeric, whose ARCH is `moe` or `dense` and ROLE is not `REVIEW` (the fields `--adopt` needs), whose SIZE is within the budget and MIN_RAM at most the system RAM, and, when the ARCH is `dense` and the platform has a dense cap, whose SIZE is within that cap. Those are the gates a pick must pass, so a tag listed there could be picked once adopted. Any tag `--adopt` would refuse is left out too (hosted, a build, already live, or with any unfilled line), so "Would fit" and `--adopt-fitting` always name the same tags (independent review, 2026-12-14). Fields are compared case-sensitively, as written in the catalogue. The line is omitted when none fits.
- The `--adopt-fitting` line is printed only when the "Would fit" line is.
- **When none fits**, the `--adopt <tag>`, `--adopt-fitting` and `<k>` lines are left out, because following any of them would add rows that are never picked here. Before macOS 3.11.1 and Ubuntu and Windows 1.5.1 the report still offered `--adopt`, and the `--adopt-fitting` that followed found nothing (deepthought, 2026-12-14). `<reasons>` gives each pending tag one reason, the first of these that applies, counted and joined by `, ` in this order:
  1. `can't be adopted`: hosted, a build, or already live (the refusals of `--adopt` other than unfilled);
  2. `is not filled in` / `are not filled in`: any of its lines has an unfilled field, as for "Would fit";
  3. `needs more memory` / `need more memory`: its first line's MIN_RAM is above the system RAM;
  4. `is over the model budget` / `are over the model budget`: its first line's SIZE is above the budget;
  5. `is dense and over the dense cap` / `are dense and over the dense cap`: its first line is dense and its SIZE is above the dense cap.

  The singular form follows a count of 1: `None of them fits this machine: 2 need more memory, 1 is dense and over the dense cap.` A tag that passes all five (none can, while "Would fit" is empty) counts as `can't be adopted`. "First line" means in catalogue order.
- `<k>` counts the distinct pending tags whose family has a live row. That line is printed only when `<k>` is above 0. Before macOS 3.10.0 and Ubuntu and Windows 1.4.0 the report offered `--accept-new` for every suggestion, though by design it never adopts a `--discover` find, so following it changed nothing (deepthought, 2026-12-14).
- `<script>` is the script's name as invoked (`$SCRIPT_NAME`; on Windows `.\llmstack-windows.ps1`, with `-Adopt <tag>`, `-AdoptFitting` and `-RefreshCatalogApply -AcceptNew`).
- Nothing is printed when there are no `# REVIEW:` lines. This is the only place these suggestions surface; before it, a confirmed apply added them and nothing said so (deepthought, 2026-11-28, LLM-016).

**`--update`** runs `--check-models` after updating.
<!-- /SHARED:registry -->

## 9. Hardware detection and sizing (Ubuntu)

**GPUs** come from `/sys/class/drm/card*/device/{vendor,class}`. Skip connector entries (names containing `-`) and keep class `0x03*`.

| Vendor | Source | Kind | Runtime |
|---|---|---|---|
| `0x10de` NVIDIA | `nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits` when it works (exact MiB); otherwise a sysfs row | discrete | `ok` / `no-driver` |
| `0x1002` AMD | `mem_info_vram_total` (bytes) | discrete if ≥ 2048 MiB, else integrated (APU) | `rocm` if `/dev/kfd`, `vulkan` if a `radeon_icd*.json` exists, else `none` |
| `0x8086` Intel | none | `unsized` | `vulkan` |

Names come from `lspci -s <slot>` when available, else "NVIDIA GPU", "AMD GPU" or "Intel GPU". With a working NVIDIA driver, the sysfs NVIDIA rows are skipped so each card is listed once.

**Sizing pool:** the largest single *discrete* GPU with a usable runtime (`nvidia:ok`, `amd:rocm`, `amd:vulkan`). Ollama keeps a model on one GPU when it fits.

- **With a usable GPU:**
  - The budget is 75% of that GPU's VRAM, to one decimal.
  - There is no dense cap: anything that fits in VRAM is fast.
- **Without one** (CPU-only, integrated only, or NVIDIA without a driver):
  - The budget is 70% of RAM.
  - RAM is `MemTotal`, rounded to the nearest GiB, with 8 as the fallback.
  - Bandwidth = DIMM MT/s × 8 × 2 channels ÷ 1000. MT/s is the highest `MEMORY_DEVICE_*_CONFIGURED_SPEED_MTS`, else `*_SPEED_MTS`, from `udevadm info -e` (no root needed), else 3200 assumed.
  - Dense cap = bandwidth × 0.65 ÷ 8.
- **Free disk:** `df -BG /usr/share`.

The report lists:
- OS (with an "unsupported" note when it is), CPU, threads, RAM and free disk;
- each GPU as `name [kind, size] runtime-text`;
- the sizing line;
- bandwidth and dense cap, or "No dense-speed cap";
- notes for no-driver NVIDIA, driverless AMD and Intel.

Spilling past VRAM is never recommended.

<!-- SHARED:catalogue -->
### Model catalogue (shared contract, generation 3.4.0)

**Format.** One plain-text file. Pipe-delimited and hand-editable:
- `#` starts a comment.
- Blank lines are ignored.
- CRLF line endings are accepted on read.
- Files are written with LF.

Each data row is:

```
MIN_RAM_GB|TAG|SIZE_GB|ARCH|ROLE|VERIFIED|NOTES
```

| Column | Meaning |
|---|---|
| `MIN_RAM_GB` | Minimum **system** RAM (machine class). Compared with system RAM even when a GPU sizes the picks. |
| `TAG` | Exact Ollama tag, `name:tag`. Never invent one. |
| `SIZE_GB` | Download size of that exact tag. May be a decimal (`7.6`). |
| `ARCH` | `dense` or `moe`. |
| `ROLE` | `daily`, `reasoning`, `coding`, `vision` or `light`. |
| `VERIFIED` | `yes` only if the tag was confirmed in the Ollama registry; otherwise `no`. |
| `NOTES` | Free text, worded per platform. Never parsed. |

**Number handling.**
- Never feed a catalogue value to integer arithmetic.
- Compare sizes as decimals, culture-invariant: awk in bash, `[double]::Parse` with `InvariantCulture` in PowerShell.
- A row whose `MIN_RAM_GB` or `SIZE_GB` is not numeric (for example still `REVIEW`) is never picked.

**Header lines.**
- **`# Last-Updated: YYYY-MM-DD`** records when a *person* last reviewed the file.
  - Graded: under 90 days is recent; 90 to 180 is worth a look; over 180 is very likely stale.
  - `--recommend` and `--update` report the grade.
  - No tooling changes this line, except a confirmed `--refresh-catalog-apply`, which sets it to today.
- **`# Catalogue-Generation: X.Y.Z`** records which built-in catalogue the file descends from.
  - It is the MacOS-Local-LLM-Stack version in which the built-in rows last changed. That is currently **3.4.0**.
  - It is shared by all three repositories and bumped in all three together, only when the rows change.
  - A missing or older marker means "predates the built-in catalogue". `--recommend` notes it, and `--sync-models` offers a backed-up replacement.
  - Lineage is never judged from `Last-Updated`.

**Lifecycle.**
- The script writes the built-in catalogue on first use if none exists.
- It never overwrites an existing catalogue silently.
- What a read-only mode does when it cannot write differs per platform; each spec says which:
  - macOS: the catalogue is in the user's home, so it can always write.
  - Ubuntu: uses a temporary copy, deleted on exit.
  - Windows: uses the built-in text in memory.

**Selection.** Within each role, the **largest** entry that passes all three gates wins:
1. `SIZE_GB` ≤ the budget.
2. System RAM ≥ `MIN_RAM_GB`.
3. Dense entries only, and only when the platform defines a dense cap:
   - `SIZE_GB` ≤ dense cap.
   - Dense cap (GB) = bandwidth (GB/s) × 0.65 ÷ 8 tok/s.
   - Named constants: `DENSE_EFFICIENCY_PCT=65` (a percentage, divided by 100) and `DENSE_MIN_TPS=8`; on Windows, `$Script:DenseEfficiencyPct` and `$Script:DenseMinTps`.
   - MoE entries are exempt: only their active experts are read per token.

The bandwidth gate is the only MoE preference. Do not hard-prefer MoE: a dense model that passes may be better than any MoE that fits. Within a role, size tracks quality, so never list several quantizations of one model. Roles are shown in this order: daily, reasoning, coding, vision, light. The install pulls the daily pick, or the light pick when no daily pick fits.

**Built-in rows, generation 3.4.0.** These columns are identical on every platform; only NOTES differ.

| MIN_RAM_GB | TAG | SIZE_GB | ARCH | ROLE | VERIFIED |
|---|---|---|---|---|---|
| 4 | granite4.2:3b | 2.2 | dense | light | yes |
| 8 | qwen3.5:4b | 3.4 | dense | daily | yes |
| 16 | gemma4:12b | 7.6 | dense | daily | yes |
| 24 | gemma4:26b-a4b-it-qat | 16 | moe | daily | yes |
| 32 | qwen3.6:35b-a3b | 23 | moe | daily | yes |
| 8 | qwen3.5:4b | 3.4 | dense | reasoning | yes |
| 16 | gemma4:12b | 7.6 | dense | reasoning | yes |
| 24 | gemma4:26b-a4b-it-qat | 16 | moe | reasoning | yes |
| 32 | qwen3.8:27b | 18 | dense | reasoning | yes |
| 8 | qwen3.5:4b | 3.4 | dense | coding | yes |
| 16 | qwen3.5:9b | 6.6 | dense | coding | yes |
| 24 | devstral-small-2:24b | 15 | dense | coding | yes |
| 32 | qwen3.6:35b-a3b-coding | 23 | moe | coding | yes |
| 8 | qwen3.5:4b | 3.4 | dense | vision | yes |
| 16 | gemma4:12b | 7.6 | dense | vision | yes |
| 24 | gemma4:26b-a4b-it-qat | 16 | moe | vision | yes |
| 32 | qwen3.6:35b-a3b | 23 | moe | vision | yes |

The file groups these under comment headings: `# --- Light ...`, `# --- Daily drivers ...`, `# --- Reasoning ...`, `# --- Coding ...` and `# --- Vision ...`. Above them is a header that explains the format, the two header lines, the three gates, why architecture matters, and the VERIFIED column. All tags were verified live against the registry on 2026-09-30 and are re-checked by CI on every push.
<!-- /SHARED:catalogue -->

**Ubuntu and Windows NOTES column.** These are the exact row texts, in file order; Windows uses the same.

```
4|granite4.2:3b|2.2|dense|light|yes|IBM Granite 4.2 3B. Tiny and fast, with a thinking mode. The floor: fits machines under 8 GB, such as small VMs.
8|qwen3.5:4b|3.4|dense|daily|yes|Qwen 3.5 4B. Strongest general model under 5 GB. Text and image input.
16|gemma4:12b|7.6|dense|daily|yes|Google Gemma 4 12B. Strong all-rounder for 16 GB machines. Multimodal.
24|gemma4:26b-a4b-it-qat|16|moe|daily|yes|Gemma 4 26B MoE, about 4B active, QAT build. The strong MoE that fits a 24 GB budget.
32|qwen3.6:35b-a3b|23|moe|daily|yes|Qwen 3.6 35B MoE, 3B active. Fast even on a CPU. Multimodal. Needs 32 GB of RAM or more.
8|qwen3.5:4b|3.4|dense|reasoning|yes|Qwen 3.5 4B with its thinking mode.
16|gemma4:12b|7.6|dense|reasoning|yes|Gemma 4 12B. Strong maths and reasoning for its size.
24|gemma4:26b-a4b-it-qat|16|moe|reasoning|yes|Gemma 4 26B MoE. Reasoning on machines too slow for a dense 27B.
32|qwen3.8:27b|18|dense|reasoning|yes|Qwen 3.8 27B. Top small open model on independent indexes. Dense: fits a 24 GB GPU; on a CPU only fast memory clears the speed gate. Uses many tokens.
8|qwen3.5:4b|3.4|dense|coding|yes|Qwen 3.5 4B. Best coding option under 5 GB.
16|qwen3.5:9b|6.6|dense|coding|yes|Qwen 3.5 9B. Stronger agentic coding than Gemma 4 12B.
24|devstral-small-2:24b|15|dense|coding|yes|Mistral Devstral Small 2 24B. Strong agentic coding. Dense: best on a 24 GB GPU.
32|qwen3.6:35b-a3b-coding|23|moe|coding|yes|Qwen 3.6 35B MoE with its coding sampling preset. Same weights as the daily tag.
8|qwen3.5:4b|3.4|dense|vision|yes|Qwen 3.5 4B. Image input on the smallest machines.
16|gemma4:12b|7.6|dense|vision|yes|Gemma 4 12B. Image input.
24|gemma4:26b-a4b-it-qat|16|moe|vision|yes|Gemma 4 26B MoE. Image input.
32|qwen3.6:35b-a3b|23|moe|vision|yes|Qwen 3.6 35B MoE. Leads Gemma 4 26B on vision evals.
```

**Pinned picks.** The tests check these exact numbers.

| Fake machine | Expected |
|---|---|
| CPU, 16 GB, DDR5-5600 | ~90 GB/s, cap 7.3, budget 11.2; daily `qwen3.5:4b`, coding `qwen3.5:9b`, no `gemma4:12b` |
| CPU, 64 GB, DIMM speed unreadable | 3200 assumed, ~51 GB/s, cap 4.1; daily `qwen3.6:35b-a3b`, reasoning `gemma4:26b-a4b-it-qat`, coding `qwen3.6:35b-a3b-coding`, no `qwen3.8:27b` |
| 7 GB VM | light `granite4.2:3b` only |
| NVIDIA RTX 4090 (24564 MiB), 64 GB | budget 18.0; daily `gemma4:26b-a4b-it-qat`, reasoning `qwen3.8:27b`, coding `devstral-small-2:24b` |
| AMD 16 GB (16368 MiB) + ROCm, 32 GB | budget 12.0; daily `gemma4:12b`, coding `qwen3.5:9b` |
| NVIDIA 12 GB + AMD 24 GB | the AMD card sizes |

## 10. Platform failure modes to pre-empt

1. Generate the secret with `openssl rand -hex 32`, persist it at 0600, and reuse it.
2. Pin `DATA_DIR` explicitly for both runtimes; the pip default is inside site-packages.
3. Bind-mount sources must exist as files before the first `up`, or Docker creates directories.
4. SearXNG listens on 8080 inside the container.
5. Conflicting packages are removed only on a yes. Reuse an existing Docker apt source.
6. No `docker` group membership.
7. `WantedBy=multi-user.target`, not `default.target`.
8. Every `curl` has `--max-time`.
9. **Lookups never abort under `pipefail` when nothing matches.** End them with `|| true`.
10. Catalogue sizes may be decimal: compare in awk.
11. **ShellCheck versions differ.** Lint must pass on 0.9.0, which is the runner's apt version, as well as 0.10 and 0.11. 0.9 flags `A && B || C` (SC2015) where 0.11 doesn't, so write those as `if` statements.

## 11. Script quality

- `set -euo pipefail` and idempotent.
- Colour only on a terminal.
- `--max-time` everywhere.
- Comment *why*.
- Keep the macOS script's function names and structure where the platforms agree (`best_for_role`, `field`, `_trim`, `registry_probe`, `build_catalog_proposal`, `sync_models`, `STATUS_BODY`), so fixes carry across.
- Build tip: the blocks shared with macOS (catalogue lookups, registry and refresh, sync) can be extracted mechanically from the macOS script. Then swap writes into `/etc/llmstack` for `as_root`/`put_file`, and make the catalogue writer take a destination path.

## 12. Documentation

The README covers:
- what it installs, requirements and the Quick start;
- a **verification table** saying exactly what CI proves and what it does not;
- modes, options and the runtime choice;
- sizing and GPUs, the catalogue, sync and benchmark;
- remote SearXNG, commands, update, uninstall, file layout;
- ports and ufw, security, troubleshooting, FAQ (including why not `install.sh`), design notes, development and changelog.

## 13. Working style

<!-- SHARED:working-style -->
### Working style (shared)

- State assumptions and design decisions before writing code. Name the options, weigh the trade-offs and justify the choice.
- Push back on risk or unneeded complexity instead of complying silently.
- Verify current facts (package names, image tags, model tags, endpoints, versions) instead of relying on recall. Say which ones were verified and which were not. **Never invent model tags.**
- Say plainly what is and is not verified, in the README too. A path tested only against stubs is not verified on real hardware.
- Deliver complete files, never diffs.
- Lint and test before delivering.
- Comment *why*, not *what*, especially at each workaround.
- Every network call has a timeout. Readiness polls real endpoints instead of sleeping.
- Every prompt defaults to no. Deleting Open WebUI data (accounts and chats) takes two confirmations; every other removal takes one. `--yes` (or `-Yes`) answers only the install's own go-ahead, never a removal, an uninstall, a driver install or a third-party licence.
- Idempotent: re-running is safe and never overwrites user data or the secret key.
<!-- /SHARED:working-style -->

## 14. CI (`.github/workflows/ci.yml`)

**Lint** (`ubuntu-24.04`):
- `bash -n` on the script and the tests.
- `shellcheck -x` on both.
- Shebang check.
- The header version equals `SCRIPT_VERSION`.
- actionlint 1.7.7, downloaded by its script.

**Unit** (`ubuntu-24.04`):
- `bash tests/unit.sh` (see `40-ci-and-testing.md` for the harness).
  - Sync resuming uses the same cases as macOS (`FAKE_PULL_SCRIPT`, `LLMSTACK_RESUME_PAUSE=0`), with the stub writing into `LLMSTACK_BLOBS_DIR`. When not run as root, a store with mode 000 and a sudo that refuses gives "can't be read here". No blobs folder at all gives ten pulls; progress that turns unknown at attempt 11 stops at once, "after 11 attempts".
  - Refresh uses the same cases as macOS 3.9.0 (filled fields, the MIN_RAM rule against the built-in rows, `--accept-new`) and 3.8.0 (tags page, build-tag filter, aliases, SIZE and ARCH, size-probe fallback, `--discover` without `:latest`, aliases of pending suggestions on a second refresh, a latest-only page, the pending-suggestions report in `--recommend` and `--sync-models`), and 3.10.0 (re-vetting, the wider build filter, hosted tags, model keys, the coding rule, `--adopt`, the empty-diff apply and the report's dense cap and hint), and 3.11.0 (`--adopt-fitting` and the pick changes).
- Real read-only `--recommend` on the runner.
- A live tag guard: a 404 fails, anything else warns.
- A `continue-on-error` step that diffs the rows against the latest macOS release (`MACOS_SCRIPT`), warning on drift.

**Unit 26.04:** the same `tests/unit.sh` in `container: ubuntu:26.04`, as root.

**End to end:**
- Matrix: `ubuntu-24.04` docker, `ubuntu-24.04` venv, `ubuntu-24.04-arm` docker.
- `MODEL=smollm2:135m`.
- The venv job first purges the runner's Docker packages (`moby-*`, `docker*`, `containerd*`) so the apt install path is exercised.

Steps:
1. Install with `--yes --webui-runtime $RUNTIME --model $MODEL --nvidia-driver skip`.
2. Services are enabled and active. The model is listed. Open WebUI answers. SearXNG JSON works.
3. 11434 and 8888 are bound to 127.0.0.1 only.
4. Venv only: the service runs as `open-webui` (`ps -o user:20=`) and `docker-ce` is installed.
5. The secret file is mode 600.
6. `llmstatus` shows three UPs.
7. The env check reads the running process's environment: `/proc/<MainPID>/environ` for venv, `docker inspect` for docker. `systemctl show` shell-quotes values containing `<` and `>`.
8. A re-run keeps the secret.
9. Restart `ollama`, `llmstack-openwebui` and `docker`, and everything comes back.
10. `--benchmark` prints a row.
11. `yes n | --sync-models` finishes and the model is kept.
12. `--update` (amd64 docker only) leaves a backup.
12a. Venv job only, **switch to docker:** `printf 'y\n' | ./llmstack-ubuntu.sh --yes --webui-runtime docker --model $MODEL --nvidia-driver skip`. The step sets `pipefail`, so the installer's exit status survives the `tee`. The output contains the deletion question. Then `/etc/systemd/system/llmstack-openwebui.service`, `/opt/llmstack/openwebui-venv`, `/opt/llmstack/python` and `/opt/llmstack/.uv-cache` are gone, `systemctl cat llmstack-openwebui` fails, the `llmstack-open-webui` container runs, and Open WebUI answers on 8080.
13. `yes | --uninstall`, then check nothing is left.

Write each "gone" check as `if cmd; then fail; fi`: a bare `! cmd` never fails a step under errexit.

**CI Pass** needs every job.

`actions/checkout@v5` (Node 24). `permissions: contents: read`. Job timeouts: lint 5 min, unit 10, end-to-end 60. The docker end-to-end jobs also assert that the containers `llmstack-open-webui` and `llmstack-searxng` are running.

## Appendix — Version history

| Version | Change |
|---|---|
| 1.5.2 (2026-12-14) | `--sync-models` understands manifest lists: a build pulled as any entry of the list counts as current |
| 1.5.1 (2026-12-14) | When no pending suggestion fits this machine, the report says so and why, and no longer suggests `--adopt` |
| 1.5.0 (2026-12-14) | `--adopt-fitting` adopts every pending suggestion that could be picked on this machine in one confirmed step; `--adopt` and `--adopt-fitting` print which picks changed; the pending report mentions `--adopt-fitting` |
| 1.4.0 (2026-12-14) | Refresh drops hosted (`cloud`) tags and more build tags (`int*`, `iq*`, `qat`, `f16`…), skips other builds of a model already present, gives `-code`/`-coding` models only the coding role, and re-vets generated rows and pending suggestions, commenting out the ones the rules now reject; `--adopt <tag>` makes named suggestions live (the way a `--discover` find becomes a pick); the pending report's hint is accurate and its "Would fit" applies the dense cap; an apply with nothing to change only offers to mark the catalogue reviewed (deepthought, 2026-12-14) |
| 1.3.0 (2026-11-28) | Suggestions arrive complete (MIN_RAM, ARCH, ROLE and NOTES filled in by the program); `--accept-new` adds new models from the catalogue's own families as live rows in one confirmed apply |
| 1.2.0 (2026-11-28) | `--refresh-catalog` reads each family's real tags from its ollama.com tags page (one candidate per model, aliases skipped, SIZE and ARCH filled in); `--discover` scans the newest 60 families and no longer needs `:latest`; `--recommend` and `--sync-models` report pending `# REVIEW:` suggestions |
| 1.1.0 (2026-10-19) | `--sync-models` resumes a cut-off pull by itself while Ollama's saved progress grows; it stops after 3 attempts in a row with none, or after 10 when progress can't be read (the store is read directly or with `sudo -n`); `LLMSTACK_BLOBS_DIR` test hook |
| 1.0.2 (2026-10-08) | `--sync-models` says why each pull failed (live tag: download cut off; missing tag; registry unreachable) instead of always suggesting the tag; unit tests for all three |
| 1.0.1 (2026-10-01) | Switching the runtime from venv to docker removes the unit file and offers to delete the venv (backlog 4g); end-to-end switch test; `PROMPT.md` exported from this spec |
| 1.0.0 (2026-09-30) | First release; PR #1. Fixes before merge: shellcheck 0.9 SC2015; venv env check via `/proc`; reuse an existing Docker apt source; checkout v5 |
