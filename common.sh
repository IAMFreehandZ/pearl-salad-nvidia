#!/bin/sh
# Shared functions for the Pearl (PRL, pearlhash) SaladCloud images.
# Sourced by entrypoint.sh (production) and bench.sh (benchmark image) so the
# two can't drift apart in miner flags, pool selection or share detection.
#
# Vendor-specific bits (GPU readiness check, krig backend flag, WildRig
# OpenCL platform) key off MINER_VENDOR, which the Dockerfile sets to
# "amd" or "nvidia".
#
# Do NOT export LD_LIBRARY_PATH or PYTHONPATH anywhere - Salad injects them.

# MINER_VENDOR is set by detect_vendor at start (entrypoint.sh / bench.sh):
# GPU_VENDOR=nvidia|amd if given, else what the container can see. The
# Dockerfile leaves it unset; a value already in the environment is only the
# fallback when detection finds no GPU at all.
MINER_VENDOR="${MINER_VENDOR:-}"

# Sets MINER_VENDOR to nvidia or amd and logs why.
#   GPU_VENDOR   nvidia | amd: use this vendor, no detection
# NVIDIA: nvidia-smi lists a card (the NVIDIA container toolkit injects it).
# AMD: /dev/kfd plus a /dev/dri render node, rocminfo or rocm-smi lists a gfx
# target, Salad's AMD runtime markers (HSA_ENABLE_DXG_DETECTION or
# /opt/rocm-host/lib/librocdxg*), or a PCI device with vendor 0x1002 in sysfs.
# If both are seen, NVIDIA wins and the log says so. If neither is seen, an
# inherited MINER_VENDOR is kept, else nvidia, and gpu_check's own checks decide.
detect_vendor() {
  case "${GPU_VENDOR:-}" in
    nvidia|amd)
      MINER_VENDOR="$GPU_VENDOR"
      echo "=== GPU vendor: $MINER_VENDOR (GPU_VENDOR=$GPU_VENDOR) ==="
      return 0 ;;
    '') ;;
    *) echo "=== GPU_VENDOR='$GPU_VENDOR' is not nvidia or amd - ignoring it and detecting ===" ;;
  esac
  _nv=0; _nv_why=""
  if command -v nvidia-smi >/dev/null 2>&1 || [ -x /usr/lib/wsl/lib/nvidia-smi ]; then
    _smi="$(command -v nvidia-smi 2>/dev/null || echo /usr/lib/wsl/lib/nvidia-smi)"
    if run_probe "$_smi" --query-gpu=name --format=csv,noheader && printf "%s\n" "$PROBE_OUT" | grep -qi 'nvidia\|geforce\|rtx\|gtx'; then
      _nv=1; _nv_why="nvidia-smi lists $(printf "%s\n" "$PROBE_OUT" | head -1)"
    fi
  fi
  _amd=0; _amd_why=""
  if [ -e /dev/kfd ] && ls /dev/dri/renderD* >/dev/null 2>&1; then
    _amd=1; _amd_why="/dev/kfd and /dev/dri render node present"
  fi
  if [ "$_amd" = 0 ]; then
    for _t in rocminfo rocm-smi; do
      _p="$(command -v "$_t" 2>/dev/null || true)"
      [ -z "$_p" ] && [ -x "/opt/rocm/bin/$_t" ] && _p="/opt/rocm/bin/$_t"
      [ -n "$_p" ] || continue
      if [ "$_t" = rocminfo ]; then run_probe "$_p"; else run_probe "$_p" --showproductname; fi
      if printf "%s\n" "$PROBE_OUT" | grep -qi 'gfx[0-9a-f]\{3\}'; then
        _amd=1; _amd_why="$_t lists $(printf "%s\n" "$PROBE_OUT" | grep -oi 'gfx[0-9a-f]*' | head -1)"
        break
      fi
    done
  fi
  if [ "$_amd" = 0 ] && { [ -n "${HSA_ENABLE_DXG_DETECTION:-}" ] || ls /opt/rocm-host/lib/librocdxg* >/dev/null 2>&1; }; then
    _amd=1; _amd_why="Salad AMD runtime markers present (HSA_ENABLE_DXG_DETECTION / librocdxg)"
  fi
  if [ "$_amd" = 0 ]; then
    for _v in /sys/bus/pci/devices/*/vendor; do
      [ -r "$_v" ] || continue
      if [ "$(cat "$_v")" = 0x1002 ]; then _amd=1; _amd_why="PCI device with vendor 0x1002 in sysfs"; break; fi
    done
  fi
  if [ "$_nv" = 1 ]; then
    MINER_VENDOR=nvidia
    if [ "$_amd" = 1 ]; then _both="; AMD also seen: $_amd_why"; else _both=""; fi
    echo "=== GPU vendor: nvidia ($_nv_why)$_both ==="
  elif [ "$_amd" = 1 ]; then
    MINER_VENDOR=amd
    echo "=== GPU vendor: amd ($_amd_why) ==="
  else
    MINER_VENDOR="${MINER_VENDOR:-nvidia}"
    echo "=== GPU vendor: no NVIDIA or AMD GPU detected - assuming $MINER_VENDOR; the GPU readiness check decides what to do ==="
  fi
}

# Where the miners live. Only overridden by local tests with fake miners.
MINER_ROOT="${MINER_ROOT:-/opt}"

# ---------------------------------------------------------------------------
# PID 1 plumbing
# ---------------------------------------------------------------------------
# These scripts run as PID 1. Without a trap, PID 1 ignores SIGTERM and a
# Salad stop/reallocation waits out the grace period and SIGKILLs everything.
cleanup() {
  echo "=== SIGTERM received - stopping miner ==="
  pkill -TERM -f "$MINER_ROOT/" 2>/dev/null
  # Post the log first: Salad's grace period after a stop can be short.
  ship_stop
  sleep 1
  pkill -KILL -f "$MINER_ROOT/" 2>/dev/null
  exit 0
}

# Interruptible sleep: a trap can't run while a foreground `sleep` is active,
# so background it and wait (wait IS interruptible).
isleep() { sleep "$1" & wait $! 2>/dev/null; }

# Stop one miner: TERM the miner processes, then KILL, then reap the tee
# pipeline. Killing the pipeline pid (tee) too means a miner that ignores
# signals still dies of SIGPIPE on its next line of output.
kill_miner() {
  name="$1"; pid="$2"
  pkill -TERM -f "$MINER_ROOT/$name/" 2>/dev/null
  sleep 3
  pkill -KILL -f "$MINER_ROOT/$name/" 2>/dev/null
  kill -TERM "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Log shipping: this container posts its own output to Axiom
# ---------------------------------------------------------------------------
# Salad's external-logging forwarder stopped delivering on 2026-09-25 while
# the containers themselves had working internet, so the container ships its
# own log. With AXIOM_TOKEN set, everything this script prints (its === lines
# and the miner's output) still goes to stdout for Salad's portal, and is also
# appended to $SHIP_LOG; a background loop posts the new lines every
# SHIP_INTERVAL seconds in the record shape Salad's forwarder used
# (@timestamp, log.message, resource.labels.*) plus via="container".
# A line's time is when it was posted (<= SHIP_INTERVAL late), with a
# per-line nanosecond step so the order within a post is kept.
# Shipping never stops mining: a failed post is retried on the next tick, a
# post Axiom rejects (4xx) is dropped, and past SHIP_MAX_BACKLOG unsent bytes
# the backlog is dropped.
#   LOG_SHIP          1 (default) | 0 = off even when AXIOM_TOKEN is set
#   AXIOM_TOKEN       Axiom ingest token (a Salad secret env var); unset = off
#   AXIOM_DATASET     default salad-prl
#   AXIOM_HOST        default us-east-1.aws.edge.axiom.co (the edge host serves
#                     /v1/ingest/<dataset>; api.axiom.co does not)
#   SHIP_INTERVAL     seconds between posts (default 10)
#   SHIP_MAX_BACKLOG  bytes (default 4000000)
SHIP_LOG="${SHIP_LOG:-/tmp/ship.log}"
SHIP_PID=""
ship_start() {
  if [ "${LOG_SHIP:-1}" = 0 ]; then echo "=== log shipping: off (LOG_SHIP=0) ==="; return 0; fi
  [ -n "${AXIOM_TOKEN:-}" ] || return 0
  _fifo="${SHIP_LOG}.fifo"
  rm -f "$_fifo" "$SHIP_LOG.pos"
  if ! mkfifo "$_fifo"; then echo "=== log shipping: mkfifo failed - off ==="; return 0; fi
  : > "$SHIP_LOG"
  # tee keeps the original stdout (Salad's log) and appends a copy to the
  # file (-a, so truncating the file after a post really frees the space).
  tee -a "$SHIP_LOG" < "$_fifo" &
  exec > "$_fifo" 2>&1
  rm -f "$_fifo"
  ship_loop &
  SHIP_PID=$!
  trap ship_stop EXIT
  echo "=== log shipping: on -> ${AXIOM_HOST:-us-east-1.aws.edge.axiom.co} dataset ${AXIOM_DATASET:-salad-prl} every ${SHIP_INTERVAL:-10}s (LOG_SHIP=0 turns it off) ==="
}

# Final post on the way out (SIGTERM or exit): at most ~5 s.
ship_stop() {
  [ -n "$SHIP_PID" ] || return 0
  kill -TERM "$SHIP_PID" 2>/dev/null
  _i=0
  while [ "$_i" -lt 10 ] && kill -0 "$SHIP_PID" 2>/dev/null; do sleep 0.5; _i=$((_i + 1)); done
  SHIP_PID=""
}

# Post now instead of at the next tick, and wait (up to 5 s) until the
# shipper reports everything written so far as posted. Used before a
# reallocation request, after which Salad stops the container quickly.
# $SHIP_LOG.pos holds the shipper's offset; it only drops (to 0) when the
# file was emptied, which happens only once everything was sent.
ship_flush() {
  [ -n "$SHIP_PID" ] || return 0
  _i=0
  while [ ! -f "$SHIP_LOG.pos" ] && [ "$_i" -lt 25 ]; do sleep 0.2; _i=$((_i + 1)); done
  [ -f "$SHIP_LOG.pos" ] || return 0
  sleep 0.2   # let tee write the line(s) just echoed
  _target=$(wc -c < "$SHIP_LOG" 2>/dev/null) || return 0
  _last=$(cat "$SHIP_LOG.pos" 2>/dev/null || echo 0)
  kill -USR1 "$SHIP_PID" 2>/dev/null || return 0
  _i=0
  while [ "$_i" -lt 25 ]; do
    _pos=$(cat "$SHIP_LOG.pos" 2>/dev/null || echo 0)
    if [ "$_pos" -ge "$_target" ] || [ "$_pos" -lt "$_last" ]; then return 0; fi
    sleep 0.2; _i=$((_i + 1))
    # Nudge again every second in case the signal was lost (an extra wake-up
    # only means one more, possibly empty, post).
    [ $((_i % 5)) = 0 ] && kill -USR1 "$SHIP_PID" 2>/dev/null
  done
}

ship_loop() {
  trap 'SHIP_STOPPING=1' TERM
  trap 'SHIP_NOW=1' USR1
  trap '' INT
  SHIP_STOPPING=0; SHIP_NOW=0; SHIP_OFF=0; SHIP_FAILS=0
  # The .pos file doubles as "USR1 handler installed": an USR1 before this
  # point would kill the loop (default action), so ship_flush waits for it.
  echo 0 > "$SHIP_LOG.pos"
  SHIP_URL="https://${AXIOM_HOST:-us-east-1.aws.edge.axiom.co}/v1/ingest/${AXIOM_DATASET:-salad-prl}"
  SHIP_LABELS="{\"container_group_name\":\"${SALAD_CONTAINER_GROUP_NAME:-}\",\"machine_id\":\"${SALAD_MACHINE_ID:-}\",\"instance_id\":\"${SALAD_INSTANCE_ID:-}\",\"organization_name\":\"${SALAD_ORGANIZATION_NAME:-}\",\"project_name\":\"${SALAD_PROJECT_NAME:-}\",\"image_version\":\"${IMAGE_VERSION:-unknown}\"}"
  while :; do
    # A USR1 that lands during a post sets SHIP_NOW, so the flush still
    # happens right after it instead of a tick later.
    if [ "$SHIP_STOPPING" != 1 ] && [ "$SHIP_NOW" != 1 ]; then isleep "${SHIP_INTERVAL:-10}"; fi
    SHIP_NOW=0
    ship_once
    echo "$SHIP_OFF" > "$SHIP_LOG.pos"
    # One more pass on the way out in case a post was cut short.
    if [ "$SHIP_STOPPING" = 1 ]; then ship_once; break; fi
  done
}

ship_once() {
  _size=$(wc -c < "$SHIP_LOG" 2>/dev/null) || return 0
  [ "$_size" -lt "$SHIP_OFF" ] && SHIP_OFF=0
  _pend=$((_size - SHIP_OFF))
  [ "$_pend" -gt 0 ] || return 0
  if [ "$_pend" -gt "${SHIP_MAX_BACKLOG:-4000000}" ]; then
    echo "=== log shipping: $_pend bytes unsent (Axiom unreachable?) - dropping them ==="
    SHIP_OFF=$_size
    return 0
  fi
  tail -c +$((SHIP_OFF + 1)) "$SHIP_LOG" | head -c 262144 > "$SHIP_LOG.chunk"
  # Whole lines only; a partial last line waits for the next tick (unless the
  # chunk is one giant line, which goes as is).
  _n=$(tr -dc '\n' < "$SHIP_LOG.chunk" | wc -c)
  if [ "$_n" -gt 0 ]; then head -n "$_n" "$SHIP_LOG.chunk" > "$SHIP_LOG.lines"
  elif [ "$(wc -c < "$SHIP_LOG.chunk")" -ge 262144 ]; then cp "$SHIP_LOG.chunk" "$SHIP_LOG.lines"
  else return 0; fi
  _bytes=$(wc -c < "$SHIP_LOG.lines")
  ship_json < "$SHIP_LOG.lines" > "$SHIP_LOG.json"
  _code=$(curl -s -o "$SHIP_LOG.resp" -w '%{http_code}' --max-time 20 -X POST "$SHIP_URL" \
    -H "Authorization: Bearer $AXIOM_TOKEN" -H 'Content-Type: application/json' \
    --data-binary @"$SHIP_LOG.json" 2>/dev/null)
  case "$_code" in
    2*) SHIP_OFF=$((SHIP_OFF + _bytes))
        if [ "$SHIP_FAILS" -gt 0 ]; then echo "=== log shipping: recovered after $SHIP_FAILS failed posts ==="; fi
        SHIP_FAILS=0 ;;
    4*) SHIP_OFF=$((SHIP_OFF + _bytes)); SHIP_FAILS=$((SHIP_FAILS + 1))
        if [ $((SHIP_FAILS % 60)) = 1 ]; then echo "=== log shipping: Axiom rejected a post (HTTP $_code: $(head -c 200 "$SHIP_LOG.resp")) - dropped; check AXIOM_TOKEN / AXIOM_DATASET ==="; fi ;;
    *)  SHIP_FAILS=$((SHIP_FAILS + 1))
        if [ $((SHIP_FAILS % 60)) = 1 ]; then echo "=== log shipping: post failed (HTTP ${_code:-none}) - retrying ==="; fi ;;
  esac
  # Everything sent and the file is past 1 MB: empty it. (Lines tee appends
  # between the size check and the truncation are lost; it is a microsecond.)
  if [ "$SHIP_OFF" -ge 1000000 ] && [ "$(wc -c < "$SHIP_LOG")" -eq "$SHIP_OFF" ]; then
    : > "$SHIP_LOG"; SHIP_OFF=0
  fi
}

# stdin lines -> JSON array of Axiom events. Control characters other than
# tab and ESC are removed, and bytes >= 0x80 too (one invalid UTF-8 byte
# would make Axiom reject the whole post; miner output is ASCII anyway).
ship_json() {
  _now=$(date -u +%Y-%m-%dT%H:%M:%S.%3N)
  # Escaping is done by GNU sed: awk implementations (mawk in the image,
  # gawk elsewhere) disagree on backslashes in gsub replacements.
  LC_ALL=C tr -d '\000-\010\013-\032\034-\037\200-\377' \
    | LC_ALL=C sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\x1b/\\u001b/g' \
    | LC_ALL=C awk -v now="$_now" -v labels="$SHIP_LABELS" '
    BEGIN { split(now, p, "."); printf "[" }
    {
      t = p[1] "." p[2] sprintf("%06d", NR) "Z"
      printf "%s{\"_time\":\"%s\",\"@timestamp\":\"%s\",\"log\":{\"message\":\"%s\"},\"resource\":{\"type\":\"container\",\"labels\":%s},\"via\":\"container\"}", (NR > 1 ? "," : ""), t, t, $0, labels
    }
    END { print "]" }'
}

# ---------------------------------------------------------------------------
# Wallet / worker
# ---------------------------------------------------------------------------
check_wallet() {
  if [ "${WALLET:-REPLACE_WITH_YOUR_WALLET}" = "REPLACE_WITH_YOUR_WALLET" ]; then
    echo "ERROR: set the WALLET environment variable in your SaladCloud container group." >&2
    exit 1
  fi
  case "${KRIG_COIN:-pearl}:$WALLET" in
    pearl:prl1*|prl:prl1*|pearlhash:prl1*|quantus:*|qtc:*) ;;
    *) echo "WARNING: Pearl mainnet addresses start with 'prl1p'. WALLET='$WALLET' looks wrong - pools will reject it." >&2 ;;
  esac
  WORKER_NAME="${SALAD_MACHINE_ID:-${WORKER:-salad01}}"
  # Salad machine ids are long UUIDs; pools usually cap worker names, so trim.
  WORKER_NAME="$(echo "$WORKER_NAME" | tr -cd 'A-Za-z0-9_-' | cut -c1-24)"
  USER_ARG="$WALLET.$WORKER_NAME"
}

# ---------------------------------------------------------------------------
# Salad instance metadata service (IMDS): ask to be moved to another node.
# Salad stops this container shortly after a 2xx and temporarily excludes the
# node from the group's pool. Returns 1 when the IMDS isn't reachable (local
# run, or not on Salad) so callers can fall back to just warning.
# ---------------------------------------------------------------------------
salad_reallocate() {
  reason="$1"
  echo "=== asking Salad to reallocate this replica: $reason ==="
  # Salad stops the container within seconds of a 2xx; get the reason (and
  # everything before it) posted first.
  ship_flush
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -X POST \
    http://169.254.169.254/v1/reallocate \
    -H 'Content-Type: application/json' -H 'Metadata: true' \
    --data "{\"reason\":\"$reason\"}" 2>/dev/null)"
  case "$code" in
    2*) echo "=== reallocation accepted (HTTP $code) - Salad will stop this container ==="; ship_flush; return 0 ;;
  esac
  echo "=== Salad IMDS not reachable (HTTP ${code:-none}) - not on Salad? carrying on ==="
  return 1
}

# NVIDIA-only: reject a host whose owner has power-capped the card. Salad
# hosts are gaming PCs and some run the GPU at half its TDP to keep it quiet;
# a 3080 Ti at 176 W of 350 W hashed ~20 TH/s instead of ~116. nvidia-smi
# reports both the current and the default limit, so this is knowable in the
# first second rather than after an hour of a fifth of the rate.
#   POWER_CAP_MIN_PCT   reject below this % of the default limit (default 70)
#   POWER_CAP_ACTION    reallocate (default) | warn
# AMD hosts expose none of this under WSL, so gpu_check skips it there.
nvidia_power_check() {
  q="$(nvidia-smi --query-gpu=power.limit,power.default_limit,clocks.max.sm --format=csv,noheader,nounits 2>/dev/null | head -1)"
  limit="$(echo "$q" | awk -F', *' '{print $1}')"
  deflt="$(echo "$q" | awk -F', *' '{print $2}')"
  maxsm="$(echo "$q" | awk -F', *' '{print $3}')"
  case "$limit$deflt" in
    *[!0-9.]*|"") echo "=== NVIDIA power limit: not reported by this driver ($q) - skipping cap check ==="; return 0 ;;
  esac
  pct="$(awk -v l="$limit" -v d="$deflt" 'BEGIN { if (d > 0) printf "%d", l * 100 / d; else print 0 }')"
  echo "=== NVIDIA power limit: ${limit} W of ${deflt} W default (${pct}%), max SM clock ${maxsm:-?} MHz ==="
  min="${POWER_CAP_MIN_PCT:-70}"
  if [ "$pct" -ge "$min" ]; then
    return 0
  fi
  echo "=== HOST IS POWER-CAPPED: ${pct}% < ${min}% - this node will hash far below its class ==="
  if [ "${POWER_CAP_ACTION:-reallocate}" = reallocate ]; then
    if salad_reallocate "GPU power-capped by host: ${limit}W of ${deflt}W (${pct}%)"; then
      # Salad kills the container within a minute or two; don't start a miner
      # that would then be interrupted mid-proof. Wait for the SIGTERM.
      isleep 180
      echo "=== still here after 180s - Salad did not stop us; exiting so the group restarts ==="
      exit 1
    fi
  fi
  echo "=== continuing on the capped host (POWER_CAP_ACTION=${POWER_CAP_ACTION:-reallocate}, IMDS unavailable or action=warn) ==="
}

# Periodic version of the cap check, for hosts that lower the limit AFTER the
# card is under load. A temperature target in the owner's tuning software
# trims the power limit step by step once the card warms up (a 3080 Ti went
# 350 -> 308 -> 242 -> 220 W in its first two minutes), and the driver's own
# thermal slowdown pulls clocks without touching the limit. The startup check
# runs on a cold card and sees neither. The miner loops call this every
# 10 s; it does real work every POWER_CHECK_INTERVAL seconds and acts after
# POWER_CAP_GRACE consecutive bad readings, so a momentary dip costs nothing.
#   POWER_CHECK_INTERVAL  seconds between readings (default 60; 0 disables)
#   POWER_CAP_GRACE       consecutive bad readings before acting (default 3)
#   POWER_CAP_MIN_PCT / POWER_CAP_ACTION as for the startup check
# Usage: host_check_tick MINER_NAME PIPELINE_PID
HOST_CHECK_BAD=0; HOST_CHECK_LAST_PCT=-1; HOST_CHECK_DISABLED=0; HOST_CHECK_NEXT=0; HOST_CHECK_SW_NOTED=0
host_check_tick() {
  [ "$MINER_VENDOR" = nvidia ] || return 0
  [ "$HOST_CHECK_DISABLED" = 1 ] && return 0
  iv="${POWER_CHECK_INTERVAL:-60}"
  [ "$iv" -gt 0 ] 2>/dev/null || return 0
  now="$(date +%s)"
  [ "$now" -lt "$HOST_CHECK_NEXT" ] && return 0
  HOST_CHECK_NEXT=$((now + iv))

  q="$(nvidia-smi --query-gpu=power.limit,power.default_limit,power.draw,temperature.gpu,clocks.sm,clocks_throttle_reasons.hw_thermal_slowdown,clocks_throttle_reasons.sw_thermal_slowdown --format=csv,noheader,nounits 2>/dev/null | head -1)"
  limit="$(echo "$q" | awk -F', *' '{print $1}')"
  deflt="$(echo "$q" | awk -F', *' '{print $2}')"
  draw="$(echo "$q"  | awk -F', *' '{print $3}')"
  temp="$(echo "$q"  | awk -F', *' '{print $4}')"
  sm="$(echo "$q"    | awk -F', *' '{print $5}')"
  hwt="$(echo "$q"   | awk -F', *' '{print $6}')"
  swt="$(echo "$q"   | awk -F', *' '{print $7}')"
  # Laptops report the power limit as [N/A] (a 5080 Laptop GPU on Salad gave
  # "[N/A], 80.00" while drawing 150 W). Then the percentage test is off, but
  # the thermal checks below still apply - and laptops are exactly where they
  # matter: that card climbed 75 -> 86 C in three minutes.
  have_limit=1
  case "$limit$deflt" in
    *[!0-9.]*|"") have_limit=0 ;;
  esac
  pct=-1
  if [ "$have_limit" = 1 ]; then
    pct="$(awk -v l="$limit" -v d="$deflt" 'BEGIN { if (d > 0) printf "%d", l * 100 / d; else print 0 }')"
  fi

  # Temperature ceiling as a fallback for hosts whose driver reports the
  # slowdown flags as [N/A]. NVIDIA laptop GPUs start pulling clocks at ~87 C.
  #   POWER_TEMP_MAX   degrees C (default 88; 0 disables)
  tmax="${POWER_TEMP_MAX:-88}"

  bad=0; why=""
  if [ "$have_limit" = 1 ] && [ "$pct" -lt "${POWER_CAP_MIN_PCT:-70}" ]; then
    bad=1; why="power limit ${limit}W of ${deflt}W (${pct}%)"
  fi
  # Thermal flags. On a desktop card (power limit reported) either flag means
  # the host is cutting the card under load. On a laptop (no limit reported)
  # the SOFTWARE flag is just the firmware holding its temperature target: a
  # 5080 Laptop on Salad reported sw=Active while sitting at 123-127 W, 84 C,
  # 1950 MHz and 105 TH/s, and v1.5.0 threw that host away after 3 minutes.
  # So on laptops only the hardware flag and the temperature ceiling count;
  # the software flag is noted once for the record.
  if [ "$hwt" = Active ]; then
    bad=1; why="${why:+$why, }hardware thermal slowdown active (hw=${hwt} sw=${swt})"
  elif [ "$swt" = Active ]; then
    if [ "$have_limit" = 1 ]; then
      bad=1; why="${why:+$why, }thermal slowdown active (hw=${hwt} sw=${swt})"
    elif [ "$HOST_CHECK_SW_NOTED" = 0 ]; then
      HOST_CHECK_SW_NOTED=1
      echo "=== host check: software thermal slowdown reported at ${draw:-?}W, ${temp:-?}C, SM ${sm:-?} MHz - normal for a laptop holding its temperature target, not counted; the ${tmax}C ceiling and the hardware flag still apply ==="
    fi
  fi
  case "$temp" in
    ''|*[!0-9]*) ;;
    *) if [ "$tmax" -gt 0 ] 2>/dev/null && [ "$temp" -ge "$tmax" ]; then
         bad=1; why="${why:+$why, }GPU at ${temp}C (ceiling ${tmax})"
       fi ;;
  esac

  if [ "$bad" = 1 ]; then
    HOST_CHECK_BAD=$((HOST_CHECK_BAD + 1))
    echo "=== host check: $why; drawing ${draw:-?}W, ${temp:-?}C, SM ${sm:-?} MHz - bad reading ${HOST_CHECK_BAD}/${POWER_CAP_GRACE:-3} ==="
    if [ "$HOST_CHECK_BAD" -ge "${POWER_CAP_GRACE:-3}" ]; then
      echo "=== HOST IS THROTTLING: $why for ${HOST_CHECK_BAD} consecutive readings ==="
      if [ "${POWER_CAP_ACTION:-reallocate}" = reallocate ]; then
        if salad_reallocate "GPU throttled by host: $why"; then
          [ -n "${2:-}" ] && kill_miner "$1" "$2"
          isleep 180
          echo "=== still here after 180s - Salad did not stop us; exiting so the group restarts ==="
          exit 1
        fi
      fi
      echo "=== continuing on the throttled host (POWER_CAP_ACTION=${POWER_CAP_ACTION:-reallocate}, IMDS unavailable or action=warn); periodic check off ==="
      HOST_CHECK_DISABLED=1
    fi
  else
    [ "$HOST_CHECK_BAD" -gt 0 ] && echo "=== host check: recovered - drawing ${draw:-?}W, ${temp:-?}C, SM ${sm:-?} MHz${have_limit:+, limit ${limit}W of ${deflt}W} ==="
    HOST_CHECK_BAD=0
    # Heartbeat only when the limit has moved by 5 points or more, so a
    # steady host adds nothing to the Salad log. (No limit reported: no heartbeat.)
    if [ "$have_limit" = 1 ]; then
      d=$((pct - HOST_CHECK_LAST_PCT)); [ "$d" -lt 0 ] && d=$((0 - d))
      if [ "$HOST_CHECK_LAST_PCT" -ge 0 ] && [ "$d" -ge 5 ]; then
        echo "=== host check: power limit ${limit}W of ${deflt}W (${pct}%), drawing ${draw:-?}W, ${temp:-?}C, SM ${sm:-?} MHz ==="
      fi
      HOST_CHECK_LAST_PCT="$pct"
    fi
  fi
}

# ---------------------------------------------------------------------------
# Hashrate floor (3 Oct 2026). A host can pass every check above - full power
# limit, cool, pool reachable, shares accepted - and still hash at a fraction
# of its class: on 3 Oct two RTX 5090s at 575 W of 575 W mined 37 and 65 TH/s
# (class ~385) for 20 min and over an hour, billed in full. Once the miner has
# its first accepted share, this takes the median of the miner's own reported
# rate per window and asks Salad for another node when it stays below the
# floor for the card's class.
# Floors are ~75 % of what we measured per class (BENCHMARKS.md /
# HASHRATES.md): an ordinary card, or one its owner capped to ~80 %, passes;
# a broken or crippled host does not. Classes we never measured get no floor.
#   HASHRATE_MIN      floor in TH/s for this group, overriding the class table
#                     (0 disables the check)
#   HASHRATE_WARMUP   seconds after the first accepted share before measuring (300)
#   HASHRATE_WINDOW   seconds per measurement window (300)
#   HASHRATE_GRACE    consecutive windows below the floor before acting (2)
#   HASHRATE_ACTION   reallocate (default) | warn
# A window with fewer than 3 readings (pool outage, miner reconnecting -
# zero rates are not readings) is not judged either way.
# Usage, from the miner loop once the miner is confirmed, BEFORE the miner
# log is truncated: hashrate_floor_tick MINER_NAME PIPELINE_PID MINER_LOG
# ---------------------------------------------------------------------------
hashrate_class_floor() {
  case "$1" in
    gfx1201) echo 95 ;;                       # RX 9070 XT  ~129 (fleet 100-153)
    gfx1200) echo 55 ;;                       # RX 9060 XT  ~72
    gfx1100) echo 40 ;;                       # RX 7900 XTX ~50-55
    *"5090 Laptop"*) echo 95 ;;               # ~116-128
    *5090*) echo 300 ;;                       # ~380-415 (80 %-capped ~340)
    *"5080 Laptop"*) echo 75 ;;               # ~100-125
    *5080*) echo 165 ;;                       # ~210-223
    *"5070 Ti Laptop"*) echo 65 ;;            # ~89
    *"5070 Ti"*) echo 135 ;;                  # ~180-190
    *"5070 Laptop"*) echo "" ;;               # never measured
    *5070*) echo 95 ;;                        # ~128
    *"5060 Ti"*) echo 70 ;;                   # ~94
    *"4090 Laptop"*) echo 85 ;;               # ~110-140
    *4090*) echo 210 ;;                       # ~267-294
    *"4080 Laptop"*) echo 75 ;;               # ~99-125
    *4080*) echo 145 ;;                       # ~191
    *"4070 Ti SUPER"*|*"4070 Ti Super"*) echo 120 ;;   # ~163
    *"4070 Ti"*) echo 115 ;;                  # ~158
    *"4070 Laptop"*) echo "" ;;               # never measured
    *4070*) echo 80 ;;                        # ~105
    *"4060 Ti"*) echo 62 ;;                   # ~85
    *"3090 Ti"*) echo 115 ;;                  # ~152
    *3090*) echo 90 ;;                        # ~121
    *"3080 Ti"*|*"3080 Laptop"*) echo "" ;;   # only power-limited hosts measured
    *3080*) echo 85 ;;                        # ~113
    *"3060 Ti"*) echo 48 ;;                   # ~65
    *) echo "" ;;
  esac
}
HR_FLOOR=""; HR_T0=0; HR_NEXT=0; HR_BAD=0; HR_OFF=0; HR_OK_NOTED=0; HR_FILE="${HR_FILE:-/tmp/hashrate-window.log}"
hashrate_floor_tick() {
  [ "$HR_OFF" = 1 ] && return 0
  now="$(date +%s)"
  warm="${HASHRATE_WARMUP:-300}"; win="${HASHRATE_WINDOW:-300}"; grace="${HASHRATE_GRACE:-2}"
  if [ "$HR_T0" = 0 ]; then
    HR_FLOOR="${HASHRATE_MIN:-$(hashrate_class_floor "${GPU_DESC:-}")}"
    case "$HR_FLOOR" in
      ''|0|0.0) echo "=== hashrate floor: none for ${GPU_DESC:-unknown GPU}${HASHRATE_MIN:+ (HASHRATE_MIN=$HASHRATE_MIN)} - not checked ==="; HR_OFF=1; return 0 ;;
      *[!0-9.]*) echo "=== hashrate floor: HASHRATE_MIN=$HR_FLOOR is not a number - not checked ==="; HR_OFF=1; return 0 ;;
    esac
    HR_T0="$now"; HR_NEXT=$((now + warm + win))
    : > "$HR_FILE"
    echo "=== hashrate floor: ${HR_FLOOR} TH/s for ${GPU_DESC:-?} (${HASHRATE_MIN:+HASHRATE_MIN}${HASHRATE_MIN:-class table}) - median of ${win}s windows from ${warm}s after the first share; acts after ${grace} low window(s) ==="
    return 0
  fi
  # Warm-up readings are thrown away; after that every pass adds the miner's
  # new lines to the window file.
  [ $((now - HR_T0)) -ge "$warm" ] && cat "$3" >> "$HR_FILE" 2>/dev/null
  [ "$now" -lt "$HR_NEXT" ] && return 0
  HR_NEXT=$((now + win))
  r="$(parse_hashrate "$HR_FILE" 0)"
  : > "$HR_FILE"
  med="${r% *}"; n="${r#* }"
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  if [ "$n" -lt 3 ]; then
    echo "=== hashrate floor: only $n reading(s) in the last ${win}s (pool or miner not reporting) - window not judged ==="
    return 0
  fi
  if awk -v m="$med" -v f="$HR_FLOOR" 'BEGIN { exit (m < f) ? 0 : 1 }'; then
    HR_BAD=$((HR_BAD + 1))
    echo "=== hashrate floor: median ${med} TH/s over $n readings < floor ${HR_FLOOR} - low window ${HR_BAD}/${grace} ==="
    if [ "$HR_BAD" -ge "$grace" ]; then
      echo "=== HOST HASHES BELOW ITS CLASS: ${med} TH/s < ${HR_FLOOR} TH/s for ${GPU_DESC:-this GPU}, ${HR_BAD} windows in a row ==="
      if [ "${HASHRATE_ACTION:-reallocate}" = reallocate ]; then
        if salad_reallocate "hashrate ${med} TH/s below the ${HR_FLOOR} TH/s floor for ${GPU_DESC:-this GPU}"; then
          [ -n "${2:-}" ] && kill_miner "$1" "$2"
          isleep 180
          echo "=== still here after 180s - Salad did not stop us; exiting so the group restarts ==="
          exit 1
        fi
      fi
      echo "=== continuing below the floor (HASHRATE_ACTION=${HASHRATE_ACTION:-reallocate}, IMDS unavailable or action=warn); floor check off ==="
      HR_OFF=1
    fi
  else
    [ "$HR_BAD" -gt 0 ] && echo "=== hashrate floor: back above the floor - median ${med} TH/s over $n readings ==="
    HR_BAD=0
    if [ "$HR_OK_NOTED" = 0 ]; then
      HR_OK_NOTED=1
      echo "=== hashrate floor: median ${med} TH/s over $n readings >= ${HR_FLOOR} - ok (only changes are logged from now on) ==="
    fi
  fi
}

# ---------------------------------------------------------------------------
# GPU probes with a deadline. On a host whose GPU driver is stuck, clinfo /
# rocminfo / nvidia-smi can block forever inside the driver: 30 Sep a 9070 XT
# sat at "OpenCL platforms (clinfo)" for 1 h 50 min, "running" and billed to
# Salad, mining nothing. A process stuck in the driver can ignore even
# SIGKILL, so the probe runs in the background and is abandoned (never waited
# for) when it misses the deadline.
#   PROBE_TIMEOUT   seconds per probe (default 60)
# run_probe CMD... - sets PROBE_OUT; returns CMD's exit code, or 124 on timeout.
# ---------------------------------------------------------------------------
run_probe() {
  _pt="${PROBE_TIMEOUT:-60}"
  _po="/tmp/probe.$$"
  rm -f "$_po" "$_po.rc"
  ( "$@" > "$_po" 2>&1; echo "$?" > "$_po.rc" ) &
  _pp=$!
  _pi=0
  while [ ! -s "$_po.rc" ] && [ "$_pi" -lt "$_pt" ]; do sleep 1; _pi=$((_pi + 1)); done
  PROBE_OUT="$(cat "$_po" 2>/dev/null)"
  if [ -s "$_po.rc" ]; then
    _prc="$(cat "$_po.rc")"
    rm -f "$_po" "$_po.rc"
    return "$_prc"
  fi
  kill -9 "$_pp" 2>/dev/null
  rm -f "$_po" "$_po.rc"
  return 124
}

# A GPU probe that never answers means the host's driver is stuck: ask Salad
# for another node instead of sitting here billed and idle.
gpu_probe_hung() {
  echo "=== GPU CHECK HUNG: $1 gave no answer in ${PROBE_TIMEOUT:-60}s - the host's GPU driver is stuck ==="
  if salad_reallocate "GPU driver hung: $1 no answer in ${PROBE_TIMEOUT:-60}s"; then
    isleep 180
    echo "=== still here after 180s - Salad did not stop us; exiting so the group restarts ==="
    exit 1
  fi
  echo "=== carrying on (IMDS unavailable); the miner will probably fail on this host ==="
}

# GPU class check: the card must be the one the group pays for. Salad does not
# tell a container its group's GPU class, so each group says it in EXPECT_GPU,
# a case-insensitive extended regex matched against what gpu_check found: the
# nvidia-smi name on NVIDIA ("NVIDIA GeForce RTX 5090"), the gfx target plus
# rocminfo's marketing names on AMD ("gfx1201 AMD Radeon RX 9070 XT").
#   EXPECT_GPU         matched per name, so $ anchors work: 'RTX 5090( D)?$' (desktop 5090 / 5090 D,
#                      not "RTX 5090 Laptop GPU"), '(5090|4090)$', gfx1201 (RX 9070 XT), gfx1200
#                      (RX 9060 XT); unset = no check
#   EXPECT_GPU_ACTION  reallocate (default) | warn
# 4 Oct 2026: Salad gave the same host with an RTX 3060 (170 W, ~36 TH/s) to our
# RTX 5090-only group twice, billed as a 5090; the power check passed (100 % of
# the 3060's own limit) and no floor knew a plain 3060.
# Fail-safe: it never bounces a node on missing or bad input. No GPU identified
# (driver slow or broken: gpu_check's own rules decide that) or an invalid
# EXPECT_GPU pattern -> logged and skipped. Several visible GPUs -> OK if any
# one of them matches.
gpu_class_check() {
  [ -n "${EXPECT_GPU:-}" ] || return 0
  printf 'x\n' | grep -Eiq -- "$EXPECT_GPU" 2>/dev/null
  if [ $? -eq 2 ]; then
    echo "=== GPU class check skipped: EXPECT_GPU='$EXPECT_GPU' is not a valid extended regex ==="
    return 0
  fi
  # AMD image, no AMD chip found: an NVIDIA card it can name is a positive identification
  # of the wrong card (29 Sep - 3 Oct: an RTX 4060 Ti host kept landing in our 9070 XT
  # slots and BzMiner mined it through CUDA at ~67 TH/s, billed as a 9070 XT).
  _amd_nv=""
  if [ "$MINER_VENDOR" != nvidia ] && [ -z "${GPU_DESC:-}" ]; then
    _smi="${GPU_CLASS_SMI:-}"
    [ -z "$_smi" ] && _smi="$(command -v nvidia-smi 2>/dev/null)"
    [ -z "$_smi" ] && [ -x /usr/lib/wsl/lib/nvidia-smi ] && _smi=/usr/lib/wsl/lib/nvidia-smi
    if [ -n "$_smi" ] && run_probe "$_smi" --query-gpu=name --format=csv,noheader; then
      _amd_nv="$(printf '%s\n' "$PROBE_OUT" | grep -i 'nvidia\|geforce\|rtx\|gtx' | sed 's/[[:space:]]*$//')"
    fi
  fi
  if [ -z "${GPU_DESC:-}" ] && [ -z "$_amd_nv" ]; then
    echo "=== GPU class check skipped: no GPU identified (the readiness checks above decide what to do) ==="
    return 0
  fi
  # one name per line: every NVIDIA card nvidia-smi listed; on AMD the gfx target
  # plus rocminfo's marketing names (those include the CPU - harmless for gfx/RX patterns)
  if [ "$MINER_VENDOR" = nvidia ]; then
    _names="${GPU_NAMES:-$GPU_DESC}"
  elif [ -n "$_amd_nv" ]; then
    _names="$_amd_nv"
  else
    _names="$(printf '%s\n' "$GPU_DESC"; echo "${ROCMINFO:-}" | grep -E 'Marketing Name' | sed 's/.*Marketing Name:[[:space:]]*//; s/[[:space:]]*$//')"
  fi
  _seen="$(printf '%s\n' "$_names" | sed '/^[[:space:]]*$/d' | tr -s ' ' | paste -sd ',' - | sed 's/,/, /g')"
  if printf '%s\n' "$_names" | sed 's/[[:space:]]*$//' | grep -Eiq -- "$EXPECT_GPU"; then
    echo "=== GPU class check: OK ($_seen matches EXPECT_GPU=$EXPECT_GPU) ==="
    return 0
  fi
  echo "=== WRONG GPU: this node has '$_seen', the group expects /$EXPECT_GPU/ ==="
  if [ "${EXPECT_GPU_ACTION:-reallocate}" = reallocate ]; then
    if salad_reallocate "wrong GPU class: $_seen (expected $EXPECT_GPU)"; then
      isleep 180
      echo "=== still here after 180s - Salad did not stop us; exiting so the group restarts ==="
      exit 1
    fi
  fi
  echo "=== continuing on the wrong GPU (EXPECT_GPU_ACTION=${EXPECT_GPU_ACTION:-reallocate}, IMDS unavailable or action=warn) ==="
}

# ---------------------------------------------------------------------------
# GPU readiness check. Sets GPU_DESC (gfx target on AMD, card name on NVIDIA).
# ---------------------------------------------------------------------------
gpu_check() {
  GPU_DESC=""; GPU_NAMES=""
  if [ "$MINER_VENDOR" = nvidia ]; then
    echo "=== GPU readiness check (nvidia-smi) ==="
    echo "NVIDIA_VISIBLE_DEVICES=${NVIDIA_VISIBLE_DEVICES:-<unset>}  NVIDIA_DRIVER_CAPABILITIES=${NVIDIA_DRIVER_CAPABILITIES:-<unset>}"
    if command -v nvidia-smi >/dev/null 2>&1; then
      run_probe nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader
      _rc=$?
      echo "$PROBE_OUT"
      # Compute capability of the first card, for the redPeaRL green skip rule.
      # Older drivers do not know the compute_cap field and print an error.
      GPU_CC=""
      if [ "$_rc" -eq 0 ]; then
        GPU_CC="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d '[:space:]')"
        case "$GPU_CC" in [0-9]*.[0-9]*) echo "=== GPU compute capability: $GPU_CC ===" ;; *) GPU_CC="" ;; esac
      fi
      if [ "$_rc" -eq 124 ]; then
        gpu_probe_hung nvidia-smi
      elif [ "$_rc" -eq 0 ]; then
        GPU_DESC="$(echo "$PROBE_OUT" | head -1 | awk -F', *' '{print $1}')"
        GPU_NAMES="$(echo "$PROBE_OUT" | awk -F', *' 'NF { print $1 }')"   # every card, for gpu_class_check
        nvidia_power_check
      else
        echo "nvidia-smi failed - the host driver was not injected. Is this an NVIDIA GPU class?"
      fi
    else
      echo "nvidia-smi not found - the container toolkit did not inject the driver. Is this an NVIDIA GPU class?"
    fi
    echo "=== GPU: ${GPU_DESC:-unknown} ==="
    echo "=== OpenCL platforms (clinfo) - only matters for WildRig ==="
  else
    echo "=== GPU readiness check (rocminfo) ==="
    echo "LD_LIBRARY_PATH=${LD_LIBRARY_PATH:-<unset>}"
    ROCM_CLEAN=0
    if command -v rocminfo >/dev/null 2>&1; then
      # A GPU that is slow to come up (driver still initialising under WSL)
      # can make one rocminfo run miss it, so look up to NO_GPU_TRIES times
      # (default 3), NO_GPU_WAIT s apart (default 20), before believing it.
      _try=1
      while :; do
        run_probe rocminfo
        _rc=$?
        ROCMINFO="$PROBE_OUT"
        [ "$_rc" -eq 124 ] && gpu_probe_hung rocminfo
        GPU_DESC="$(echo "$ROCMINFO" | grep -oE 'gfx[0-9a-f]+' | head -1)"
        [ -n "$GPU_DESC" ] && break
        [ "$_try" -ge "${NO_GPU_TRIES:-3}" ] && break
        echo "=== rocminfo attempt $_try: no gfx target yet (exit $_rc) - retrying in ${NO_GPU_WAIT:-20}s ==="
        isleep "${NO_GPU_WAIT:-20}"
        _try=$((_try + 1))
      done
      echo "$ROCMINFO" | grep -E 'Name:|Marketing Name|gfx|HSA_STATUS' | head -20
      # "Clean" = rocminfo exited 0, reported no HSA error and listed at least
      # one agent (the CPU). Only a clean listing without a GPU is evidence of
      # a wrong card; an erroring rocminfo is a driver problem, not proof.
      if [ "$_rc" -eq 0 ] && ! echo "$ROCMINFO" | grep -q 'HSA_STATUS_ERROR' \
         && echo "$ROCMINFO" | grep -q 'Vendor Name:'; then
        ROCM_CLEAN=1
      fi
    else
      echo "rocminfo not found in image (unexpected)"
    fi
    echo "=== GPU arch: ${GPU_DESC:-unknown} ==="
    echo "=== OpenCL platforms (clinfo) ==="
  fi
  run_probe clinfo -l
  _rc=$?
  CLINFO="$PROBE_OUT"
  echo "$CLINFO" | head -20
  [ "$_rc" -eq 124 ] && gpu_probe_hung "clinfo"
  if [ "$MINER_VENDOR" != nvidia ] && [ -z "$GPU_DESC" ]; then
    # Second opinion: clinfo lists the AMD GPU as "Device #0: gfx1201".
    GPU_DESC="$(echo "$CLINFO" | grep -oE 'Device #[0-9]+: gfx[0-9a-f]+' | grep -oE 'gfx[0-9a-f]+' | head -1)"
    [ -n "$GPU_DESC" ] && echo "=== GPU arch from clinfo: $GPU_DESC (rocminfo missed it) ==="
  fi
  # Wrong card in an AMD slot: 30 Sep a host whose container saw only an RTX
  # 4060 Ti kept landing in our RX 9070 XT slots (~68 TH/s at 9070 XT prices).
  # On a real AMD node Salad injects the AMD runtime (librocdxg in
  # /opt/rocm-host/lib, HSA_ENABLE_DXG_DETECTION=1, LD_LIBRARY_PATH); on that
  # host it did not, and the NVIDIA driver was there instead. So reallocate
  # only when ALL hold - a slow or failing AMD driver never bounces a real
  # AMD GPU (the no-share watchdog still catches a dead one):
  #   1. no gfx target after every rocminfo try (NO_GPU_TRIES x NO_GPU_WAIT s)
  #   2. no gfx device in clinfo either
  #   3. positive sign of a non-AMD node: the AMD runtime was not injected,
  #      or an NVIDIA driver (libcuda / nvidia-smi) is present
  #   NO_GPU_ACTION   reallocate (default) | warn
  if [ "$MINER_VENDOR" != nvidia ] && [ -z "$GPU_DESC" ]; then
    _amd_rt=0
    { [ -n "${HSA_ENABLE_DXG_DETECTION:-}" ] || ls /opt/rocm-host/lib/librocdxg* >/dev/null 2>&1; } && _amd_rt=1
    _nv=0
    { [ -e /usr/lib/wsl/lib/libcuda.so.1 ] || [ -e /usr/lib/wsl/lib/nvidia-smi ] || command -v nvidia-smi >/dev/null 2>&1; } && _nv=1
    echo "=== no AMD GPU found: AMD runtime injected=$_amd_rt, NVIDIA driver present=$_nv, rocminfo clean=$ROCM_CLEAN ==="
    if { [ "$_amd_rt" = 0 ] || [ "$_nv" = 1 ]; } && [ "${NO_GPU_ACTION:-reallocate}" = reallocate ]; then
      echo "=== WRONG CARD FOR THIS AMD SLOT - asking for another node ==="
      if salad_reallocate "no AMD GPU (rocminfo x${NO_GPU_TRIES:-3} + clinfo; AMD runtime=$_amd_rt, NVIDIA driver=$_nv): wrong GPU in an AMD slot"; then
        isleep 180
        echo "=== still here after 180s - Salad did not stop us; exiting so the group restarts ==="
        exit 1
      fi
      echo "=== carrying on (IMDS unavailable) ==="
    else
      echo "=== not reallocating: this looks like an AMD node whose GPU is not answering (or NO_GPU_ACTION=warn); the no-share watchdog decides ==="
    fi
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Pool selection
# ---------------------------------------------------------------------------
# Pool region auto-select. Salad nodes are spread worldwide and Pearl shares
# are heavy STARK proofs, so a far-away pool costs stale rejects. If the pool
# is HeroMiners or Kryptex, time a TCP connect to each of that pool's regions
# and use the fastest. Disable with POOL_AUTO=0 or by using another pool.
#
# probe_regions LABEL SUFFIX DEFAULT_PORT REGION...
#   Probes "<region><suffix>:<port>" for each region and rewrites POOL to the
#   fastest one, keeping the scheme and port from the original POOL.
probe_regions() {
  label="$1"; suffix="$2"; defport="$3"; shift 3
  scheme="$(echo "$POOL" | sed -nE 's#^([a-z+]+://).*#\1#p')"
  port="$(echo "$POOL" | sed -nE 's#.*:([0-9]+)$#\1#p')"
  port="${port:-$defport}"
  echo "=== Probing $label regions on port $port ==="
  best=""; best_ms=999999
  for r in "$@"; do
    h="$r$suffix"
    t="$(curl -s -o /dev/null --max-time 3 -w '%{time_connect}' "telnet://$h:$port" 2>/dev/null </dev/null)"
    ms="$(echo "${t:-0}" | awk '{ printf "%d", $1 * 1000 }')"
    if [ "$ms" -gt 0 ]; then
      echo "  $r: ${ms} ms"
      if [ "$ms" -lt "$best_ms" ]; then best="$r"; best_ms="$ms"; fi
    else
      echo "  $r: unreachable"
    fi
  done
  if [ -n "$best" ]; then
    POOL="${scheme:-stratum+tcp://}$best$suffix:$port"
    echo "=== Using nearest region: $best (${best_ms} ms) -> $POOL ==="
  else
    echo "=== No region reachable by probe; keeping $POOL ==="
  fi
}

# resolve_pool: run the region probe (if enabled), then derive everything the
# miner commands need from the final POOL:
#   KRIG_OK        krig-miner only mines on Kryptex
#   POOL_HOSTPORT  host:port without scheme
#   POOL_TLS       1 if the scheme is stratum+ssl / stratum+tls
#   KRIG_HOSTPORT  krig only speaks TLS: Kryptex 7048 -> 8048
#   SRB_TLS        "--tls true" when POOL_TLS
resolve_pool() {
  if [ "${POOL_AUTO:-1}" = "1" ]; then
    if echo "$POOL" | grep -qE 'pearl\.herominers\.com'; then
      # shellcheck disable=SC2086
      probe_regions "HeroMiners Pearl" ".pearl.herominers.com" 1200 \
        ${POOL_REGIONS:-ca us us2 us3 de es fi fr ru tr hk sg kr au br}
    elif echo "$POOL" | grep -qE 'prl(-[a-z]+)?\.kryptex\.network'; then
      # shellcheck disable=SC2086
      probe_regions "Kryptex Pearl" ".kryptex.network" 7048 \
        ${POOL_REGIONS:-prl prl-us prl-eu prl-br prl-sg prl-hk prl-ru prl-ae}
    fi
  fi

  # krig-miner is Kryptex's miner and refuses every other pool ("is not the
  # official Kryptex PRL pool"), retrying forever instead of exiting. Only run
  # it when POOL is Kryptex; otherwise skip it so the other miners start at once.
  case "$POOL" in
    *kryptex.network*) KRIG_OK=1 ;;
    *) KRIG_OK=0 ;;
  esac

  # Pool URL without the scheme, for miners that want host:port, and whether
  # the scheme asked for TLS (stratum+ssl:// or stratum+tls://).
  POOL_HOSTPORT="$(echo "$POOL" | sed -E 's#^[a-z+]+://##')"
  case "$POOL" in
    stratum+ssl://*|stratum+tls://*|ssl://*|tls://*) POOL_TLS=1 ;;
    *) POOL_TLS=0 ;;
  esac
  # krig-miner ONLY speaks TLS ("plain TCP is not supported"). Kryptex's TLS
  # port is 8048 (plain is 7048), so if POOL is the plain Kryptex port, hand
  # krig the TLS one instead.
  KRIG_HOSTPORT="$POOL_HOSTPORT"
  if [ "$POOL_TLS" = 0 ]; then
    KRIG_HOSTPORT="$(echo "$POOL_HOSTPORT" | sed -E 's#^(.*kryptex\.network):7048$#\1:8048#')"
  fi
  # SRBMiner takes TLS as a flag rather than a URL scheme.
  SRB_TLS=""
  [ "$POOL_TLS" = 1 ] && SRB_TLS="--tls true"
}

# ---------------------------------------------------------------------------
# Pool reachability. Two Salad laptop hosts in one day could not mine at all:
# one where the TCP probe succeeded but no TLS handshake to port 8048 ever
# completed (BzMiner: "TLS connect failed"; SRBMiner silent), and one where
# something on the network intercepted TLS (the region probe read 1-4 ms to
# every region on earth; krig then refused the pool as "not the official
# Kryptex PRL pool" because the certificate wasn't Kryptex's). Neither host
# was worth a single miner window, let alone the production image's
# retry-forever loop.
#
# pool_check: sets POOL_STATE to one of
#   ok           handshake + certificate verify (or plain TCP connect for
#                non-TLS pools)
#   intercepted  handshake works but the certificate does not verify: SRBMiner
#                and BzMiner will mine, krig will refuse - so krig is skipped
#   unreachable  no handshake (or no connect) to the chosen endpoint AND to
#                the pool's global endpoint
# Kryptex's stratum certificate verifies against public CAs (checked
# 2026-09-25), so a verify failure really does mean interception.
#   POOL_CHECK=0 disables.
pool_check() {
  POOL_STATE=ok
  [ "${POOL_CHECK:-1}" = 1 ] || return 0
  if [ "$POOL_TLS" = 1 ]; then
    _tls_probe "$POOL_HOSTPORT"; st=$?
    if [ "$st" = 2 ]; then
      # Try the pool's global name once before giving up on the host.
      alt="$(echo "$POOL_HOSTPORT" | sed -E 's#^prl(-[a-z0-9]+)?\.kryptex\.network#prl.kryptex.network#')"
      if [ "$alt" != "$POOL_HOSTPORT" ]; then
        echo "=== pool check: $POOL_HOSTPORT unreachable over TLS, trying $alt ==="
        _tls_probe "$alt"; st=$?
        if [ "$st" != 2 ]; then
          POOL="$(echo "$POOL" | sed "s#$POOL_HOSTPORT#$alt#")"; POOL_HOSTPORT="$alt"; KRIG_HOSTPORT="$alt"
        fi
      fi
    fi
    case "$st" in
      0) echo "=== pool check: TLS handshake and certificate OK ($POOL_HOSTPORT) ===" ;;
      1) POOL_STATE=intercepted
         echo "=== pool check: TLS handshake works but the certificate does NOT verify ($POOL_HOSTPORT) - this network intercepts TLS ==="
         echo "=== pool check: SRBMiner/BzMiner can mine through it; krig would refuse the pool, so krig is skipped on this host ==="
         KRIG_OK=0 ;;
      *) POOL_STATE=unreachable
         echo "=== pool check: no TLS handshake to $POOL_HOSTPORT (curl exit $_tls_rc) - this host cannot reach the pool ===" ;;
    esac
  else
    t="$(curl -s -o /dev/null --max-time 6 -w '%{time_connect}' "telnet://$POOL_HOSTPORT" 2>/dev/null </dev/null)"
    ms="$(echo "${t:-0}" | awk '{ printf "%d", $1 * 1000 }')"
    if [ "$ms" -gt 0 ]; then
      echo "=== pool check: TCP connect OK ($POOL_HOSTPORT, ${ms} ms) ==="
    else
      POOL_STATE=unreachable
      echo "=== pool check: cannot connect to $POOL_HOSTPORT - this host cannot reach the pool ==="
    fi
  fi
  [ "$POOL_STATE" = unreachable ] && return 1
  return 0
}

# _tls_probe HOST:PORT -> 0 ok, 1 handshake-but-no-verify, 2 no handshake.
# curl treats the stratum server as an HTTPS server that sends no HTTP reply:
# exit 52/56/55 after a completed handshake are all "ok" here.
_tls_probe() {
  curl -s -o /dev/null --max-time 8 "https://$1/" 2>/dev/null; _tls_rc=$?
  case "$_tls_rc" in
    0|52|55|56|18|8) return 0 ;;
    60|51|58|59)     # certificate problem: does a handshake work at all?
      curl -s -o /dev/null --max-time 8 -k "https://$1/" 2>/dev/null; _tls_rc2=$?
      case "$_tls_rc2" in 0|52|55|56|18|8) return 1 ;; *) _tls_rc=$_tls_rc2; return 2 ;; esac ;;
    *) return 2 ;;
  esac
}

# Convenience for the entrypoints: check, and hand the node back if the pool
# is unreachable (falls through with a warning when the IMDS isn't there).
pool_check_or_reallocate() {
  pool_check && return 0
  if salad_reallocate "pool $POOL_HOSTPORT unreachable from this host (curl exit ${_tls_rc:-?})"; then
    isleep 180
    echo "=== still here after 180s - Salad did not stop us; exiting so the group restarts ==="
    exit 1
  fi
  echo "=== continuing anyway (IMDS unavailable); the miners will most likely all time out ==="
  return 1
}

# ---------------------------------------------------------------------------
# Miner order for the detected vendor.
#   MINERS          user override: kept, minus miners that cannot run on this vendor
#   MINERS_NVIDIA   default order on NVIDIA (default: green peak srb bz krig)
#   MINERS_AMD      default order on AMD (default: redpearl srb krig)
# ---------------------------------------------------------------------------
miner_vendor_ok() {
  case "$1:$MINER_VENDOR" in
    green:amd|peak:amd|redpearl:nvidia) return 1 ;;
  esac
  return 0
}

select_miners() {
  if [ -n "${MINERS:-}" ]; then
    _keep=""; _drop=""
    for _m in $MINERS; do
      if miner_vendor_ok "$_m"; then _keep="${_keep:+$_keep }$_m"; else _drop="${_drop:+$_drop }$_m"; fi
    done
    MINERS="$_keep"
    [ -n "$_drop" ] && echo "=== MINERS: dropped $_drop (not for $MINER_VENDOR) ==="
  elif [ "$MINER_VENDOR" = amd ]; then
    MINERS="${MINERS_AMD:-redpearl srb krig}"
  else
    MINERS="${MINERS_NVIDIA:-green peak srb bz krig}"
  fi
}

# ---------------------------------------------------------------------------
# Miners
# ---------------------------------------------------------------------------
# Print the miner command for a given name. Every miner spells the algorithm
# differently, so it is hardcoded per miner rather than taken from an env var:
#   peak    --coin pearl
#   krig    --coin pearl        (aliases: prl, pearlhash)
#   srb     --algorithm pearlhash
#   bz      -a pearl
#   wildrig --algo pearlhash
#   green   --prl               (redPeaRL GeForce edition)
#   redpearl --prl --no-cpu --gpu-no-tune   (redPeaRL Radeon edition)
miner_cmd() {
  if [ "$MINER_VENDOR" = nvidia ]; then
    krig_backend="--no-rocm"; wildrig_platform="nvidia"
  else
    krig_backend="--no-cuda"; wildrig_platform="amd"
  fi
  case "$1" in
    redpearl|green)
      # redPeaRL (Radeon edition: redpearl, GeForce edition: green) reads
      # redpearl.toml next to the binary; flags override it and RP_* environment
      # variables sit in between. It takes a URL pool as --daemon-address plus
      # --port, so split the port off POOL. It does not mine until the EULA is
      # accepted: RP_ACCEPT_EULA=true does that without a terminal.
      # RP_STATS=false turns off its usage-stats reports, and RP_LOG_FILE=off
      # stops it writing miner.log next to the binary (stdout is what the
      # entrypoint reads). The Radeon edition's own launcher also passes
      # --no-cpu and --gpu-no-tune.
      rp_url="$POOL"; rp_port=""
      case "$POOL_HOSTPORT" in
        *:*) rp_port="${POOL_HOSTPORT##*:}"; rp_url="${POOL%:*}" ;;
      esac
      if [ "$1" = redpearl ]; then rp_extra="--no-cpu --gpu-no-tune"; rp_args="${REDPEARL_EXTRA_ARGS:-}"
      else rp_extra=""; rp_args="${GREEN_EXTRA_ARGS:-}"; fi
      echo RP_ACCEPT_EULA=true RP_STATS=false RP_LOG_FILE=off \
        "$MINER_ROOT/$1/redpearl-miner" --prl ${rp_extra:+$rp_extra} --daemon-address "$rp_url" ${rp_port:+--port "$rp_port"} \
        --wallet "$WALLET" --worker-name "$WORKER_NAME" --password x \
        $rp_args
      ;;
    peak)
      # PeakMiner auto-detects TLS/SSL from POOL (or honours stratum+ssl://).
      # -u is sent verbatim, so WALLET.WORKER works across Kryptex and HeroMiners.
      echo "$MINER_ROOT/peak/peakminer" --coin "${PEAK_COIN:-pearl}" -o "$POOL" -u "$USER_ARG" -p x \
        --no-color --no-tips -i "${PEAK_STATUS_INTERVAL:-60}" ${PEAK_EXTRA_ARGS:-}
      ;;
    krig)
      # krig's own docs use WALLET/WORKER, not WALLET.WORKER. KRIG_COIN: pearl (default) or
      # quantus (QTC, e.g. POOL=stratum+ssl://qtc-us.kryptex.network:8049 and a QTC WALLET).
      echo "$MINER_ROOT/krig/krig-miner" --coin "${KRIG_COIN:-pearl}" -o "$KRIG_HOSTPORT" -u "$WALLET/$WORKER_NAME" -p x \
        --no-tui "$krig_backend" ${KRIG_EXTRA_ARGS:-}
      ;;
    srb)
      echo "$MINER_ROOT/srb/SRBMiner-MULTI" --algorithm pearlhash --pool "$POOL_HOSTPORT" $SRB_TLS \
        --wallet "$USER_ARG" --password x --disable-cpu \
        ${SRB_EXTRA_ARGS:-}
      ;;
    bz)
      # BzMiner reprints a ~15-line device table every 30 s by default. Five
      # nodes of that fill Salad's 1000-row group log view in ~20 minutes and
      # it stops scrolling. Its one-line "pearl hashrate N shares=N" summary
      # still comes every 60 s, which is all the detector/parser need, so
      # print the table every 5 min in production (bench.sh uses 60 s).
      echo "$MINER_ROOT/bz/bzminer" -a pearl -p "$POOL" -w "$WALLET" --worker "$WORKER_NAME" \
        --pass x --cpu 0 --no-color --log-table-interval "${BZ_TABLE_INTERVAL_MS:-300000}" \
        ${BZ_EXTRA_ARGS:-}
      ;;
    wildrig)
      echo "$MINER_ROOT/wildrig/wildrig-multi" --algo pearlhash --url "$POOL" --user "$USER_ARG" \
        --pass x --opencl-platforms "$wildrig_platform" --no-adl --no-igcl --no-sysfs \
        ${WILDRIG_EXTRA_ARGS:-}
      ;;
    *)
      echo "echo unknown miner '$1'; false"
      ;;
  esac
}

# Devfee in percent. Devfee is taken as mining time, so a miner's reported
# hashrate has to be scaled by (100 - devfee) to compare what actually pays.
miner_devfee() {
  case "$1" in
    green)   echo 1 ;;   # redPeaRL GeForce edition (green)
    redpearl) echo 1 ;;  # redPeaRL Radeon edition
    peak)    echo 2 ;;   # PeakMiner pearlhash
    krig)    echo 0 ;;   # Kryptex's own miner
    srb)     echo 2 ;;   # SRBMiner-MULTI pearlhash
    bz)      echo 2 ;;   # BzMiner pearl
    wildrig) echo 0 ;;   # WildRig pearlhash (0% "on the miner side")
    *)       echo 0 ;;
  esac
}

# Why a miner can't run here, or empty if it can.
miner_skip_reason() {
  if [ ! -d "$MINER_ROOT/$1" ]; then
    echo "not installed in this image"
  elif [ "$1" = krig ] && [ "${KRIG_OK:-0}" = 0 ]; then
    echo "only works with Kryptex pools (POOL=$POOL)"
  elif [ "$1" = redpearl ] && [ "$MINER_VENDOR" != amd ]; then
    echo "redPeaRL Radeon edition is AMD RX 9070 XT / RX 9060 XT only"
  elif [ "$1" = redpearl ]; then
    # gfx1201 (RX 9070 XT) / gfx1200 (RX 9060 XT) only, from rocminfo / clinfo.
    case "${GPU_DESC:-}" in
      gfx1200|gfx1201) ;;
      *) echo "redPeaRL Radeon edition requires an RX 9070 XT / RX 9060 XT (found ${GPU_DESC:-unknown})" ;;
    esac
  elif [ "$1" = green ] && [ "$MINER_VENDOR" != nvidia ]; then
    echo "redPeaRL green is NVIDIA RTX 50-series only"
  elif [ "$1" = green ]; then
    # GeForce RTX 50-series (compute capability 12.0) only. Prefer the compute
    # capability nvidia-smi reports (GPU_CC, set by gpu_check); otherwise the
    # card name, which must be a GeForce RTX 50xx ("RTX 5000 Ada" is not one).
    # No GPU identified -> skip too, so the next miner starts.
    if [ -n "${GPU_CC:-}" ]; then
      case "$GPU_CC" in
        12.0*) ;;
        *) echo "redPeaRL green requires an RTX 50-series GPU, compute capability 12.0 (found ${GPU_DESC:-unknown}, cc $GPU_CC)" ;;
      esac
    else
      case "${GPU_DESC:-}" in
        *"GeForce RTX 50"[0-9][0-9]*) ;;
        *) echo "redPeaRL green requires an RTX 50-series GPU (found ${GPU_DESC:-unknown})" ;;
      esac
    fi
  elif [ "$1" = peak ] && [ "$MINER_VENDOR" != nvidia ]; then
    echo "PeakMiner pearlhash is NVIDIA-only"
  elif [ "$1" = peak ]; then
    case "${GPU_DESC:-}" in
      *GTX*) echo "PeakMiner pearlhash requires RTX 20xx/30xx/40xx/50xx (found $GPU_DESC)" ;;
    esac
  fi
}

# ---------------------------------------------------------------------------
# Log parsers. All take a log file path.
# ---------------------------------------------------------------------------
# Accepted-share detector. Each miner words it differently, and miners also
# print periodic stats containing "accepted" with a zero count, which must
# NOT count:
#   krig     "share accepted: GPU0 108ms"              -> counts
#   krig     "shares: 0 accepted 0 stale 0 rejected"   -> must not count
#   SRBMiner "GPU0[t0] share accepted [ 70ms]"         -> counts
#   WildRig  "Accepted: -" (stats table)               -> must not count
# Rules: "N accepted" needs N>0, "Accepted: N" needs N>0, and anything else
# must be share wording - never bare "accept" (that matched "accepting jobs"
# / "accepted connection" and could lock MINERS onto a miner that isn't hashing).
#   BzMiner  "pearl hashrate 34.12th  shares=0"       -> must not count (seen on Salad)
#   BzMiner  "... shares=3"                            -> counts
#   PeakMiner "Total  65.3 TH/s  0 / 0  ..."           -> must not count
#   PeakMiner "Total  65.3 TH/s  98 / 0  ..."          -> counts
#   redPeaRL  "Stratum: share accepted (57 ms)"        -> counts
has_accepted() {
  grep -iE 'accept|shares=|total[[:space:]].*[kmgtp]?h/s' "$1" 2>/dev/null \
    | grep -viE 'no accepted|not accepted|accepting|accepted connection' \
    | awk '
      { l = tolower($0); gsub(/\033\[[0-9;]*[a-z]/, "", l) }
      l ~ /shares=[0-9]+/      { if (l ~ /shares=[1-9]/) found = 1; next }
      l ~ /[0-9]+ accepted/    { if (l ~ /(^|[^0-9.])[1-9][0-9]* accepted/) found = 1; next }
      l ~ /accepted:? *[-0-9]/ { if (l ~ /accepted:? *[1-9]/) found = 1; next }
      l ~ /total[ \t]+[0-9]+(\.[0-9]+)? *[kmgtp]?h\/s[ \t]+[0-9]+ *\/ *[0-9]+/ {
        if (l ~ /total[ \t]+[0-9]+(\.[0-9]+)? *[kmgtp]?h\/s[ \t]+[1-9][0-9]* *\/ *[0-9]+/) found = 1; next
      }
      l ~ /shares? accepted|accepted shares?|accepted \(|accepted \[|accepted!/ { found = 1 }
      END { exit found ? 0 : 1 }'
}

# Best-effort accepted-share COUNT, same rules as has_accepted: the highest
# running counter seen ("N accepted" / "Accepted: N" / PeakMiner "Total ... N / M"),
# or the number of per-share lines, whichever is larger.
accepted_counts() {
  grep -iE 'accept|shares=|total[[:space:]].*[kmgtp]?h/s' "$1" 2>/dev/null \
    | grep -viE 'no accepted|not accepted|accepting|accepted connection' \
    | awk '
      { l = tolower($0); gsub(/\033\[[0-9;]*[a-z]/, "", l) }
      l ~ /shares=[0-9]+/ {
        match(l, /shares=[0-9]+/); s = substr(l, RSTART + 7, RLENGTH - 7) + 0
        if (s > maxc) maxc = s; next }
      l ~ /[0-9]+ accepted/ {
        match(l, /[0-9]+ accepted/); n = substr(l, RSTART, RLENGTH) + 0
        if (n > maxc) maxc = n; next }
      l ~ /accepted:? *[0-9]+/ {
        match(l, /accepted:? *[0-9]+/); s = substr(l, RSTART, RLENGTH); gsub(/[^0-9]/, "", s)
        if (s + 0 > maxc) maxc = s + 0; next }
      l ~ /total[ \t]+[0-9]+(\.[0-9]+)? *[kmgtp]?h\/s[ \t]+[0-9]+ *\/ *[0-9]+/ {
        sub(/^.*h\/s[ \t]+/, "", l); n = l + 0
        if (n > maxc) maxc = n; next }
      l ~ /shares? accepted|accepted shares?|accepted \(|accepted \[|accepted!/ { cnt++ }
      END { print cnt + 0, maxc + 0 }'
}
count_accepted() {
  accepted_counts "$1" | awk '{ print ($1 > $2 ? $1 : $2) + 0 }'
}

# ---------------------------------------------------------------------------
# Share stall check: once a miner is confirmed, it must keep getting accepted
# shares. If no new accepted share is seen for SHARE_STALL_TIMEOUT seconds the
# miner is killed and the next one is tried, like NO_SHARE_TIMEOUT before the
# first share.
#   SHARE_STALL_TIMEOUT   seconds without a new accepted share (1800, 0 disables)
# Usage, from the miner loop once the miner is confirmed, BEFORE the miner log
# is truncated: share_stall_tick MINER_LOG  (returns 1 when stalled)
# share_stall_reset when a miner is confirmed.
# ---------------------------------------------------------------------------
SS_LAST=0; SS_MAX=0
share_stall_reset() { SS_LAST="$(date +%s)"; SS_MAX=0; }
share_stall_tick() {
  t="${SHARE_STALL_TIMEOUT:-1800}"
  case "$t" in ''|0|*[!0-9]*) return 0 ;; esac
  now="$(date +%s)"
  [ "$SS_LAST" = 0 ] && SS_LAST="$now"
  set -- $(accepted_counts "$1")
  cnt="${1:-0}"; maxc="${2:-0}"
  if [ "$cnt" -gt 0 ] || [ "$maxc" -gt "$SS_MAX" ]; then
    SS_LAST="$now"
  fi
  [ "$maxc" -gt 0 ] && SS_MAX="$maxc"
  if [ $((now - SS_LAST)) -ge "$t" ]; then
    echo "=== no new accepted share for $((now - SS_LAST))s (SHARE_STALL_TIMEOUT=${t}) ==="
    return 1
  fi
  return 0
}

# Reported hashrate in TH/s: prints "<median> <samples>". Each miner prints
# its rate differently, so this is deliberately loose. Formats seen on Salad:
#   green    "redPeaRL 8.0.1-green | 178.0 TH/s | 177.6 avg 15m | A 92 R 0 | ..."
#            (the first rate on the line is the current one; "avg" has no unit)
#   peak     "Total       65.3 TH/s   98 / 0   eff 100.0%   42W   1554 GH/W"
#            plus per-GPU rows (Total wins so GPUs are not double-counted)
#   krig     "Total: 51.87 TH/s shares: 0 accepted ..."   and a per-GPU line
#   SRBMiner "#0  Radeon RX 9060 XT   42.27 TH/s ..."     plus "1 hr 0.00 H/s"
#            averages that are zero until the window fills
#   BzMiner  "| smry | ... | 34.07th | ..."  and  "pearl hashrate 34.12th"
#            (unit "th" with no "/s"; "pool hr | --" columns have no number)
#   WildRig  "n/a TH/s" when it can't hash; documented "speed 10s/60s/15m
#            51.0 50.9 n/a TH/s" has the number well before the unit
# Rules:
#   * ANSI colour codes are stripped first (SRBMiner and WildRig use them)
#   * lines about the network/pool rate are skipped
#   * "<number> <unit>H/s" or "<number><k|m|g|t|p>h" anywhere is a sample;
#     on a "speed" line without one, the first numeric token after "speed"
#   * zero samples are dropped (SRBMiner's unfilled averages)
#   * if any line says "total" or "smry", only those lines are used (krig and
#     BzMiner print a per-GPU line AND a summary line; don't double count)
#   * the first SKIP samples are dropped as warm-up, then the median is taken
# Usage: parse_hashrate FILE [SKIP]
parse_hashrate() {
  awk -v skip="${2:-2}" '
    function mult(u) {
      u = tolower(u)
      if (u ~ /^ph/) return 1000
      if (u ~ /^th/) return 1
      if (u ~ /^gh/) return 0.001
      if (u ~ /^mh/) return 0.000001
      if (u ~ /^kh/) return 0.000000001
      return 0.000000000001
    }
    {
      l = tolower($0)
      gsub(/\033\[[0-9;]*[a-z]/, "", l)
      if (l !~ /h\/s|[0-9][kmgtp]h([^a-z]|$)/) next
      if (l ~ /network|difficulty|pool hashrate|pool speed/) next
      v = ""; u = ""
      # The BzMiner summary row has "| pool hr | miner hr |" - two rates, and
      # the pool-side estimate comes first ("148.54th | 126.66th"). We want
      # the figure the miner measured itself, so on those rows take the LAST
      # rate found. (No apostrophes in here: this is inside a single-quoted
      # shell string.)
      rest = l; last = ""
      while (match(rest, /[0-9]+(\.[0-9]+)? *[kmgtp]?h\/s/) || match(rest, /[0-9]+(\.[0-9]+)?[kmgtp]h([^a-z]|$)/)) {
        last = substr(rest, RSTART, RLENGTH)
        if (l !~ /smry|miner hr/) break
        rest = substr(rest, RSTART + RLENGTH)
      }
      if (last != "") {
        s = last
        match(s, /[0-9]+(\.[0-9]+)?/); v = substr(s, RSTART, RLENGTH)
        u = substr(s, RSTART + RLENGTH); gsub(/^ +/, "", u)
      } else if (l ~ /speed/) {
        n = split(l, tok, /[ \t]+/); seen = 0
        for (i = 1; i <= n; i++) {
          if (seen && tok[i] ~ /^[0-9]+(\.[0-9]+)?$/) { v = tok[i]; break }
          if (tok[i] ~ /speed/) seen = 1
        }
        if (match(l, /[kmgtp]?h\/s/)) u = substr(l, RSTART, RLENGTH)
      }
      if (v == "") next
      ths = v * mult(u)
      if (ths <= 0) next
      if (l ~ /total|smry|pearl hashrate/) tot[++nt] = ths; else all[++na] = ths
    }
    END {
      if (nt > 0) { n = nt; for (i = 1; i <= n; i++) a[i] = tot[i] }
      else        { n = na; for (i = 1; i <= n; i++) a[i] = all[i] }
      if (n <= skip) { print "0 0"; exit }
      m = 0
      for (i = skip + 1; i <= n; i++) b[++m] = a[i]
      for (i = 2; i <= m; i++) { x = b[i]; j = i - 1; while (j > 0 && b[j] > x) { b[j+1] = b[j]; j-- } b[j+1] = x }
      med = (m % 2) ? b[(m + 1) / 2] : (b[m / 2] + b[m / 2 + 1]) / 2
      printf "%.2f %d\n", med, m
    }' "$1" 2>/dev/null
}
