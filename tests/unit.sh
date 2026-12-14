#!/bin/bash
# check() evaluates its first argument later, so single quotes are the point.
# shellcheck disable=SC2016,SC2034
#
# Unit tests for llmstack-ubuntu.sh. No network, no root, no services:
# hardware comes from a fake tree (LLMSTACK_ROOT), the catalogue from a
# scratch directory (LLMSTACK_CONFIG_DIR), and nvidia-smi, udevadm, df,
# sudo, ollama and curl are stubs placed first on PATH.
#
# Run from anywhere:  bash tests/unit.sh
# Every check runs; the exit status is the number of failures (capped at 1).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
S="$PWD/llmstack-ubuntu.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASSES=0; FAILS=0; label=""; out=""

pass()   { PASSES=$((PASSES + 1)); echo "ok   [$label] $1"; }
fail()   { FAILS=$((FAILS + 1)); echo "FAIL [$label] $1"; [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/     | /'; }
# grep reads all of its input: with grep -q under pipefail, printf can die of
# SIGPIPE after an early match and a present line reads as missing (flaky).
expect() { if printf '%s\n' "$out" | grep -E -- "$1" >/dev/null; then pass "/$1/"; else fail "expected /$1/"; fi; }
reject() { if printf '%s\n' "$out" | grep -E -- "$1" >/dev/null; then fail "unexpected /$1/"; else pass "not /$1/"; fi; }
check()  { if eval "$1"; then pass "$2"; else fail "$2"; fi; }   # check 'test expr' 'description'

# ---------------------------------------------------------------------------
# Stubs
# ---------------------------------------------------------------------------
mkdir -p "$T/bin" "$T/fakecurl" "$T/deadcurl" "$T/nosudo" "$T/rootsudo"
cat > "$T/bin/nvidia-smi" <<'EOF'
#!/bin/bash
# FAKE_NVSMI holds the CSV rows; unset means installed but no working driver.
[ -n "${FAKE_NVSMI:-}" ] || { echo "NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver." >&2; exit 9; }
printf '%s\n' "$FAKE_NVSMI"
EOF
cat > "$T/bin/udevadm" <<'EOF'
#!/bin/bash
[ -z "${FAKE_MTS:-}" ] && exit 0
printf 'P: /devices/virtual/dmi/id\nE: MEMORY_DEVICE_0_SPEED_MTS=%s\nE: MEMORY_DEVICE_0_CONFIGURED_SPEED_MTS=%s\n' "$FAKE_MTS" "$FAKE_MTS"
printf 'E: MEMORY_DEVICE_1_CONFIGURED_SPEED_MTS=%s\n' "$FAKE_MTS"
EOF
cat > "$T/bin/df" <<'EOF'
#!/bin/bash
if [ "$1" = "-BG" ]; then
  echo "Filesystem 1G-blocks Used Available Use% Mounted on"
  echo "/dev/sda1 1000G 500G ${FAKE_DISK_GB:-500}G 50% /"
else
  exec /bin/df "$@"
fi
EOF
cat > "$T/bin/sudo" <<'EOF'
#!/bin/bash
# Passwordless stand-in: drop sudo's own options, run the command.
while [ $# -gt 0 ]; do case "$1" in -n|-v|-H) shift ;; *) break ;; esac; done
[ $# -eq 0 ] && exit 0
exec "$@"
EOF
cat > "$T/nosudo/sudo" <<'EOF'
#!/bin/bash
echo "sudo: a password is required" >&2
exit 1
EOF
# Stands in for root reading a store that hides from this user: logs its
# arguments, opens the store for the one command, then closes it again.
cat > "$T/rootsudo/sudo" <<'EOF'
#!/bin/bash
echo "$*" >> "$FAKE_SUDO_LOG"
[ "$1" = "-n" ] && shift
chmod 755 "$LLMSTACK_BLOBS_DIR"; "$@"; rc=$?; chmod 000 "$LLMSTACK_BLOBS_DIR"
exit "$rc"
EOF
cat > "$T/bin/ollama" <<'EOF'
#!/bin/bash
echo "$*" >> "$FAKE_OLLAMA_LOG"
case "$1" in
  list)
    [ -z "${FAKE_OLLAMA_DOWN:-}" ] || { echo "Error: could not connect to ollama server" >&2; exit 1; }
    # ID = first 12 hex of sha256 of the manifest, as real Ollama does. The
    # stub registry serves "manifest:<tag>:v1"; a model in FAKE_STALE was
    # pulled from an older manifest, so its ID differs.
    echo "NAME                      ID              SIZE      MODIFIED"
    for m in ${FAKE_OLLAMA_MODELS:-}; do
      n="$m"; case "$n" in *:*) ;; *) n="$n:latest" ;; esac
      rev=v1; case " ${FAKE_MLX:-} " in *" $n "*) rev=mlx ;; esac
      case " ${FAKE_STALE:-} " in *" $n "*) rev=old ;; esac
      id="$(printf 'manifest:%s:%s' "$n" "$rev" | sha256sum | cut -c1-12)"
      echo "$m    $id    4.1 GB    2 weeks ago"
    done ;;
  pull)
    case " ${FAKE_PULL_FAIL:-} " in *" $2 "*) echo "Error: pull failed" >&2; exit 1 ;; esac
    # FAKE_PULL_SCRIPT="<tag>=<letters>", one letter per attempt, the last
    # repeating. Writes what real Ollama leaves in the store: P cut off after
    # saving 100 MB more (a part file's Completed), Z cut off saving nothing,
    # G cut off leaving a part file with no Completed, O pulled (parts gone,
    # finished blob written). The download file itself is sparse at full
    # size, as Ollama's is. The store may be mode 000 (see rootsudo).
    for spec in ${FAKE_PULL_SCRIPT:-}; do
      [ "${spec%%=*}" = "$2" ] || continue
      letters="${spec#*=}"; b="$LLMSTACK_BLOBS_DIR"
      cf="$b.attempts-$2"; k=$(( $(cat "$cf" 2>/dev/null || echo 0) + 1 )); echo "$k" > "$cf"
      l="${letters:$((k - 1)):1}"; [ -n "$l" ] || l="${letters: -1}"
      d="sha256-$(printf '%s' "$2" | sha256sum | cut -c1-64)"
      mode="$(stat -c %a "$b")"; chmod 755 "$b"
      case "$l" in
        P) truncate -s 4000000000 "$b/$d-partial"
           printf '{"N":0,"Offset":0,"Size":4000000000,"Completed":%d}\n' $(( k * 100000000 )) > "$b/$d-partial-0" ;;
        G) truncate -s 4000000000 "$b/$d-partial"; printf '{"N":0,"Offset":0}\n' > "$b/$d-partial-0" ;;
        O) rm -f "$b/$d-partial" "$b/$d-partial-"*; head -c 1000 /dev/zero > "$b/$d"; chmod "$mode" "$b"; exit 0 ;;
      esac
      chmod "$mode" "$b"
      echo "Error: max retries exceeded: read tcp: read: connection reset by peer" >&2; exit 1
    done ;;
  rm)   echo "deleted '$2'" ;;
  show)
    case " ${FAKE_EMBED:-} " in
      *" $2 "*) printf '  Capabilities\n    embedding\n\n' ;;
      *)        printf '  Capabilities\n    completion\n\n' ;;
    esac ;;
esac
EOF
# Registry and ollama.com impersonator: 200 for tags in FAKE_LIVE (or any tag
# when FAKE_LIVE is "*"), 404 otherwise; manifests fetched into a file are
# "manifest:<tag>:v1", except the refresh's status-reporting fetch (-w),
# which gets a JSON body with sizes (FAKE_SIZES "tag=bytes") and aliases
# (FAKE_ALIAS "a=b" serves b's manifest for a). ollama.com tags pages and
# library?sort=newest come from files in FAKE_PAGES.
cat > "$T/fakecurl/curl" <<'EOF'
#!/bin/bash
url=""; out=""; prev=""; wfmt=""; hdr=""
for a in "$@"; do case "$a" in http*) url="$a" ;; esac; [ "$prev" = "-o" ] && out="$a"; [ "$prev" = "-w" ] && wfmt="$a"; [ "$prev" = "-H" ] && hdr="$a"; prev="$a"; done
[ -z "${FAKE_REG_DOWN:-}" ] || exit 7
case "$url" in
  https://ollama.com/library*)
    case "$url" in
      *'?sort=newest') f="${FAKE_PAGES:-/nonexistent}/newest.html" ;;
      */tags) nm="${url#*/library/}"; f="${FAKE_PAGES:-/nonexistent}/${nm%/tags}.tags.html" ;;
      # family page (capabilities) or tag page (arch): <name>.html
      */library/?*) nm="${url#*/library/}"; f="${FAKE_PAGES:-/nonexistent}/${nm}.html" ;;
      *) f=/nonexistent ;;
    esac
    [ -f "$f" ] || exit 22
    cat "$f"; exit 0 ;;
esac
if [ -n "$out" ] && [ "$out" != "/dev/null" ]; then
  t="${url#*/v2/library/}"; tag="${t%%/manifests/*}:${t##*/manifests/}"
  if [ -n "$wfmt" ]; then
    if [ "${FAKE_LIVE:-*}" != "*" ]; then
      case " ${FAKE_LIVE:-} " in *" $tag "*) ;; *) printf '404 page not found' > "$out"; printf '404'; exit 0 ;; esac
    fi
    case " ${FAKE_NOSIZE:-} " in *" $tag "*) printf '{"m":"%s"}' "$tag" > "$out"; printf '200'; exit 0 ;; esac
    canon="$tag"; for a in ${FAKE_ALIAS:-}; do [ "${a%%=*}" = "$tag" ] && canon="${a#*=}"; done
    size=1000000000; for s in ${FAKE_SIZES:-}; do [ "${s%%=*}" = "$canon" ] && size="${s#*=}"; done
    printf '{"m":"%s","config":{"size":500},"layers":[{"size":%s}]}' "$canon" "$size" > "$out"
    printf '200'; exit 0
  fi
  # A tag in FAKE_LISTS is served as a manifest list when Ollama's list type
  # is accepted: entries "manifest:<tag>:v1" (gguf) and "manifest:<tag>:mlx".
  case "$hdr" in *manifest.list*)
    case " ${FAKE_LISTS:-} " in *" $tag "*)
      g="$(printf 'manifest:%s:v1' "$tag" | sha256sum | cut -c1-64)"; x="$(printf 'manifest:%s:mlx' "$tag" | sha256sum | cut -c1-64)"
      printf '{"schemaVersion":2,"mediaType":"application/vnd.ollama.manifest.list.v2+json","manifests":[{"mediaType":"application/vnd.docker.distribution.manifest.v2+json","digest":"sha256:%s","runner":"llamacpp","format":"gguf"},{"mediaType":"application/vnd.docker.distribution.manifest.v2+json","digest":"sha256:%s","runner":"mlx","format":"safetensors"}]}' "$g" "$x" > "$out"; exit 0 ;;
    esac
    case " ${FAKE_EMPTY_LISTS:-} " in *" $tag "*)
      printf '{"schemaVersion":2,"mediaType":"application/vnd.ollama.manifest.list.v2+json","manifests":[]}' > "$out"; exit 0 ;;
    esac ;;
  esac
  printf 'manifest:%s:v1' "$tag" > "$out"; exit 0
fi
case "$url" in
  *registry.ollama.ai/v2/library/*/manifests/*)
    t="${url#*/v2/library/}"; tag="${t%%/manifests/*}:${t##*/manifests/}"
    if [ "${FAKE_LIVE:-*}" = "*" ]; then printf '200'; exit 0; fi
    case " ${FAKE_LIVE:-} " in *" $tag "*) printf '200' ;; *) printf '404' ;; esac ;;
esac
exit 0
EOF
printf '#!/bin/bash\nexit 7\n' > "$T/deadcurl/curl"
chmod +x "$T"/bin/* "$T"/fakecurl/curl "$T"/deadcurl/curl "$T"/nosudo/sudo "$T"/rootsudo/sudo
export FAKE_OLLAMA_LOG="$T/ollama.log" FAKE_SUDO_LOG="$T/sudo.log"

# ---------------------------------------------------------------------------
# Fake hardware
# ---------------------------------------------------------------------------
# mkhw NAME RAM_GB [UBUNTU_VERSION]
mkhw() {
  local r="$T/hw/$1"
  mkdir -p "$r/etc" "$r/proc" "$r/sys/class/drm" "$r/dev"
  printf 'PRETTY_NAME="Ubuntu %s LTS"\nNAME="Ubuntu"\nVERSION_ID="%s"\nID=ubuntu\nUBUNTU_CODENAME=noble\n' "${3:-24.04}" "${3:-24.04}" > "$r/etc/os-release"
  printf 'processor\t: 0\nmodel name\t: Test CPU 9000\n' > "$r/proc/cpuinfo"
  # MemTotal sits a little under the installed size, as on real machines.
  printf 'MemTotal:       %d kB\n' $(( $2 * 1048576 - 250000 )) > "$r/proc/meminfo"
  mkdir -p "$r/sys/class/drm/card0-HDMI-A-1"   # a connector, never a GPU
}
# addgpu NAME CARD VENDOR_HEX VRAM_MIB
addgpu() {
  local d="$T/hw/$1/sys/class/drm/$2/device"
  mkdir -p "$d"
  echo 0x030000 > "$d/class"
  echo "$3" > "$d/vendor"
  [ "$3" != "0x1002" ] || echo $(( $4 * 1048576 )) > "$d/mem_info_vram_total"
}
hw() { printf '%s' "$T/hw/$1"; }

# run MODE HW [ARGS...]: one invocation with a fresh config dir (CFG), env
# and stdin from the caller. Sets out and RC; never called inside $(...), so
# the counter and CFG survive.
n=0
run() {
  local mode="$1" root; root="$(hw "$2")"; shift 2
  n=$((n + 1)); CFG="$T/cfg$n"; RC=0
  out="$(LLMSTACK_ROOT="$root" LLMSTACK_CONFIG_DIR="$CFG" PATH="$T/bin:$PATH" "$S" "$mode" "$@" 2>&1)" || RC=$?
}

mkhw cpu16 16
mkhw cpu64 64
mkhw vm7 7
mkhw nv24 64;    addgpu nv24 card1 0x10de 0
mkhw nvnodrv 32; addgpu nvnodrv card1 0x10de 0
mkhw amd16 32;   addgpu amd16 card1 0x1002 16368; touch "$(hw amd16)/dev/kfd"
mkhw amdnone 32; addgpu amdnone card1 0x1002 16368
mkhw apu 32;     addgpu apu card0 0x1002 512
mkdir -p "$(hw apu)/usr/share/vulkan/icd.d"; touch "$(hw apu)/usr/share/vulkan/icd.d/radeon_icd.x86_64.json"
mkhw intel 32;   addgpu intel card0 0x8086 0
mkhw multi 64;   addgpu multi card0 0x10de 0; addgpu multi card1 0x1002 24560
mkdir -p "$(hw multi)/usr/share/vulkan/icd.d"; touch "$(hw multi)/usr/share/vulkan/icd.d/radeon_icd.x86_64.json"
mkhw jammy 32 22.04

# ===========================================================================
# CLI
# ===========================================================================
label="help"; out="$("$S" --help 2>&1)"; check '[ $? -eq 0 ]' "--help exits 0"
for m in --install --update --status --recommend --sync-models --benchmark --uninstall \
         --check-models --refresh-catalog --refresh-catalog-apply --discover --adopt --adopt-fitting \
         --webui-runtime --nvidia-driver --ollama-version --yes; do expect -- "$m"; done
label="version"; out="$("$S" --version 2>&1)"
expect "^llmstack-ubuntu\.sh v$(grep -m1 '^SCRIPT_VERSION=' "$S" | cut -d'"' -f2)$"

bad() {  # bad LABEL PATTERN ARGS...  -> exit 1 with the message
  label="$1"; local pat="$2"; shift 2
  out="$("$S" "$@" 2>&1)"; local rc=$?
  check "[ $rc -eq 1 ]" "exits 1"; expect "$pat"
}
bad "unknown argument"      'Unknown argument'           --frobnicate
bad "port not numeric"      'Invalid port'               --webui-port abc
bad "port too high"         'Invalid port'               --webui-port 70000
bad "port zero"             'Invalid port'               --searxng-port 0
bad "missing --model value" 'needs a tag'                --model
bad "missing searxng url"   'needs a URL'                --searxng-url
bad "searxng url scheme"    'must start with http'       --searxng-url 192.168.1.2:8888
bad "runtime value"         'must be docker or venv'     --webui-runtime podman
bad "runtime missing"       'needs docker or venv'       --webui-runtime
bad "nvidia-driver value"   'must be install or skip'    --nvidia-driver maybe
bad "ollama version format" 'must look like 0.35.0'      --ollama-version latest

# ===========================================================================
# Hardware detection and picks
# ===========================================================================
label="CPU 16 GB DDR5-5600"
FAKE_MTS=5600 run --recommend cpu16
expect 'System RAM: +16 GB'; expect 'RAM bandwidth: +~90 GB/s \(DDR 5600 MT/s, read from DMI'
expect 'Dense model cap: +~7\.3 GB'; expect 'CPU and RAM: 70% of 16 GB = ~11\.2 GB'
expect 'daily: +qwen3\.5:4b$'; expect 'coding: +qwen3\.5:9b$'; reject 'gemma4:12b'
expect 'GPUs: +none found'

label="CPU 64 GB, DIMM speed unreadable"
run --recommend cpu64
expect 'DDR 3200 MT/s, assumed'; expect '~51 GB/s'; expect 'Dense model cap: +~4\.1 GB'
expect 'daily: +qwen3\.6:35b-a3b$'; expect 'reasoning: +gemma4:26b-a4b-it-qat$'
expect 'coding: +qwen3\.6:35b-a3b-coding$'; reject 'qwen3\.8:27b'

label="7 GB VM"
run --recommend vm7
expect 'light: +granite4\.2:3b$'; reject 'daily:'

label="NVIDIA 24 GB"
FAKE_NVSMI='NVIDIA GeForce RTX 4090, 24564' run --recommend nv24
expect 'NVIDIA GeForce RTX 4090 +\[discrete, 24\.0 GB\] +driver working'
expect 'GPU NVIDIA GeForce RTX 4090: 75% of 24 GB VRAM = ~18\.0 GB'
expect 'No dense-speed cap'
expect 'daily: +gemma4:26b-a4b-it-qat$'; expect 'reasoning: +qwen3\.8:27b$'
expect 'coding: +devstral-small-2:24b$'
check '[ "$(printf "%s\n" "$out" | grep -c "NVIDIA")" -eq 2 ]' "card listed once (sysfs row skipped when nvidia-smi works)"

label="NVIDIA without a driver"
FAKE_MTS=4800 run --recommend nvnodrv
expect 'NO DRIVER'; expect 'ubuntu-drivers install'; expect 'Sizing: +CPU and RAM'

label="AMD 16 GB with ROCm"
run --recommend amd16
expect 'AMD GPU +\[discrete, 16\.0 GB\] +ROCm'; expect 'GPU AMD GPU: 75% of 16 GB VRAM = ~12\.0 GB'
expect 'daily: +gemma4:12b$'; expect 'coding: +qwen3\.5:9b$'

label="AMD card with no ROCm or Vulkan"
run --recommend amdnone
expect 'no ROCm or Vulkan driver found'; expect 'Sizing: +CPU and RAM'; expect 'on 26\.04 use Vulkan'

label="AMD APU (integrated)"
run --recommend apu
expect '\[integrated, 0\.5 GB\] +Vulkan driver present'; expect 'Sizing: +CPU and RAM'

label="Intel GPU"
run --recommend intel
expect 'Intel GPU +\[unsized, VRAM unknown\]'; expect 'Intel GPUs run through Vulkan only'
expect 'OLLAMA_IGPU_ENABLE=1'; expect 'Sizing: +CPU and RAM'

label="NVIDIA 12 GB + AMD 24 GB: the larger card sizes"
FAKE_NVSMI='NVIDIA GeForce RTX 3060, 12288' run --recommend multi
expect 'GPU AMD GPU: 75% of 24 GB'; expect 'RTX 3060 +\[discrete, 12\.0 GB\]'
check '[ "$(printf "%s\n" "$out" | grep -c "NVIDIA")" -eq 1 ]' "NVIDIA listed once"

label="Ubuntu 22.04 is reported unsupported"
run --recommend jammy
expect 'unsupported: this script targets Ubuntu 24\.04 and 26\.04'
run --install jammy </dev/null; rc=$RC
check "[ $rc -eq 1 ]" "--install exits 1"; expect 'supports Ubuntu 24\.04 and 26\.04'

label="install without an answer cancels"
PATH="$T/deadcurl:$PATH" run --install cpu64 --no-model </dev/null; rc=$RC
if [ -d /run/systemd/system ]; then
  check "[ $rc -eq 0 ]" "exits 0"; expect 'Cancelled\. Nothing was changed'
else
  check "[ $rc -eq 1 ]" "exits 1 without systemd"; expect 'systemd is not running'
fi

label="recommend is idempotent"
run --recommend cpu64    # writes the catalogue; the next two only read it
again() { LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$CFG" PATH="$T/bin:$PATH" "$S" --recommend 2>&1; }
a="$(again)"; b="$(again)"
out=""; check '[ "$a" = "$b" ]' "same output twice"
label="recommend writes and keeps the catalogue"
run --recommend cpu64
check '[ -f "$CFG/models.catalog" ]' "catalogue written"
echo '# my edit' >> "$CFG/models.catalog"
LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$CFG" PATH="$T/bin:$PATH" "$S" --recommend >/dev/null 2>&1
check 'grep -qx "# my edit" "$CFG/models.catalog"' "existing catalogue not overwritten"
expect -- '--sync-models'; expect 'last updated: '

if [ "$(id -u)" -ne 0 ]; then
  label="read-only recommend without sudo uses a private copy"
  ro="$T/ro"; mkdir -p "$ro"; chmod 555 "$ro"; mkdir -p "$T/tmpdir"
  out="$(TMPDIR="$T/tmpdir" LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$ro/llmstack" \
         PATH="$T/nosudo:$T/bin:$PATH" "$S" --recommend 2>&1)"; rc=$?
  check "[ $rc -eq 0 ]" "exits 0"; expect 'daily: +qwen3\.6:35b-a3b$'; expect 'using the built-in one'
  check '[ ! -e "$ro/llmstack" ]' "nothing written to the config dir"
  check '[ -z "$(ls -A "$T/tmpdir")" ]' "temporary catalogue removed"
  chmod 755 "$ro"
fi

# ===========================================================================
# Catalogue format (the shipped catalogue)
# ===========================================================================
label="catalogue format"
LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/shipped" PATH="$T/bin:$PATH" "$S" --recommend >/dev/null 2>&1
C="$T/shipped/models.catalog"; out=""
check 'grep -qE "^# Last-Updated: [0-9]{4}-[0-9]{2}-[0-9]{2}$" "$C"' "Last-Updated line"
check 'grep -qx "# Catalogue-Generation: $(grep -m1 "^CATALOG_GENERATION=" "$S" | cut -d\" -f2)" "$C"' "generation marker matches the script"
rows="$(grep -v '^#' "$C" | grep -v '^$')"
check '[ -z "$(printf "%s\n" "$rows" | awk -F"|" "NF != 7")" ]' "7 fields per row"
check '[ -z "$(printf "%s\n" "$rows" | cut -d"|" -f2 | grep -vE "^[a-z0-9][a-z0-9._-]*(/[a-z0-9._-]+)?:[a-z0-9._-]+$")" ]' "tags are name:tag"
check '[ -z "$(printf "%s\n" "$rows" | cut -d"|" -f6 | grep -vxE "yes|no")" ]' "VERIFIED is yes or no"
check '[ -z "$(printf "%s\n" "$rows" | cut -d"|" -f4 | grep -vxE "moe|dense")" ]' "ARCH is moe or dense"
check '[ -z "$(printf "%s\n" "$rows" | cut -d"|" -f5 | grep -vxE "daily|reasoning|coding|vision|light")" ]' "ROLE is known"
check 'printf "%s\n" "$rows" | awk -F"|" "\$5 == \"daily\" && \$6 == \"yes\"" | grep -q .' "a verified daily driver exists"
# The rows must match the macOS generation exactly apart from NOTES.
if [ -n "${MACOS_SCRIPT:-}" ] && [ -f "$MACOS_SCRIPT" ]; then
  mh="$(mktemp -d)"
  HOME="$mh" bash "$MACOS_SCRIPT" --recommend >/dev/null 2>&1 || true
  a="$(grep -v '^#' "$mh/.config/llmstack/models.catalog" | grep -v '^$' | cut -d'|' -f1-6)"
  b="$(printf '%s\n' "$rows" | cut -d'|' -f1-6)"
  check '[ "$a" = "$b" ]' "rows match the macOS catalogue (columns 1-6)"
  rm -rf "$mh"
fi

# ===========================================================================
# --sync-models against the stub ollama and registry. Picks on cpu64:
# qwen3.6:35b-a3b (daily, vision), gemma4:26b-a4b-it-qat (reasoning),
# qwen3.6:35b-a3b-coding (coding), granite4.2:3b (light).
# ===========================================================================
# sync ANSWERS [CATALOG_FILE]: answers are one y/n per prompt, fed on stdin.
# SYNC_PATH_FIRST (optional) goes first on PATH, e.g. a different sudo, and
# SYNC_BLOBS_MODE sets the store's mode before the run.
sync() {
  n=$((n + 1)); SYNC_CFG="$T/cfg$n"; mkdir -p "$SYNC_CFG"
  [ -n "${SYNC_NO_BLOBS:-}" ] || mkdir -p "$SYNC_CFG/blobs"
  [ -z "${2:-}" ] || cp "$2" "$SYNC_CFG/models.catalog"
  [ -z "${SYNC_BLOBS_MODE:-}" ] || chmod "$SYNC_BLOBS_MODE" "$SYNC_CFG/blobs"
  : > "$FAKE_OLLAMA_LOG"; : > "$FAKE_SUDO_LOG"
  SYNC_RC=0
  # shellcheck disable=SC2086
  out="$(printf '%s\n' $1 | LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$SYNC_CFG" \
    LLMSTACK_BLOBS_DIR="$SYNC_CFG/blobs" LLMSTACK_RESUME_PAUSE=0 \
    FAKE_DISK_GB="${FAKE_DISK_GB:-500}" PATH="${SYNC_PATH_FIRST:+$SYNC_PATH_FIRST:}$T/fakecurl:$T/bin:$PATH" \
    "$S" --sync-models 2>&1)" || SYNC_RC=$?
  [ ! -d "$SYNC_CFG/blobs" ] || chmod 755 "$SYNC_CFG/blobs"
}
called()     { if grep -qxF -- "$1" "$FAKE_OLLAMA_LOG"; then pass "called '$1'"; else fail "expected ollama call '$1'"; fi; }
not_called() { if grep -qxF -- "$1" "$FAKE_OLLAMA_LOG"; then fail "unexpected ollama call '$1'"; else pass "not called '$1'"; fi; }
npulls()     { local got; got="$(grep -cxF -- "pull $1" "$FAKE_OLLAMA_LOG" || true)"; check "[ $got -eq $2 ]" "$2 pull(s) of $1 (got $got)"; }
clear_fakes() { unset FAKE_LISTS FAKE_EMPTY_LISTS FAKE_MLX FAKE_OLLAMA_MODELS FAKE_EMBED FAKE_PULL_FAIL FAKE_OLLAMA_DOWN FAKE_STALE FAKE_REG_DOWN FAKE_DISK_GB FAKE_LIVE FAKE_PULL_SCRIPT SYNC_PATH_FIRST SYNC_BLOBS_MODE SYNC_NO_BLOBS; }

label="sync happy path"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b qwen2.5:32b-instruct nomic-embed-text gemma4:26b-a4b-it-qat"
export FAKE_EMBED="nomic-embed-text:latest"
# pulls: qwen3.6 y, coding n, granite y | removals: llama3.3 y, qwen2.5 n, nomic n
sync 'y n y y n n'
check "[ $SYNC_RC -eq 0 ]" "exits 0"
called 'pull qwen3.6:35b-a3b'; called 'pull granite4.2:3b'
not_called 'pull qwen3.6:35b-a3b-coding'; not_called 'pull gemma4:26b-a4b-it-qat'
called 'rm llama3.3:70b'; not_called 'rm qwen2.5:32b-instruct'; not_called 'rm nomic-embed-text:latest'
expect 'Embedding model'; expect 'gemma4:26b-a4b-it-qat .* current'
reject 'Catalogue-Generation line|this script ships generation'
lp=$(grep -n '^pull ' "$FAKE_OLLAMA_LOG" | tail -1 | cut -d: -f1); fr=$(grep -n '^rm ' "$FAKE_OLLAMA_LOG" | head -1 | cut -d: -f1)
check "[ ${lp:-0} -lt ${fr:-0} ]" "every pull precedes the first removal"

label="sync pull failure blocks removals"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_FAIL="qwen3.6:35b-a3b"
sync 'y y y y y y y y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; called 'pull qwen3.6:35b-a3b'; not_called 'rm llama3.3:70b'
expect 'no models were removed'

# 1.0.2: the failure names its cause. The stub registry serves every tag
# when FAKE_LIVE is unset, only the listed ones otherwise, and refuses
# connections with FAKE_REG_DOWN.
label="sync pull failure, live tag"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_FAIL="qwen3.6:35b-a3b"
sync 'y y y y y y y y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; not_called 'rm llama3.3:70b'
expect 'qwen3.6:35b-a3b +download failed \(the tag is in the registry\)'; expect 'VPN,'
reject 'Check the tag|tag not found|registry unreachable'

label="sync pull failure, missing tag"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_FAIL="qwen3.6:35b-a3b" FAKE_LIVE="llama3.3:70b"
sync 'y y y y y y y y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; not_called 'rm llama3.3:70b'
expect 'qwen3.6:35b-a3b +tag not found in the registry'; expect 'Check the tag at https://ollama.com/library'
reject 'download failed|VPN,|registry unreachable'

label="sync pull failure, registry down"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_FAIL="qwen3.6:35b-a3b" FAKE_REG_DOWN=1
sync 'y y y y y y y y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; not_called 'rm llama3.3:70b'
expect 'qwen3.6:35b-a3b +registry unreachable'; expect 'did not answer'
reject 'Check the tag|VPN,'

# 1.1.0: a cut-off pull (the registry still serves the tag) resumes by itself
# while Ollama's saved progress grows. Prompts: qwen3.6, gemma4, coding,
# granite, then the llama3.3 removal.
label="sync resumes: progress twice, then pulled"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=PPO"
sync 'y n n n y'
check "[ $SYNC_RC -eq 0 ]" "exits 0"; npulls qwen3.6:35b-a3b 3
expect 'Attempt 1 was cut off; 100 MB more is saved\. Resuming in 0 s \(Ctrl-C stops\)\.'
expect 'Attempt 2 was cut off; 100 MB more is saved'; reject 'Attempt 3|giving up|Giving up|download failed'
called 'rm llama3.3:70b'
check 'printf "%s\n" "$out" | awk "/^  Pulled:/ { getline; print }" | grep -q "qwen3\.6:35b-a3b"' "listed under Pulled"
# The built-in catalogue, so later runs need no sudo to write one.
BUILTIN_CAT="$T/builtin.catalog"; cp "$SYNC_CFG/models.catalog" "$BUILTIN_CAT"

label="sync resumes: no progress, three attempts"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=Z"
sync 'y n n n y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; npulls qwen3.6:35b-a3b 3
expect 'Attempt 1 was cut off and saved nothing new \(1 of 3 in a row\)'
expect 'Attempt 2 was cut off and saved nothing new \(2 of 3 in a row\)'; reject '3 of 3 in a row'
expect 'No progress in 3 attempts in a row; giving up on qwen3\.6:35b-a3b for now\.'
expect 'qwen3\.6:35b-a3b +download failed \(the tag is in the registry\)'; not_called 'rm llama3.3:70b'

label="sync resumes: growth resets the count"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=ZZPZZZ"
sync 'y n n n y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; npulls qwen3.6:35b-a3b 6
expect 'Attempt 3 was cut off; 300 MB more is saved'
expect 'Attempt 5 was cut off and saved nothing new \(2 of 3 in a row\)'; not_called 'rm llama3.3:70b'

label="sync resumes: unreadable progress, ten attempts"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=G"
sync 'y n n n y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; npulls qwen3.6:35b-a3b 10
expect "Attempt 9 of 10 was cut off \\(saved progress can't be read here\\)"; reject 'Attempt 10 of 10'
expect 'Giving up on qwen3\.6:35b-a3b for now after 10 attempts\.'; not_called 'rm llama3.3:70b'

label="sync resumes: no blobs folder, ten attempts"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=Z" SYNC_NO_BLOBS=1
sync 'y n n n y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; npulls qwen3.6:35b-a3b 10
expect "Attempt 1 of 10 was cut off \\(saved progress can't be read here\\)"
expect 'Giving up on qwen3\.6:35b-a3b for now after 10 attempts\.'

label="sync resumes: progress turns unreadable late"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=PPPPPPPPPPG"
sync 'y n n n y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; npulls qwen3.6:35b-a3b 11
expect 'Giving up on qwen3\.6:35b-a3b for now after 11 attempts\.'; reject 'after 10 attempts'

label="sync resumes: a missing tag is never retried"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=Z" FAKE_LIVE="llama3.3:70b"
sync 'y n n n y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; npulls qwen3.6:35b-a3b 1
reject 'Attempt 1'; expect 'qwen3\.6:35b-a3b +tag not found in the registry'

# The real store hides from non-root users: read it with sudo -n, or not at
# all. Root reads it directly, so these two only run as a normal user.
if [ "$(id -u)" -ne 0 ]; then
  label="sync resumes: hidden store, read with sudo -n"; clear_fakes
  export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=PPO" SYNC_BLOBS_MODE=000 SYNC_PATH_FIRST="$T/rootsudo"
  sync 'y n n n y' "$BUILTIN_CAT"
  check "[ $SYNC_RC -eq 0 ]" "exits 0"; npulls qwen3.6:35b-a3b 3
  expect 'Attempt 1 was cut off; 100 MB more is saved'
  check 'grep -q "^-n " "$FAKE_SUDO_LOG"' "sudo was called with -n"
  check '! grep -qv "^-n " "$FAKE_SUDO_LOG"' "sudo was never called without -n"

  label="sync resumes: hidden store, no sudo"; clear_fakes
  export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_PULL_SCRIPT="qwen3.6:35b-a3b=PPO" SYNC_BLOBS_MODE=000 SYNC_PATH_FIRST="$T/nosudo"
  sync 'y n n n y' "$BUILTIN_CAT"
  check "[ $SYNC_RC -eq 0 ]" "exits 0"; npulls qwen3.6:35b-a3b 3
  expect "Attempt 1 of 10 was cut off \\(saved progress can't be read here\\)"
fi

label="sync with Ollama down"; clear_fakes
export FAKE_OLLAMA_DOWN=1
sync 'y y y y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; expect 'Nothing was changed'
check '! grep -qE "^(pull|rm) " "$FAKE_OLLAMA_LOG"' "no pull or rm"

label="sync: no generation marker, answer no"; clear_fakes
old="$T/old.catalog"
printf '%s\n' '# Last-Updated: 2026-09-30' '32|qwen3.6:35b-a3b|24|moe|daily|yes|old' > "$old"
export FAKE_OLLAMA_MODELS="qwen3.6:35b-a3b"
sync 'n' "$old"
expect 'no Catalogue-Generation line'
check '! grep -q "^# Catalogue-Generation:" "$SYNC_CFG/models.catalog"' "catalogue unchanged"
label="sync: no generation marker, answer yes"
sync 'y n n n' "$old"
check 'grep -q "^# Catalogue-Generation: " "$SYNC_CFG/models.catalog"' "catalogue replaced"
check 'ls "$SYNC_CFG"/models.catalog.backup-* >/dev/null 2>&1' "backup kept"
expect 'gemma4:26b-a4b-it-qat'

label="sync: older generation offered, current not"; clear_fakes
export FAKE_OLLAMA_MODELS="qwen3.6:35b-a3b"
older="$T/older.catalog"
printf '%s\n' '# Last-Updated: 2026-09-30' '# Catalogue-Generation: 3.3.0' '32|qwen3.6:35b-a3b|24|moe|daily|yes|x' > "$older"
sync 'n' "$older"; expect 'is generation 3\.3\.0'
gen=$(grep -m1 '^CATALOG_GENERATION=' "$S" | cut -d'"' -f2)
current="$T/current.catalog"
printf '%s\n' '# Last-Updated: 2020-01-01' "# Catalogue-Generation: $gen" '32|qwen3.6:35b-a3b|24|moe|daily|yes|x' > "$current"
sync '' "$current"; reject 'Catalogue-Generation line|this script ships generation'
label="recommend notes an old catalogue"
n=$((n + 1)); mkdir -p "$T/cfg$n"; cp "$older" "$T/cfg$n/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/cfg$n" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect 'predates the generation'
label="recommend with no Last-Updated line"
n=$((n + 1)); mkdir -p "$T/cfg$n"; printf '%s\n' '32|qwen3.6:35b-a3b|24|moe|daily|yes|x' > "$T/cfg$n/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/cfg$n" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect 'daily: +qwen3\.6:35b-a3b$'; expect 'no readable .Last-Updated'

label="sync: outdated pick offered for update"; clear_fakes
export FAKE_OLLAMA_MODELS="qwen3.6:35b-a3b gemma4:26b-a4b-it-qat" FAKE_STALE="qwen3.6:35b-a3b"
# update qwen3.6 y | coding n | granite n
sync 'y n n'
check "[ $SYNC_RC -eq 0 ]" "exits 0"
expect 'qwen3\.6:35b-a3b .* outdated'; expect 'gemma4:26b-a4b-it-qat .* current'
expect 'Update qwen3\.6:35b-a3b'; reject 'Update gemma4'
called 'pull qwen3.6:35b-a3b'; not_called 'pull gemma4:26b-a4b-it-qat'
check 'printf "%s\n" "$out" | awk "/^  Updated:/ { getline; print }" | grep -q "qwen3\.6:35b-a3b"' "listed under Updated"

label="sync 1.5.2: manifest lists"; clear_fakes
# qwen3.6 pulled as the list's MLX entry, gemma4 as its GGUF entry: both current;
# a single-manifest tag still compares with the manifest's own hash.
export FAKE_OLLAMA_MODELS="qwen3.6:35b-a3b gemma4:26b-a4b-it-qat" FAKE_LISTS="qwen3.6:35b-a3b gemma4:26b-a4b-it-qat" FAKE_MLX="qwen3.6:35b-a3b"
sync 'n n n'
check "[ $SYNC_RC -eq 0 ]" "exits 0"
expect 'qwen3\.6:35b-a3b .* current'; expect 'gemma4:26b-a4b-it-qat .* current'; reject 'Update '
not_called 'pull qwen3.6:35b-a3b'
label="sync 1.5.2: an ID matching no list entry is outdated"; clear_fakes
export FAKE_OLLAMA_MODELS="qwen3.6:35b-a3b gemma4:26b-a4b-it-qat" FAKE_LISTS="qwen3.6:35b-a3b" FAKE_STALE="qwen3.6:35b-a3b" FAKE_MLX="gemma4:26b-a4b-it-qat"
sync 'n n n'
check "[ $SYNC_RC -eq 0 ]" "exits 0"
expect 'qwen3\.6:35b-a3b .* outdated'; expect 'Update qwen3\.6:35b-a3b'
# gemma4 is not listed, so its MLX-style ID can't match the single manifest.
expect 'gemma4:26b-a4b-it-qat .* outdated'
label="sync 1.5.2: a list with no entries is unchecked"; clear_fakes
export FAKE_OLLAMA_MODELS="qwen3.6:35b-a3b" FAKE_EMPTY_LISTS="qwen3.6:35b-a3b"
sync 'n n n'
check "[ $SYNC_RC -eq 0 ]" "exits 0"
expect 'qwen3\.6:35b-a3b .* unchecked'; reject 'Update qwen3\.6'

label="sync: failed update blocks removals"; clear_fakes
export FAKE_OLLAMA_MODELS="qwen3.6:35b-a3b llama3.3:70b" FAKE_STALE="qwen3.6:35b-a3b" FAKE_PULL_FAIL="qwen3.6:35b-a3b"
sync 'y n n n y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; called 'pull qwen3.6:35b-a3b'; not_called 'rm llama3.3:70b'

label="sync: registry unreachable"; clear_fakes
export FAKE_OLLAMA_MODELS="qwen3.6:35b-a3b" FAKE_STALE="qwen3.6:35b-a3b" FAKE_REG_DOWN=1
sync 'n n n'
check "[ $SYNC_RC -eq 0 ]" "exits 0"
expect 'qwen3\.6:35b-a3b .* unchecked'; expect 'Registry unreachable'; reject 'Update qwen3\.6'

label="sync: disk shortfall stops first"; clear_fakes
export FAKE_OLLAMA_MODELS="llama3.3:70b" FAKE_DISK_GB=20
sync 'y y y y y'
check "[ $SYNC_RC -eq 1 ]" "exits 1"; expect 'Nothing was changed'
check '! grep -qE "^(pull|rm) " "$FAKE_OLLAMA_LOG"' "no pull or rm"
clear_fakes

# ===========================================================================
# Catalogue refresh against the stub registry
# ===========================================================================
refresh() {  # refresh CFG ARGS...  (stdin passes through)
  local cfg="$1"; shift
  LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$cfg" PATH="$T/fakecurl:$T/bin:$PATH" "$S" "$@" 2>&1
}
label="refresh: order kept, dead in place, REVIEW as comments"
R="$T/refresh1"; mkdir -p "$R"; c="$R/models.catalog"
printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' \
  '# --- Daily ---' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' \
  '# --- Coding ---' '16|qwen3.6:14b|9|dense|coding|no|dead one' > "$c"
export FAKE_LIVE="llama3.3:70b qwen3.6:35b-a3b qwen3.6:27b"
out="$(refresh "$R" --refresh-catalog)"; p="$c.proposed"
check '[ "$(awk "/^# --- Daily ---/ { getline; print }" "$p")" = "32|qwen3.6:35b-a3b|23|moe|daily|yes|kept" ]' "live row under its heading"
check 'awk "/^# --- Coding ---/ { getline; print }" "$p" | grep -q "^# DEAD (404.*qwen3\.6:14b"' "dead row commented in place"
check 'grep -q "^# REVIEW: [^|]*|qwen3\.6:27b|" "$p"' "candidate suggested"
check '! grep -qE "^REVIEW\|" "$p"' "no unreviewed live row"
check 'grep -qx "# Last-Updated: 2026-01-01" "$p"' "proposal leaves Last-Updated alone"
mv "$p" "$c"; out="$(refresh "$R" --refresh-catalog)"
check '[ "$(grep -c "^# REVIEW: [^|]*|qwen3\.6:27b|" "$c.proposed")" -eq 1 ]' "no duplicate suggestion"
check '[ "$(grep -c "^# --- Suggested by --refresh-catalog" "$c.proposed")" -eq 1 ]' "no duplicate header"

label="refresh apply: date stamped only on yes"
R="$T/refresh2"; mkdir -p "$R"; c="$R/models.catalog"
printf '%s\n' '# Last-Updated: 2026-01-01' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' > "$c"
export FAKE_LIVE="llama3.3:70b qwen3.6:35b-a3b"
out="$(printf 'n\n' | refresh "$R" --refresh-catalog-apply)"
check 'grep -qx "# Last-Updated: 2026-01-01" "$c"' "unchanged on no"
out="$(printf 'y\n' | refresh "$R" --refresh-catalog-apply)"
check 'grep -qx "# Last-Updated: $(date +%Y-%m-%d)" "$c"' "stamped on yes"
check '[ ! -f "$c.proposed" ]' "applied proposal removed"
check 'ls "$R"/models.catalog.backup-* >/dev/null 2>&1' "backup kept"

label="refresh apply: a leftover proposal is never applied offline"
R="$T/refresh3"; mkdir -p "$R"; c="$R/models.catalog"
printf '%s\n' '# Last-Updated: 2026-01-01' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' > "$c"
printf '%s\n' '# stale leftover' '8|bogus:1b|1|dense|daily|yes|x' > "$c.proposed"
cp "$c" "$T/before.catalog"
out="$(printf 'y\n' | LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$R" PATH="$T/deadcurl:$T/bin:$PATH" "$S" --refresh-catalog-apply 2>&1)"
check 'diff -q "$c" "$T/before.catalog" >/dev/null' "catalogue unchanged"

label="check-models and refresh are offline-safe"
R="$T/refresh4"; mkdir -p "$R"
for m in --check-models --refresh-catalog --refresh-catalog-apply; do
  out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$R" PATH="$T/deadcurl:$T/bin:$PATH" "$S" "$m" </dev/null 2>&1)"; rc=$?
  check "[ $rc -eq 0 ]" "$m exits 0 offline"
done
check '[ ! -f "$R/models.catalog.proposed" ]' "no proposal written offline"

label="check-models corrects VERIFIED"
R="$T/refresh5"; mkdir -p "$R"; c="$R/models.catalog"
printf '%s\n' '# Last-Updated: 2026-01-01' '32|qwen3.6:35b-a3b|23|moe|daily|no|x' '8|gone:1b|1|dense|daily|yes|y' > "$c"
export FAKE_LIVE="llama3.3:70b qwen3.6:35b-a3b"
out="$(refresh "$R" --check-models)"
check 'grep -qx "32|qwen3.6:35b-a3b|23|moe|daily|yes|x" "$c"' "live tag marked yes"
check 'grep -qx "8|gone:1b|1|dense|daily|no|y" "$c"' "dead tag marked no"
unset FAKE_LIVE

# 1.2.0: candidates come from each family's ollama.com tags page, one per
# model; --discover scans library?sort=newest without a :latest rule.
label="refresh 1.2.0: tags page, one per model, aliases, SIZE and ARCH"
R="$T/refresh6"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pages6"; mkdir -p "$PG"
printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' \
  '# --- Daily ---' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' \
  '# --- Light ---' '4|granite4.2:3b|2.2|dense|light|yes|light' \
  '# REVIEW: REVIEW|granite4.2:8b|REVIEW|REVIEW|REVIEW|yes|old all-REVIEW form' > "$c"
for x in 27b 27b-q4_K_M 27b-coding-mtp-q4_K_M 35b 35b-a3b 35b-a3b-bf16 35b-a3b-mlx-bf16 122b latest; do
  printf '<a href="/library/qwen3.6:%s" class="t">%s</a>\n' "$x" "$x"
done > "$PG/qwen3.6.tags.html"
export FAKE_PAGES="$PG"
export FAKE_LIVE="llama3.3:70b qwen3.6:35b-a3b granite4.2:3b qwen3.6:27b qwen3.6:27b-q4_K_M qwen3.6:35b qwen3.6:35b-a3b-bf16 qwen3.6:122b granite4.2:8b granite4.2:30b"
export FAKE_ALIAS="qwen3.6:35b=qwen3.6:35b-a3b"
export FAKE_SIZES="qwen3.6:27b=17769076433 qwen3.6:35b-a3b=22621313881 qwen3.6:122b=80999999500"
out="$(refresh "$R" --refresh-catalog)"; p="$c.proposed"
check 'grep -qxF "# REVIEW: 32|qwen3.6:27b|17.8|dense|daily|yes|Auto-added $(date +%Y-%m-%d) by --refresh-catalog (arch unknown; capabilities unknown). Edit freely." "$p"' "27b suggested with SIZE rounded up"
check 'grep -qF "# REVIEW: 128|qwen3.6:122b|81.0|dense|daily|" "$p"' "122b suggested (not in the old size list)"
check 'grep -qF "# REVIEW: 4|granite4.2:30b|1.1|dense|daily|" "$p"' "size-probe fallback finds granite4.2:30b"
check '! grep -qF "qwen3.6:35b|" "$p"' "alias of a catalogue tag skipped"
check '! grep -qE "qwen3\.6:(latest|27b-q4_K_M|35b-a3b-bf16)|mtp|mlx" "$p"' "latest and build tags dropped"
check '[ "$(grep -c "granite4.2:8b" "$p")" -eq 1 ]' "old-form suggestion not repeated"
check '! grep -qE "^REVIEW\|" "$p"' "no unreviewed live row"
expect 'qwen3\.6: 2 new candidate\(s\)'
expect 'Tags page unavailable for granite4\.2; probed common sizes instead\.'
printf '%s\n' 125b-a6b-bf16 125b-a6b-mlx-bf16 125b-a6b-nvfp4 125b-a6b-q4_K_M 125b-a6b-q8_0 125b-mlx \
  | sed 's#.*#<a href="/library/qwen3.6:&">#' > "$PG/qwen3.6.tags.html"
export FAKE_LIVE="llama3.3:70b qwen3.6:35b-a3b granite4.2:3b qwen3.6:125b-a6b-q4_K_M qwen3.6:125b-a6b-bf16"
export FAKE_SIZES="qwen3.6:125b-a6b-q4_K_M=120058267927"
out="$(refresh "$R" --refresh-catalog)"
check 'grep -qF "# REVIEW: 192|qwen3.6:125b-a6b-q4_K_M|120.1|moe|daily|" "$p"' "builds-only family yields q4_K_M, ARCH moe"
check '! grep -qF "qwen3.6:125b-a6b-bf16" "$p"' "other builds not suggested"

# Independent review, 2026-11-28: an alias of a PENDING suggestion was
# suggested again on the next refresh. A latest-only page is not unavailable.
label="refresh 1.2.0: later runs skip aliases of pending suggestions; latest-only page"
R="$T/refresh8"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pages8"; mkdir -p "$PG"
printf '%s\n' '# Last-Updated: 2026-01-01' '4|granite4.2:3b|2.2|dense|light|yes|light' '16|qwen3.6:9b|6|dense|daily|yes|x' > "$c"
for x in 35b 35b-a3b 26b-a4b-it-qat latest; do printf '<a href="/library/qwen3.6:%s">\n' "$x"; done > "$PG/qwen3.6.tags.html"
printf '<a href="/library/granite4.2:latest">\n' > "$PG/granite4.2.tags.html"
export FAKE_PAGES="$PG" FAKE_ALIAS="qwen3.6:35b=qwen3.6:35b-a3b"; unset FAKE_SIZES
export FAKE_LIVE="llama3.3:70b granite4.2:3b granite4.2:8b qwen3.6:9b qwen3.6:35b qwen3.6:35b-a3b qwen3.6:26b-a4b-it-qat"
out="$(refresh "$R" --refresh-catalog)"; p="$c.proposed"
check 'grep -qF "# REVIEW: 4|qwen3.6:35b-a3b|1.1|moe|daily|" "$p"' "new 35b-a3b-style tag suggested as moe"
check '! grep -qF "qwen3.6:26b-a4b-it-qat" "$p"' "it-qat build not suggested (1.4.0: qat is a build token)"
check '! grep -qF "qwen3.6:35b|" "$p"' "alias of a kept candidate skipped"
expect 'granite4\.2: 0 new candidate\(s\)'; reject 'Tags page unavailable for granite4\.2'
check '! grep -qF "granite4.2:8b" "$p"' "no size-probe fallback for a latest-only page"
mv "$p" "$c"; out="$(refresh "$R" --refresh-catalog)"
check '! grep -qF "qwen3.6:35b|" "$c.proposed"' "alias of a pending suggestion skipped"
check '[ "$(grep -c "qwen3.6:35b-a3b|" "$c.proposed")" -eq 1 ]' "pending suggestion not duplicated"
expect 'qwen3\.6: 0 new candidate\(s\)'
unset FAKE_ALIAS

# 1.3.0: every field filled in; --accept-new adds the catalogue's own
# families' new models as live rows (Chris, 2026-11-28).
label="refresh 1.3.0: every field filled (MIN_RAM, ARCH, ROLE, NOTES)"
R="$T/refresh9"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pages9"; mkdir -p "$PG"
printf '%s\n' '# Last-Updated: 2026-01-01' '16|qwen3.6:9b|6|dense|daily|yes|x' '24|devstral-small-2:24b|15|dense|coding|yes|x' '4|nomic-embed-text:v1|0.3|dense|light|yes|x' > "$c"
for x in 27b 35b-a3b 122b; do printf '<a href="/library/qwen3.6:%s">\n' "$x"; done > "$PG/qwen3.6.tags.html"
printf '<span class="inline-flex bg-indigo-50 px-2">vision</span><span class="inline-flex bg-indigo-50 px-2">tools</span><span class="inline-flex bg-indigo-50 px-2">thinking</span>\n' > "$PG/qwen3.6.html"
printf '<span class="hidden sm:block">arch</span><span class="text-neutral-400">qwen35</span>\n' > "$PG/qwen3.6:27b.html"
printf '<span class="hidden sm:block">arch</span>\n<span class="text-neutral-400">\n    qwen35moe\n  </span>\n' > "$PG/qwen3.6:122b.html"
printf '<a href="/library/devstral-small-2:123b">\n' > "$PG/devstral-small-2.tags.html"
printf '<span class="bg-indigo-50">vision</span>\n' > "$PG/devstral-small-2.html"
printf '<span class="bg-indigo-50">embedding</span>\n' > "$PG/nomic-embed-text.html"
printf '<a href="/library/nomic-embed-text:v2">\n' > "$PG/nomic-embed-text.tags.html"
export FAKE_PAGES="$PG"; unset FAKE_ALIAS
export FAKE_LIVE="llama3.3:70b qwen3.6:9b devstral-small-2:24b qwen3.6:27b qwen3.6:35b-a3b qwen3.6:122b devstral-small-2:123b nomic-embed-text:v1 nomic-embed-text:v2"
export FAKE_SIZES="qwen3.6:27b=17769076433 qwen3.6:122b=80999999500"
out="$(refresh "$R" --refresh-catalog)"; p="$c.proposed"; D="$(date +%Y-%m-%d)"
for line in \
  "# REVIEW: 32|qwen3.6:27b|17.8|dense|daily|yes|Auto-added $D by --refresh-catalog (arch qwen35; vision, tools, thinking). Edit freely." \
  "# REVIEW: 32|qwen3.6:27b|17.8|dense|vision|yes|Auto-added $D by --refresh-catalog (arch qwen35; vision, tools, thinking). Edit freely." \
  "# REVIEW: 32|qwen3.6:27b|17.8|dense|reasoning|yes|Auto-added $D by --refresh-catalog (arch qwen35; vision, tools, thinking). Edit freely." \
  "# REVIEW: 4|qwen3.6:35b-a3b|1.1|moe|daily|yes|Auto-added $D by --refresh-catalog (arch from tag; vision, tools, thinking). Edit freely." \
  "# REVIEW: 128|qwen3.6:122b|81.0|moe|daily|yes|Auto-added $D by --refresh-catalog (arch qwen35moe; vision, tools, thinking). Edit freely." \
  "# REVIEW: 4|devstral-small-2:123b|1.1|dense|coding|yes|Auto-added $D by --refresh-catalog (arch unknown; vision). Edit freely."; do
  LINE="$line"; check 'grep -qxF -- "$LINE" "$p"' "row: ${line:10:60}"
done
check '[ "$(grep -c "devstral-small-2:123b" "$p")" -eq 1 ]' "coder model gets the coding role only"
check '! grep -q "nomic-embed-text:v2" "$p"' "embedding family not suggested"
expect 'nomic-embed-text: embedding models, skipped'
check '! grep -qE "^[0-9]+\|qwen3\.6:(27b|35b-a3b|122b)\|" "$p"' "nothing live without --accept-new"

label="refresh 1.3.0: --accept-new adds own-family models live; discover finds stay comments"
R="$T/refresh10"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pages10"; mkdir -p "$PG"
printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' '16|qwen3.6:9b|6.6|dense|daily|yes|x' \
  '# REVIEW: REVIEW|qwen3.6:27b|REVIEW|REVIEW|REVIEW|yes|old all-REVIEW form' \
  '# REVIEW: REVIEW|qwen3.6:gone|REVIEW|REVIEW|REVIEW|yes|no longer published' \
  '# REVIEW: REVIEW|qwen3.6:70b|REVIEW|REVIEW|REVIEW|yes|pending, unsized' \
  '# REVIEW: REVIEW|qwen3.6:35b-a3b|REVIEW|REVIEW|REVIEW|yes|pending, dropped off the page' > "$c"
for x in 27b 70b 35b; do printf '<a href="/library/qwen3.6:%s">\n' "$x"; done > "$PG/qwen3.6.tags.html"
printf '<span class="bg-indigo-50">thinking</span>\n' > "$PG/qwen3.6.html"
printf '<a href="/library/flashy-next">\n<a href="/library/embedfam">\n' > "$PG/newest.html"
printf '<a href="/library/flashy-next:125b-a6b-q4_K_M">\n' > "$PG/flashy-next.tags.html"
printf '<a href="/library/embedfam:1b">\n' > "$PG/embedfam.tags.html"
printf '<span class="bg-indigo-50">embedding</span>\n' > "$PG/embedfam.html"
export FAKE_PAGES="$PG" FAKE_NOSIZE="qwen3.6:70b" FAKE_ALIAS="qwen3.6:35b=qwen3.6:35b-a3b"
export FAKE_LIVE="llama3.3:70b qwen3.6:9b qwen3.6:27b qwen3.6:70b qwen3.6:35b qwen3.6:35b-a3b flashy-next:125b-a6b-q4_K_M embedfam:1b"
export FAKE_SIZES="qwen3.6:27b=17769076433 flashy-next:125b-a6b-q4_K_M=120058267927"
out="$(refresh "$R" --refresh-catalog --discover --accept-new)"; p="$c.proposed"; D="$(date +%Y-%m-%d)"
check 'grep -qxF "# --- Added by --accept-new on $D: generated rows, edit freely ---" "$p"' "accept header"
check 'grep -qxF "32|qwen3.6:27b|17.8|dense|daily|yes|Auto-added $D by --refresh-catalog (arch unknown; thinking). Edit freely." "$p"' "daily row live"
check 'grep -qxF "32|qwen3.6:27b|17.8|dense|reasoning|yes|Auto-added $D by --refresh-catalog (arch unknown; thinking). Edit freely." "$p"' "reasoning row live"
check '! grep -q "^# REVIEW: [^|]*|qwen3\.6:27b|" "$p"' "pending line for an accepted tag removed"
check 'grep -q "^# REVIEW: REVIEW|qwen3\.6:gone|" "$p"' "a pending tag that failed vetting keeps its comment"
check 'grep -qxF "# REVIEW: REVIEW|qwen3.6:70b|REVIEW|REVIEW|REVIEW|yes|pending, unsized" "$p"' "a pending unsized tag keeps its comment"
check '[ "$(grep -c "qwen3\.6:70b|" "$p")" -eq 1 ]' "no comment pile-up for a pending tag that can't be accepted"
check '! grep -q "qwen3\.6:35b|" "$p"' "alias of a pending tag not accepted or suggested"
check 'grep -q "^# REVIEW: REVIEW|qwen3\.6:35b-a3b|" "$p"' "pending tag off the page keeps its comment"
check '! grep -q "^[0-9]*|qwen3\.6:70b|" "$p"' "unknown-size row not live"
check 'grep -q "^# REVIEW: 192|flashy-next:125b-a6b-q4_K_M|" "$p"' "discover find stays a comment"
check '! grep -q "^[0-9]*|flashy-next" "$p"' "discover find not live"
check '! grep -q embedfam "$p"' "embedding family skipped"
out="$(printf 'y\n' | refresh "$R" --refresh-catalog-apply --accept-new)"
check 'grep -q "^32|qwen3\.6:27b|17\.8|dense|daily|" "$c"' "apply adds the live row"
# A 24 GB NVIDIA card sizes the picks (a CPU's dense cap would rule out 17.8 GB).
out="$(FAKE_NVSMI="NVIDIA GeForce RTX 4090, 24564" LLMSTACK_ROOT="$(hw nv24)" LLMSTACK_CONFIG_DIR="$R" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect 'daily: +qwen3\.6:27b'; expect 'reasoning: +qwen3\.6:27b'
# A family page that can't be read: daily only, "capabilities unknown", nothing live.
R2="$T/refresh11"; mkdir -p "$R2"; c2="$R2/models.catalog"
printf '%s\n' '# Last-Updated: 2026-01-01' '16|qwen3.6:9b|6.6|dense|daily|yes|x' > "$c2"
rm -f "$PG/qwen3.6.html"
out="$(refresh "$R2" --refresh-catalog --accept-new)"
check 'grep -q "^# REVIEW: 32|qwen3\.6:27b|17\.8|dense|daily|yes|.*capabilities unknown" "$c2.proposed"' "unknown capabilities noted"
check '! grep -q "^[0-9]*|qwen3\.6:27b|" "$c2.proposed"' "a family with unknown capabilities gives no live rows"
unset FAKE_NOSIZE FAKE_SIZES FAKE_LIVE FAKE_PAGES FAKE_ALIAS

label="refresh 1.3.0: the MIN_RAM rule reproduces every built-in row; --accept-new needs a refresh mode"
run --recommend cpu64; F="$T/minram.sh"
{ grep -E '^(MIN_RAM_FIT_PCT|MIN_RAM_CLASSES)=' "$S"; sed -n '/^_min_ram_for() {/,/^}/p' "$S"; } > "$F"
# shellcheck disable=SC1090
. "$F"
while IFS='|' read -r m tag s _; do
  case "$m" in ''|'#'*) continue ;; esac
  GOT="$(_min_ram_for "$s")"; WANT="$m"; check '[ "$GOT" = "$WANT" ]' "$tag $s GB -> $m (rule gave $GOT)"
done < "$CFG/models.catalog"
check '[ "$(_min_ram_for REVIEW)" = REVIEW ] && [ "$(_min_ram_for 400)" = REVIEW ]' "MIN_RAM edge cases"
run --recommend cpu64 --accept-new
check "[ $RC -eq 1 ]" "--accept-new outside refresh exits 1"; expect 'accept-new works only with --refresh-catalog'

label="refresh 1.2.0: --discover reads the newest families, no :latest needed, limit 60"
R="$T/refresh7"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pages7"; mkdir -p "$PG"
printf '%s\n' '# Last-Updated: 2026-01-01' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' > "$c"
printf '<a href="/library/qwen3.6:35b-a3b">\n' > "$PG/qwen3.6.tags.html"
{ echo '<a href="/library/qwen3.6">'; echo '<a href="/library/flashy-next">'; echo '<a href="/library/flashy-next">'
  echo '<a href="/library/nopage">'
  for i in $(seq -w 1 70); do echo "<a href=\"/library/fam$i\">"; done; } > "$PG/newest.html"
printf '<a href="/library/flashy-next:125b-a6b-q4_K_M">\n<a href="/library/flashy-next:125b-mlx">\n' > "$PG/flashy-next.tags.html"
printf '<a href="/library/fam70:7b">\n' > "$PG/fam70.tags.html"
export FAKE_PAGES="$PG" FAKE_LIVE="llama3.3:70b qwen3.6:35b-a3b flashy-next:125b-a6b-q4_K_M fam70:7b"
export FAKE_SIZES="flashy-next:125b-a6b-q4_K_M=120058267927"; unset FAKE_ALIAS
out="$(refresh "$R" --refresh-catalog)"
check '! grep -q flashy-next "$c.proposed"' "no discovery without --discover"
out="$(refresh "$R" --refresh-catalog --discover)"
check 'grep -qF "# REVIEW: 192|flashy-next:125b-a6b-q4_K_M|120.1|moe|daily|" "$c.proposed"' "family without :latest suggested"
expect 'scanning the 60 newest library families'
expect 'nopage: tags page unavailable'
check '! grep -q fam70 "$c.proposed"' "stops at DISCOVER_NEWEST"
rm -f "$PG/newest.html"; out="$(refresh "$R" --refresh-catalog --discover)"
expect 'Could not fetch the library index; skipping discovery\.'
unset FAKE_LIVE FAKE_PAGES FAKE_SIZES

# ---------------------------------------------------------------------------
# 1.4.0 (deepthought, 2026-12-14): --accept-new had made live rows of int8
# builds, cloud tags, -it-qat duplicates and a -coding model with
# non-coding roles, and the hint offered --accept-new for --discover finds
# it can never adopt.
# ---------------------------------------------------------------------------
label="refresh 1.4.0: hosted and build tags give no candidate; other builds skipped; coding rule"
R="$T/refresh14a"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pages14a"; mkdir -p "$PG"
printf '%s\n' '# Last-Updated: 2026-01-01' '24|gemma4:26b-a4b-it-qat|16|moe|daily|yes|hand row' '16|qwen3.6:9b|6.6|dense|daily|yes|x' > "$c"
for x in 26b-a4b 26b-a4b-it-qat 12b 12b-it-qat 31b-cloud e4b-it latest; do printf '<a href="/library/gemma4:%s">\n' "$x"; done > "$PG/gemma4.tags.html"
for x in 35b-a3b-int8 35b-a3b-int4 27b-iq4_NL 27b-coding 27b 27b-instruct 40b-a2b-qat-int4 8b-f16 8b-fp8 cloud; do printf '<a href="/library/qwen3.6:%s">\n' "$x"; done > "$PG/qwen3.6.tags.html"
printf '<span class="bg-indigo-50">vision</span><span class="bg-indigo-50">thinking</span>\n' | tee "$PG/qwen3.6.html" > "$PG/gemma4.html"
export FAKE_PAGES="$PG"; unset FAKE_ALIAS FAKE_SIZES
export FAKE_LIVE="llama3.3:70b gemma4:26b-a4b-it-qat qwen3.6:9b gemma4:26b-a4b gemma4:12b gemma4:12b-it-qat gemma4:31b-cloud gemma4:e4b-it qwen3.6:35b-a3b-int8 qwen3.6:35b-a3b-int4 qwen3.6:27b-iq4_NL qwen3.6:27b-coding qwen3.6:27b qwen3.6:27b-instruct qwen3.6:40b-a2b-qat-int4 qwen3.6:8b-f16 qwen3.6:8b-fp8 qwen3.6:cloud"
out="$(refresh "$R" --refresh-catalog)"; p="$c.proposed"
check 'grep -qE "^# REVIEW: [0-9]+\|gemma4:12b\|" "$p"' "gemma4:12b suggested"
check 'grep -qE "^# REVIEW: [0-9]+\|gemma4:e4b-it\|" "$p"' "gemma4:e4b-it suggested"
check '! grep -qE "gemma4:26b-a4b\|" "$p"' "another build of a catalogue model skipped"
for x in 'gemma4:12b-it-qat' cloud int8 int4 iq4_NL f16 fp8; do check "! grep -qF '$x' \"\$p\"" "no $x"; done
check 'grep -qE "^# REVIEW: [0-9]+\|qwen3\.6:27b-instruct\|" "$p" && ! grep -qE "qwen3\.6:27b\|" "$p"' "longest first: 27b-instruct kept, 27b skipped"
check '[ "$(grep -c "qwen3\.6:27b-coding|" "$p")" -eq 1 ] && grep -qE "^# REVIEW: [0-9]+\|qwen3\.6:27b-coding\|[0-9.]+\|dense\|coding\|" "$p"' "-coding model: one coding row"
expect 'gemma4: 2 new candidate\(s\)'

label="refresh 1.4.0: generated rows and pending lines re-vetted; edited rows left alone"
R="$T/refresh14b"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pages14b"; mkdir -p "$PG"
g='Auto-added 2026-11-28 by --refresh-catalog (arch from tag; vision, thinking). Edit freely.'
printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' \
  '24|gemma4:26b-a4b-it-qat|16|moe|daily|yes|hand row' '32|qwen3.6:35b-a3b|23|moe|daily|yes|hand row' \
  '# --- Added by --accept-new on 2026-11-28: generated rows, edit freely ---' \
  "4|gemma4:31b-cloud|0.1|dense|daily|yes|$g" "64|qwen3.5:35b-a3b-int8|37.8|moe|daily|yes|$g" \
  "32|gemma4:26b-a4b|18.8|moe|daily|yes|$g" "16|gemma4:12b-it-qat|7.2|dense|daily|yes|$g" "16|gemma4:12b|7.6|dense|daily|yes|$g" \
  "32|qwen3.6:27b-coding|17.8|dense|daily|yes|$g" "32|qwen3.6:27b-coding|17.8|dense|vision|yes|$g" \
  '24|qwen3.5:27b-int4|16.1|dense|daily|yes|my own notes' \
  "# REVIEW: 4|kimi-k3:cloud|0.1|dense|daily|yes|$g" "# REVIEW: 32|flint:40b-a2b-qat-int4|22.6|moe|daily|yes|$g" \
  "# REVIEW: 48|flint:40b-a2b|22.9|moe|daily|yes|$g" "# REVIEW: 32|north-mini-code-1.0:q4_K_M|18.6|dense|daily|yes|$g" \
  "# REVIEW: 192|qwen3.8-flash-next:125b-a6b-q4_K_M|120.1|moe|daily|yes|$g" "192|flashy:125b-a6b-q4_K_M|120.1|moe|daily|yes|$g" \
  "16|gen:12b|7.6|dense|daily|yes|$g" "16|gen:12b-instruct|7.9|dense|daily|yes|$g" \
  "# REVIEW: 32|gemma4:26b-a4b|18.8|moe|vision|yes|$g" "# REVIEW: 16|gemma4:12b|7.6|dense|vision|yes|$g" \
  "48|allbad:27b-int8|29.6|dense|daily|yes|$g" > "$c"
printf '<a href="/library/qwen3.6:27b-coding">\n<a href="/library/qwen3.6:35b-a3b">\n' > "$PG/qwen3.6.tags.html"
printf '<span class="bg-indigo-50">vision</span><span class="bg-indigo-50">thinking</span>\n' > "$PG/qwen3.6.html"
for f in gemma4 qwen3.5; do printf '<a href="/library/%s:latest">\n' "$f" > "$PG/$f.tags.html"; printf '<span class="bg-indigo-50">tools</span>\n' > "$PG/$f.html"; done
printf '<a href="/library/gen:12b">\n<a href="/library/gen:12b-instruct">\n' > "$PG/gen.tags.html"; printf '<span class="bg-indigo-50">tools</span>\n' > "$PG/gen.html"
printf '<a href="/library/allbad:27b-int8">\n<a href="/library/allbad:27b">\n' > "$PG/allbad.tags.html"; printf '<span class="bg-indigo-50">tools</span>\n' > "$PG/allbad.html"
printf '<a href="/library/flashy:125b-a6b-q4_K_M">\n' > "$PG/flashy.tags.html"; printf '<span class="bg-indigo-50">tools</span>\n' > "$PG/flashy.html"
export FAKE_PAGES="$PG" FAKE_SIZES="qwen3.6:27b-coding=17769076433"
export FAKE_LIVE="llama3.3:70b gemma4:26b-a4b-it-qat qwen3.6:35b-a3b gemma4:12b qwen3.5:27b-int4 qwen3.6:27b-coding flashy:125b-a6b-q4_K_M gen:12b allbad:27b"
out="$(refresh "$R" --refresh-catalog --accept-new)"; p="$c.proposed"
has() { check "grep -qxF -- \"$1\" \"\$p\"" "line: ${1:0:90}"; }
has "# REJECTED (hosted on ollama.com, not local): 4|gemma4:31b-cloud|0.1|dense|daily|yes|$g"
has "# REJECTED (a build, not a separate model): 64|qwen3.5:35b-a3b-int8|37.8|moe|daily|yes|$g"
has "# REJECTED (another build of gemma4:26b-a4b-it-qat): 32|gemma4:26b-a4b|18.8|moe|daily|yes|$g"
has "# REJECTED (a build, not a separate model): 16|gemma4:12b-it-qat|7.2|dense|daily|yes|$g"
has "16|gemma4:12b|7.6|dense|daily|yes|$g"
has "# REJECTED (role daily does not fit this model): 32|qwen3.6:27b-coding|17.8|dense|daily|yes|$g"
has "# REJECTED (role vision does not fit this model): 32|qwen3.6:27b-coding|17.8|dense|vision|yes|$g"
has '24|qwen3.5:27b-int4|16.1|dense|daily|yes|my own notes'
has "# REVIEW: 48|flint:40b-a2b|22.9|moe|daily|yes|$g"
has "# REVIEW: 192|qwen3.8-flash-next:125b-a6b-q4_K_M|120.1|moe|daily|yes|$g"
has "192|flashy:125b-a6b-q4_K_M|120.1|moe|daily|yes|$g"
for x in kimi-k3 flint:40b-a2b-qat-int4 north-mini-code; do check "! grep -qF '$x' \"\$p\"" "suggestion $x dropped"; done
has "# REJECTED (another build of gen:12b): 16|gen:12b-instruct|7.9|dense|daily|yes|$g"
has "# REJECTED (a build, not a separate model): 48|allbad:27b-int8|29.6|dense|daily|yes|$g"
check '! grep -qE "^# REVIEW: [^|]*\|gemma4:(26b-a4b|12b)\|" "$p"' "REVIEW lines with a live row's key or tag dropped"
check 'grep -qE "^[0-9]+\|allbad:27b\|" "$p"' "a family whose rows were all rejected is still scanned"
check 'grep -qE "^32\|qwen3\.6:27b-coding\|17\.8\|dense\|coding\|yes\|Auto-added " "$p" && [ "$(grep -cE "^[0-9]+\|qwen3\.6:27b-coding\|" "$p")" -eq 1 ]' "coding model re-added as one live coding row"
expect '8 generated row\(s\) rejected, 5 suggestion line\(s\) dropped\.'
mkdir -p "$T/rv14"; cp "$p" "$T/rv14/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/rv14" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
# A dense 17.8 GB model is over cpu64's assumed dense cap (~4 GB), so only the daily pick is checked.
expect 'daily: +qwen3\.6:35b-a3b$'; reject 'int8'
mv "$p" "$c"; out="$(refresh "$R" --refresh-catalog --accept-new)"
expect '0 generated row\(s\) rejected, 0 suggestion line\(s\) dropped\.'
check '[ "$(grep -c "^# REJECTED" "$c.proposed")" -eq 8 ]' "second refresh changes nothing more"

label="refresh apply 1.4.0: nothing to change only offers to mark the catalogue reviewed"
R="$T/refresh14c"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pages14c"; mkdir -p "$PG"
printf '%s\n' '# Last-Updated: 2026-01-01' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' > "$c"
printf '<a href="/library/qwen3.6:latest">\n' > "$PG/qwen3.6.tags.html"
export FAKE_PAGES="$PG" FAKE_LIVE="llama3.3:70b qwen3.6:35b-a3b"; unset FAKE_SIZES
out="$(printf 'n\n' | refresh "$R" --refresh-catalog-apply)"
expect 'No changes: the proposal matches your catalogue\.'; expect 'Mark the catalogue as reviewed today \(sets Last-Updated\)\?'
reject 'Replace the live catalogue'
check 'grep -qx "# Last-Updated: 2026-01-01" "$c"' "date unchanged on no"
check '[ ! -f "$c.proposed" ]' "no proposal left behind"
out="$(printf 'y\n' | refresh "$R" --refresh-catalog-apply)"
check 'grep -qx "# Last-Updated: $(date +%Y-%m-%d)" "$c"' "date set on yes"
check 'ls "$c".backup-* >/dev/null 2>&1' "backup kept"
check 'grep -qx "32|qwen3.6:35b-a3b|23|moe|daily|yes|kept" "$c"' "rows unchanged"

label="--adopt 1.4.0: named suggestions go live; any refusal changes nothing"
R="$T/adopt14"; mkdir -p "$R"; c="$R/models.catalog"
g='Auto-added 2026-12-14 by --refresh-catalog (arch from tag; vision, tools, thinking). Edit freely.'
printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' \
  '4|granite4.2:3b|2.2|dense|light|yes|light' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' \
  "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|daily|yes|$g" "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|vision|yes|$g" \
  "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|reasoning|yes|$g" "# REVIEW: 48|flint:40b-a2b|22.9|moe|daily|yes|$g" \
  "# REVIEW: 4|kimi-k3:cloud|0.1|dense|daily|yes|$g" '# REVIEW: REVIEW|granite4.2:8b|REVIEW|REVIEW|REVIEW|yes|old' \
  "# REVIEW: 16|gemma4:12b-it-qat|7.2|dense|daily|yes|$g" "# REVIEW: 32|qwen3.6:35b-a3b|23|moe|vision|yes|$g" \
  "# REVIEW: 8|kev:4b-q4_K_M|2.8|dense|daily|yes|$g" > "$c"
cp "$c" "$T/adopt14.before"
adopt() { RC=0; out="$(printf '%s\n' "$1" | LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$R" PATH="$T/bin:$PATH" "$S" "${@:2}" 2>&1)" || RC=$?; }
for pair in 'nope:1b|not a pending suggestion' 'kimi-k3:cloud|hosted on ollama.com, not local' 'granite4.2:8b|has unfilled fields' \
            'gemma4:12b-it-qat|a build, not a separate model' 'qwen3.6:35b-a3b|already in the catalogue'; do
  tg="${pair%%|*}"; why="${pair#*|}"; adopt y --adopt "$tg"
  check "[ $RC -eq 1 ]" "$tg refused (exit 1)"; check "printf '%s\n' \"\$out\" | grep -qF '  $tg: $why'" "$tg: $why"
  check 'cmp -s "$c" "$T/adopt14.before"' "$tg: catalogue unchanged"
done
adopt y --adopt qwen4:35b-a3b,nope:1b; check "[ $RC -eq 1 ]" "mixed list exits 1"; check 'cmp -s "$c" "$T/adopt14.before"' "mixed list changes nothing"
adopt n --adopt qwen4:35b-a3b; check "[ $RC -eq 0 ]" "no exits 0"; check 'cmp -s "$c" "$T/adopt14.before"' "no changes nothing"
bad "adopt without a tag" 'adopt needs a tag' --adopt
adopt y --adopt qwen4:35b-a3b --adopt flint:40b-a2b,kev:4b-q4_K_M; check "[ $RC -eq 0 ]" "yes exits 0"
D="$(date +%Y-%m-%d)"
check 'grep -qx "# --- Adopted by --adopt on $D ---" "$c"' "adopt header"
for r in daily vision reasoning; do check "grep -qxF \"48|qwen4:35b-a3b|37.0|moe|$r|yes|\$g\" \"\$c\"" "qwen4 $r live"; done
check 'grep -qxF "48|flint:40b-a2b|22.9|moe|daily|yes|$g" "$c"' "flint live"
check 'grep -qxF "8|kev:4b-q4_K_M|2.8|dense|daily|yes|$g" "$c"' "builds-only q4_K_M tag adopted"
check '! grep -qE "^# REVIEW: [^|]*\|(qwen4:35b-a3b|flint:40b-a2b)\|" "$c"' "adopted REVIEW lines removed"
check 'grep -q "^# REVIEW: 4|kimi-k3:cloud|" "$c"' "other suggestions kept"
check 'grep -qx "# Last-Updated: $D" "$c"' "date set"
expect '^Picks on this machine:'; expect '^  daily: +qwen3\.6:35b-a3b -> qwen4:35b-a3b$'; expect '^  light: +granite4\.2:3b \(unchanged\)$'
expect 'Run llmstack-ubuntu\.sh --sync-models to pull the new picks\.'
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$R" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect 'daily: +qwen4:35b-a3b$'
unset FAKE_LIVE FAKE_PAGES FAKE_SIZES

label="refresh 1.4.0 (independent review): key seeds, absent tags, padded and empty --adopt, missing date, no final newline"
R="$T/review14"; mkdir -p "$R"; c="$R/models.catalog"; PG="$T/pagesrv"; mkdir -p "$PG"; export FAKE_PAGES="$PG"; unset FAKE_SIZES FAKE_ALIAS
printf '%s\n' '# Last-Updated: 2026-01-01' '16|qwen3.6:9b|6.6|dense|daily|yes|x' '# REVIEW: 24|qwen3.6:27b|17.8|dense|daily|yes|pending' > "$c"
printf '<a href="/library/qwen3.6:27b">\n<a href="/library/qwen3.6:27b-instruct">\n' > "$PG/qwen3.6.tags.html"; printf '<span class="bg-indigo-50">tools</span>\n' > "$PG/qwen3.6.html"
export FAKE_LIVE="llama3.3:70b qwen3.6:9b qwen3.6:27b qwen3.6:27b-instruct"
out="$(refresh "$R" --refresh-catalog --accept-new)"; p="$c.proposed"
check 'grep -qE "^[0-9]+\|qwen3\.6:27b\|" "$p" && ! grep -q "qwen3\.6:27b-instruct" "$p"' "pending 27b accepted, its longer build skipped"
mv "$p" "$c"; out="$(refresh "$R" --refresh-catalog --accept-new)"
expect '0 generated row\(s\) rejected, 0 suggestion line\(s\) dropped\.'
g='Auto-added 2026-11-28 by --refresh-catalog (arch from tag; vision). Edit freely.'
printf '%s\n' '# Last-Updated: 2026-01-01' '16|qwen3.6:9b|6.6|dense|daily|yes|x' "32|qwen3.6:27b-coding|17.8|dense|daily|yes|$g" > "$c"
printf '<a href="/library/qwen3.6:27b-coding">\n' > "$PG/qwen3.6.tags.html"; export FAKE_LIVE="llama3.3:70b qwen3.6:9b qwen3.6:27b-coding"
out="$(refresh "$R" --refresh-catalog)"; p="$c.proposed"
check 'grep -qE "^# REVIEW: [0-9]+\|qwen3\.6:27b-coding\|[0-9.]+\|dense\|coding\|" "$p"' "absent coding model re-suggested as coding without --accept-new"
printf '%s\n' '# Last-Updated: 2026-01-01' '16|qwen3.6:9b|6.6|dense|daily|yes|x' '# REVIEW: 48 | qwen4:35b-a3b | 37.0 | moe | daily | yes | x' > "$c"
out="$(printf 'y\n' | refresh "$R" --adopt qwen4:35b-a3b)"; rc=$?
check "[ $rc -eq 0 ] && grep -qE '^48 \| qwen4:35b-a3b \|' \"\$c\"" "padded REVIEW line adopted"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$R" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"; expect 'daily: +qwen4:35b-a3b$'
cp "$c" "$T/pad.before"; out="$(printf 'y\n' | refresh "$R" --adopt ,)"; rc=$?
check "[ $rc -eq 1 ]" "comma-only --adopt exits 1"; expect 'adopt needs a tag'; check 'cmp -s "$c" "$T/pad.before"' "comma-only --adopt changes nothing"
printf '%s\n' '16|qwen3.6:9b|6.6|dense|daily|yes|x' '# REVIEW: 48|qwen4:35b-a3b|37.0|moe|daily|yes|x' > "$c"
out="$(printf 'y\n' | refresh "$R" --adopt qwen4:35b-a3b)"
check '[ "$(head -n 1 "$c")" = "# Last-Updated: $(date +%Y-%m-%d)" ]' "missing Last-Updated line added"
printf '%s\n%s' '# Last-Updated: 2026-01-01' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' > "$c"
printf '<a href="/library/qwen3.6:latest">\n' > "$PG/qwen3.6.tags.html"; export FAKE_LIVE="llama3.3:70b qwen3.6:35b-a3b"
out="$(printf 'n\n' | refresh "$R" --refresh-catalog-apply)"
expect 'No changes: the proposal matches your catalogue\.'
printf '%s\n' '# Last-Updated: 2026-01-01' '16|qwen3.6:9b|6.6|dense|daily|yes|x' '# REVIEW: 24|qwen3.6:27b|17.8|dense|daily|yes|p' \
  '# REVIEW: 24|qwen3.6:27b-instruct|17.9|dense|daily|yes|p' '# REVIEW: 4 | qwen3.6:14b | 9.0 | dense | daily | yes | padded' > "$c"
printf '<a href="/library/qwen3.6:27b">\n<a href="/library/qwen3.6:27b-instruct">\n<a href="/library/qwen3.6:14b">\n' > "$PG/qwen3.6.tags.html"
export FAKE_LIVE="llama3.3:70b qwen3.6:9b qwen3.6:27b qwen3.6:27b-instruct qwen3.6:14b"
out="$(refresh "$R" --refresh-catalog --accept-new)"; p="$c.proposed"
check 'grep -qE "^[0-9]+\|qwen3\.6:27b\|" "$p" && ! grep -qE "^[0-9]+\|qwen3\.6:27b-instruct\|" "$p"' "two pending builds: the first is accepted, not neither"
check 'grep -qE "^[0-9]+\|qwen3\.6:14b\|" "$p" && ! grep -q "^# REVIEW: .*qwen3\.6:14b" "$p"' "padded pending line removed when its tag is accepted"
mv "$p" "$c"; out="$(refresh "$R" --refresh-catalog --accept-new)"
check '! grep -q "qwen3\.6:27b-instruct" "$c.proposed"' "the other build's REVIEW line dropped next run"
unset FAKE_LIVE FAKE_PAGES

label="--adopt-fitting 1.5.0: adopts exactly what fits and --adopt would take; prints pick changes"
R="$T/fit15"; mkdir -p "$R"; c="$R/models.catalog"
g='Auto-added 2026-12-14 by --refresh-catalog (arch from tag; tools). Edit freely.'
printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' '4|granite4.2:3b|2.2|dense|light|yes|light' '32|qwen3.6:35b-a3b|23|moe|daily|yes|kept' \
  "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|daily|yes|$g" "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|vision|yes|$g" "# REVIEW: 48|qwen4:35b-a3b|37.0|moe|reasoning|yes|$g" \
  "# REVIEW: 48|bigdense:27b|29.6|dense|daily|yes|$g" '# REVIEW: REVIEW|unfilled:9b|5.0|REVIEW|REVIEW|yes|x' \
  "# REVIEW: 4|kimi-k3:cloud|0.1|dense|daily|yes|$g" "# REVIEW: 192|huge:200b-a10b|120.0|moe|daily|yes|$g" \
  "# REVIEW: 8|small:8b-a1b|5.0|moe|coding|yes|$g" "# REVIEW: 32|qwen3.6:35b-a3b|23|moe|vision|yes|$g" \
  "# REVIEW: 16|part:9b-a1b|6.0|moe|daily|yes|$g" '# REVIEW: REVIEW|part:9b-a1b|6.0|moe|vision|yes|x' > "$c"
cp "$c" "$T/fit.before"
fit() { RC=0; out="$(printf '%s\n' "$1" | LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$R" PATH="$T/bin:$PATH" "$S" "${@:2}" 2>&1)" || RC=$?; }
fit n --adopt-fitting; check "[ $RC -eq 0 ]" "no exits 0"
expect '^These 2 model\(s\) fit this machine:$'
expect '^  qwen4:35b-a3b \(37\.0 GB, moe, daily, vision, reasoning\)$'; expect '^  small:8b-a1b \(5\.0 GB, moe, coding\)$'
reject 'bigdense|unfilled|kimi|huge|part:9b|^  qwen3\.6:35b-a3b \('
check 'cmp -s "$c" "$T/fit.before"' "no changes nothing"
fit y --adopt-fitting; check "[ $RC -eq 0 ]" "yes exits 0"
D="$(date +%Y-%m-%d)"
check 'grep -qx "# --- Adopted by --adopt-fitting on $D ---" "$c"' "adopt-fitting header"
for r in daily vision reasoning; do check "grep -qxF \"48|qwen4:35b-a3b|37.0|moe|$r|yes|\$g\" \"\$c\"" "qwen4 $r live"; done
check 'grep -qxF "8|small:8b-a1b|5.0|moe|coding|yes|$g" "$c"' "small live"
for t in bigdense:27b unfilled:9b kimi-k3:cloud huge:200b-a10b; do check "grep -q \"^# REVIEW: [^|]*|$t|\" \"\$c\"" "$t still pending"; done
expect '^  daily: +qwen3\.6:35b-a3b -> qwen4:35b-a3b$'; expect '^  coding: +\(none\) -> small:8b-a1b$'; expect '^  light: +granite4\.2:3b \(unchanged\)$'
expect 'Run llmstack-ubuntu\.sh --sync-models to pull the new picks\.'
check 'grep -qx "# Last-Updated: $D" "$c"' "Last-Updated set by --adopt-fitting"
check 'ls "$c".backup-* >/dev/null 2>&1' "backup kept by --adopt-fitting"
cp "$c" "$T/fit.after"
fit n --recommend; check '! printf "%s\n" "$out" | grep "Would fit this machine" | grep -qE "kimi|part:9b|qwen3\.6:35b-a3b"' "Would fit leaves out what --adopt refuses"
fit y --adopt-fitting; check "[ $RC -eq 0 ]" "nothing to adopt exits 0"
expect '^No pending suggestion fits this machine; nothing to adopt\.$'; check 'cmp -s "$c" "$T/fit.after"' "nothing changes"
printf '%s\n' "# REVIEW: 16|tiny:3b|2.0|dense|light|yes|$g" >> "$c"
fit y --adopt tiny:3b; expect '^No pick changed\.$'
cp "$c" "$T/fit.combo"
fit y --adopt part:9b-a1b --adopt-fitting; check "[ $RC -eq 1 ]" "--adopt + --adopt-fitting exits 1"; expect 'Choose one mode'
fit y --adopt-fitting --recommend; check "[ $RC -eq 1 ]" "--adopt-fitting + --recommend exits 1"
check 'cmp -s "$c" "$T/fit.combo"' "combined modes change nothing"
fit y --adopt-fitting --version; check "[ $RC -eq 1 ]" "--adopt-fitting + --version exits 1 (as on Windows)"
fit y --model --status --adopt-fitting; check "[ $RC -eq 0 ]" "an option value that looks like a mode is not counted"

label="pending suggestions: --recommend and --sync-models report them"
run --recommend cpu64; PC="$T/pending.catalog"; cp "$CFG/models.catalog" "$PC"
mkdir -p "$T/pend0"; cp "$PC" "$T/pend0/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/pend0" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
reject 'await review'
printf '%s\n' '# REVIEW: REVIEW|qwen3.6:27b|17.8|REVIEW|REVIEW|yes|x' \
  '# REVIEW: REVIEW|qwen3.8-flash-next:125b-a6b-q4_K_M|120.1|moe|REVIEW|yes|x' \
  '# REVIEW: REVIEW|granite4.2:8b|REVIEW|REVIEW|REVIEW|yes|x' \
  '# REVIEW: 16|qwen3.5:9b-x|6.6|moe|daily|yes|x' \
  '# REVIEW: 32|qwen3.6:27b|17.8|dense|vision|yes|x' \
  '# REVIEW: 128|bigram:1b|1.1|dense|daily|yes|x' \
  '# REVIEW: REVIEW|unfilled:9b|5.0|REVIEW|REVIEW|yes|x' \
  '# REVIEW: 48|bigdense:27b|29.6|dense|daily|yes|x' >> "$PC"
mkdir -p "$T/pend1"; cp "$PC" "$T/pend1/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/pend1" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect '^7 suggested model\(s\) in the catalogue await review \(# REVIEW: lines\)\. They are never picked until reviewed\.$'
expect '^  Would fit this machine: qwen3\.5:9b-x \(6\.6 GB\)$'
expect "^  To adopt one: run llmstack-ubuntu\.sh --adopt <tag>, or delete the leading \"# REVIEW: \" from its rows in $T/pend1/models\.catalog\.$"
expect '^  3 of them are from families already in your catalogue: llmstack-ubuntu\.sh --refresh-catalog-apply --accept-new adopts those\.$'
reject 'To adopt them: run .*--accept-new'
expect '^  To adopt every one that would fit: run llmstack-ubuntu\.sh --adopt-fitting\.$'
# 1.4.0: a dense row over the dense cap (~4 GB assumed on cpu64) can't be picked, so it doesn't "fit".
expect 'Dense model cap'; reject 'bigdense'; reject 'unfilled:9b'
out="$(LLMSTACK_ROOT="$(hw vm7)" LLMSTACK_CONFIG_DIR="$T/pend1" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect '^7 suggested model'; reject 'Would fit this machine'; reject 'adopt-fitting'
# 1.5.1: with nothing fitting, the report says why and offers no adopt hint (deepthought, 2026-12-14).
expect '^  None of them fits this machine: 4 are not filled in, 3 need more memory\.$'
expect '^  Nothing to do: they stay in the catalogue as comments\.$'
reject 'To adopt one'; reject 'accept-new'
label="pending suggestions 1.5.1: none fits, every reason"
mkdir -p "$T/pend3"; printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' '4|granite4.2:3b|2.2|dense|light|yes|x' \
  '# REVIEW: 128|nemotron-3.5-super:120b-a12b|90.2|moe|daily|yes|x' '# REVIEW: 128|nemotron-3.5-super:120b-a12b|90.2|moe|vision|yes|x' \
  '# REVIEW: 192|qwen3.8-flash-next:125b-a6b-q4_K_M|120.1|moe|daily|yes|x' '# REVIEW: 64|overbudget:70b|60.0|moe|daily|yes|x' \
  '# REVIEW: 64|densey:27b|17.8|dense|daily|yes|x' '# REVIEW: 128|granite4.2:3b|2.2|dense|daily|yes|x' \
  '# REVIEW: 64|cloudy:1t-cloud|1.0|moe|daily|yes|x' '# REVIEW: 32|half:27b|17.8|moe|daily|yes|x' '# REVIEW: REVIEW|half:27b|17.8|moe|REVIEW|yes|x' > "$T/pend3/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/pend3" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect '^7 suggested model'
expect "^  None of them fits this machine: 2 can't be adopted, 1 is not filled in, 2 need more memory, 1 is over the model budget, 1 is dense and over the dense cap\.$"
reject 'To adopt'
# Independent review: refused before unfilled, budget before the dense cap, the first line decides, a build is refused.
mkdir -p "$T/pend5"; printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' '4|granite4.2:3b|2.2|dense|light|yes|x' \
  '# REVIEW: REVIEW|granite4.2:3b|2.2|dense|REVIEW|yes|x' '# REVIEW: 128|x:9b-int8|5.0|moe|daily|yes|x' '# REVIEW: 64|bigd:60b|60.0|dense|daily|yes|x' \
  '# REVIEW: 128|tworow:70b|50.0|moe|daily|yes|x' '# REVIEW: 64|tworow:70b|50.0|moe|vision|yes|x' '# REVIEW: 64|overb:70b|50.0|moe|daily|yes|x' > "$T/pend5/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/pend5" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect '^5 suggested model'
expect "^  None of them fits this machine: 2 can't be adopted, 1 needs more memory, 2 are over the model budget\\.$"
mkdir -p "$T/pend4"; printf '%s\n' '4|granite4.2:3b|2.2|dense|light|yes|x' '# REVIEW: 128|nemotron-3.5-super:120b-a12b|90.2|moe|daily|yes|x' > "$T/pend4/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/pend4" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect '^  None of them fits this machine: 1 needs more memory\.$'
clear_fakes; export FAKE_LIVE="llama3.3:70b"
sync 'n n n n n n n n' "$PC"
check "[ $SYNC_RC -eq 0 ]" "sync exits 0"
expect '^7 suggested model'; expect '^  Would fit this machine: qwen3\.5:9b-x \(6\.6 GB\)$'
label="pending suggestions 1.4.0: discover finds only -> --adopt, no --accept-new"
mkdir -p "$T/pend2"; printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' '32|qwen3.6:35b-a3b|23|moe|daily|yes|x' \
  '# REVIEW: 48|qwen4:35b-a3b|37.0|moe|daily|yes|x' > "$T/pend2/models.catalog"
out="$(LLMSTACK_ROOT="$(hw cpu64)" LLMSTACK_CONFIG_DIR="$T/pend2" PATH="$T/bin:$PATH" "$S" --recommend 2>&1)"
expect '^1 suggested model'; expect 'run llmstack-ubuntu\.sh --adopt <tag>'; reject 'accept-new'
clear_fakes
label="pending suggestions: reported when nothing in the catalogue fits"
printf '%s\n' '# Last-Updated: 2026-01-01' '# Catalogue-Generation: 3.4.0' '256|huge:400b|300|dense|daily|yes|x' \
  '# REVIEW: REVIEW|qwen3.6:27b|17.8|REVIEW|REVIEW|yes|x' > "$T/nofit.catalog"
clear_fakes; sync 'n' "$T/nofit.catalog"
check "[ $SYNC_RC -eq 0 ]" "sync exits 0"
expect 'Nothing in the catalogue fits this machine'; expect '^1 suggested model'
expect '^  None of them fits this machine: 1 is not filled in\.$'; reject 'To adopt one'
clear_fakes

# ===========================================================================
# Status
# ===========================================================================
label="status with nothing running"
out="$(LLMSTACK_CONFIG_DIR="$T/nostatus" PATH="$T/deadcurl:$T/bin:$PATH" "$S" --status 2>&1)"; rc=$?
check "[ $rc -eq 0 ]" "exits 0"
expect 'Ollama +\(:11434\) +DOWN'; expect 'Open WebUI +\(:8080\) +DOWN +container'; expect 'SearXNG +\(local\) +DOWN'
label="status reads the config"
mkdir -p "$T/stcfg"; printf 'WEBUI_RUNTIME="venv"\nWEBUI_PORT="3000"\nSEARXNG_MODE="remote"\nSEARXNG_URL="http://10.0.0.5:8899"\n' > "$T/stcfg/config"
out="$(LLMSTACK_CONFIG_DIR="$T/stcfg" PATH="$T/deadcurl:$T/bin:$PATH" "$S" --status 2>&1)"
expect 'Open WebUI +\(:3000\) +DOWN +systemd'; expect 'SearXNG +\(remote\) +DOWN +http://10\.0\.0\.5:8899'

# ===========================================================================
printf '\n%d passed, %d failed\n' "$PASSES" "$FAILS"
[ "$FAILS" -eq 0 ]
