#!/bin/sh
# Test miner_cmd, miner_devfee, miner_skip_reason, has_accepted, count_accepted,
# and parse_hashrate (common.sh) for redPeaRL green, PeakMiner, SRBMiner, BzMiner, and krig.
# Run with the shell the images use:  dash tests/miner-parsers.sh  (CI: build.yml)
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
. "$here/common.sh"

fails=0
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

assert_eq() {
  name="$1"; want="$2"; got="$3"
  if [ "$got" = "$want" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name: want '$want', got '$got'"
    fails=$((fails + 1))
  fi
}

assert_rc() {
  name="$1"; want="$2"; shift 2
  "$@"
  got=$?
  assert_eq "$name" "$want" "$got"
}

# --- PeakMiner: zero shares must NOT trigger has_accepted ---
cat > "$tmpdir/peak-zero.log" <<'EOF'
GPU Name   Hashrate   Shares ok/inv   Temp   Fan   Pwr   Perf   Mclk   Pclk   Vcore
0 RTX 5090  395.2 TH/s   0 / 0        62C    45%   480W  823 GH/W  810MHz 2400MHz 900mV
Total       395.2 TH/s   0 / 0        eff 100.0%   480W  823 GH/W
EOF
assert_rc "peak 0/0 shares -> has_accepted false" 1 has_accepted "$tmpdir/peak-zero.log"
assert_eq "peak 0/0 shares -> count_accepted 0" "0" "$(count_accepted "$tmpdir/peak-zero.log")"

# --- PeakMiner: accepted shares in Total row + hashrate parsing ---
cat > "$tmpdir/peak-ok.log" <<'EOF'
0 RTX 5060  65.3 TH/s   12 / 0        46C    31%   42W   1554 GH/W  810MHz 2145MHz  735mV
Total       65.3 TH/s   12 / 0        eff 100.0%   42W   1554 GH/W
0 RTX 5060  66.1 TH/s   45 / 0        47C    32%   43W   1537 GH/W  810MHz 2145MHz  735mV
Total       66.1 TH/s   45 / 0        eff 100.0%   43W   1537 GH/W
0 RTX 5060  67.0 TH/s   98 / 0        47C    32%   43W   1558 GH/W  810MHz 2145MHz  735mV
Total       67.0 TH/s   98 / 0        eff 100.0%   43W   1558 GH/W
EOF
assert_rc "peak 98/0 shares -> has_accepted true" 0 has_accepted "$tmpdir/peak-ok.log"
assert_eq "peak 98/0 shares -> count_accepted 98" "98" "$(count_accepted "$tmpdir/peak-ok.log")"
assert_eq "peak hashrate median (skip 0, Total only)" "66.10 3" "$(parse_hashrate "$tmpdir/peak-ok.log" 0)"

# --- PeakMiner: per-share accepted line ---
cat > "$tmpdir/peak-share-line.log" <<'EOF'
[12:00:01] GPU0 Share accepted (42ms)
EOF
assert_rc "peak share accepted line -> has_accepted true" 0 has_accepted "$tmpdir/peak-share-line.log"
assert_eq "peak share accepted line -> count_accepted 1" "1" "$(count_accepted "$tmpdir/peak-share-line.log")"

# --- Existing miners regression check ---
cat > "$tmpdir/krig-zero.log" <<'EOF'
Total: 51.87 TH/s shares: 0 accepted 0 stale 0 rejected
EOF
assert_rc "krig 0 accepted -> has_accepted false" 1 has_accepted "$tmpdir/krig-zero.log"

cat > "$tmpdir/bz-ok.log" <<'EOF'
pearl hashrate 126.66th  shares=3
EOF
assert_rc "bz shares=3 -> has_accepted true" 0 has_accepted "$tmpdir/bz-ok.log"
assert_eq "bz shares=3 -> count_accepted 3" "3" "$(count_accepted "$tmpdir/bz-ok.log")"

# --- miner_devfee & miner_skip_reason for peak ---
assert_eq "peak devfee is 2%" "2" "$(miner_devfee peak)"

mkdir -p "$tmpdir/opt/peak"
MINER_ROOT="$tmpdir/opt"

MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce RTX 5090"
assert_eq "peak allowed on RTX 5090" "" "$(miner_skip_reason peak)"

MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce RTX 3080"
assert_eq "peak allowed on RTX 3080" "" "$(miner_skip_reason peak)"

MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce GTX 1660 Ti"
got_gtx="$(miner_skip_reason peak)"
case "$got_gtx" in
  *RTX*) echo "ok   peak skipped on GTX 1660 Ti" ;;
  *) echo "FAIL peak skipped on GTX 1660 Ti: got '$got_gtx'"; fails=$((fails + 1)) ;;
esac

MINER_VENDOR=amd GPU_DESC="gfx1201"
got_amd="$(miner_skip_reason peak)"
case "$got_amd" in
  *NVIDIA-only*) echo "ok   peak skipped on AMD" ;;
  *) echo "FAIL peak skipped on AMD: got '$got_amd'"; fails=$((fails + 1)) ;;
esac

# --- miner_cmd for peak ---
MINER_VENDOR=nvidia POOL="stratum+ssl://prl.kryptex.network:8048" USER_ARG="prl1ptest.worker1"
cmd="$(miner_cmd peak)"
case "$cmd" in
  *"/opt/peak/peakminer --coin pearl -o stratum+ssl://prl.kryptex.network:8048 -u prl1ptest.worker1 -p x --no-color --no-tips"*)
    echo "ok   peak miner_cmd format" ;;
  *)
    echo "FAIL peak miner_cmd format: got '$cmd'"; fails=$((fails + 1)) ;;
esac

# --- redPeaRL green: status line, share line, devfee, skip rule, command ---
# Status-line and share-line wording from the 8.0.1-green HELP.md.
cat > "$tmpdir/green-ok.log" <<'EOF'
redPeaRL 8.0.1-green x86-64-v2
GPU 0: NVIDIA GeForce RTX 5070 Ti
self-test: PASS (GPU 0, sm_120)
mining started - status every 10 s
redPeaRL 8.0.1-green | 170.0 TH/s | 169.0 avg 15m | A 0 R 0 | 620 GH/J 278 W 2.80 GHz | 64C 55% fan
Stratum: share accepted (57 ms)
redPeaRL 8.0.1-green | 178.0 TH/s | 177.6 avg 15m | A 92 R 0 | 640 GH/J 278 W 2.80 GHz | 64C 55% fan
redPeaRL 8.0.1-green | 180.0 TH/s | 178.1 avg 15m | A 93 R 0 | 645 GH/J 279 W 2.80 GHz | 64C 55% fan
EOF
assert_rc "green share accepted line -> has_accepted true" 0 has_accepted "$tmpdir/green-ok.log"
assert_eq "green share accepted line -> count_accepted 1" "1" "$(count_accepted "$tmpdir/green-ok.log")"
assert_eq "green hashrate median (skip 0, current rate not avg)" "178.00 3" "$(parse_hashrate "$tmpdir/green-ok.log" 0)"

cat > "$tmpdir/green-zero.log" <<'EOF'
redPeaRL 8.0.1-green | 170.0 TH/s | 169.0 avg 15m | A 0 R 0 | 620 GH/J 278 W 2.80 GHz | 64C 55% fan
EOF
assert_rc "green A 0 status line -> has_accepted false" 1 has_accepted "$tmpdir/green-zero.log"
assert_eq "green A 0 status line -> count_accepted 0" "0" "$(count_accepted "$tmpdir/green-zero.log")"

assert_eq "green devfee is 1%" "1" "$(miner_devfee green)"

mkdir -p "$tmpdir/opt/green"
MINER_ROOT="$tmpdir/opt"

MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce RTX 5090"
assert_eq "green allowed on RTX 5090" "" "$(miner_skip_reason green)"
MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce RTX 5070 Laptop GPU"
assert_eq "green allowed on RTX 5070 Laptop" "" "$(miner_skip_reason green)"
MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce RTX 5060 Ti"
assert_eq "green allowed on RTX 5060 Ti" "" "$(miner_skip_reason green)"

for g in "NVIDIA GeForce RTX 4090" "NVIDIA GeForce RTX 3080" "NVIDIA GeForce GTX 1660 Ti" ""; do
  MINER_VENDOR=nvidia GPU_DESC="$g"
  case "$(miner_skip_reason green)" in
    *"RTX 50-series"*) echo "ok   green skipped on '${g:-unknown}'" ;;
    *) echo "FAIL green skipped on '${g:-unknown}': got '$(miner_skip_reason green)'"; fails=$((fails + 1)) ;;
  esac
done

MINER_VENDOR=amd GPU_DESC="gfx1201"
case "$(miner_skip_reason green)" in
  *"RTX 50-series only"*) echo "ok   green skipped on AMD" ;;
  *) echo "FAIL green skipped on AMD: got '$(miner_skip_reason green)'"; fails=$((fails + 1)) ;;
esac

MINER_VENDOR=nvidia POOL="stratum+ssl://prl.kryptex.network:8048" POOL_HOSTPORT="prl.kryptex.network:8048" \
  WALLET="prl1ptest" WORKER_NAME="worker1"
cmd="$(miner_cmd green)"
want="RP_ACCEPT_EULA=true RP_STATS=false RP_LOG_FILE=off $tmpdir/opt/green/redpearl-miner --prl --daemon-address stratum+ssl://prl.kryptex.network --port 8048 --wallet prl1ptest --worker-name worker1 --password x"
assert_eq "green miner_cmd format" "$want" "$cmd"

POOL="stratum+tcp://ca.pearl.herominers.com:1200" POOL_HOSTPORT="ca.pearl.herominers.com:1200"
cmd="$(miner_cmd green)"
case "$cmd" in
  *"--daemon-address stratum+tcp://ca.pearl.herominers.com --port 1200 "*) echo "ok   green miner_cmd plain TCP pool" ;;
  *) echo "FAIL green miner_cmd plain TCP pool: got '$cmd'"; fails=$((fails + 1)) ;;
esac

# --- redPeaRL Radeon edition (redpearl): status line, share line, devfee, skip rule, command ---
# Status-line wording from the Radeon edition HELP.md.
cat > "$tmpdir/redpearl-ok.log" <<'EOF'
redPeaRL 0.7.0-beta.6 | 144.6 TH/s | 144.3 avg 15m | A 70 R 0 | 502 GH/J 288 W 2.53 GHz 750 mV | 54C hot 85C mem 82C fan 1033 rpm
Stratum: share accepted (57 ms)
EOF
assert_rc "redpearl share accepted line -> has_accepted true" 0 has_accepted "$tmpdir/redpearl-ok.log"
assert_eq "redpearl share accepted line -> count_accepted 1" "1" "$(count_accepted "$tmpdir/redpearl-ok.log")"
assert_eq "redpearl hashrate" "144.60 1" "$(parse_hashrate "$tmpdir/redpearl-ok.log" 0)"
cat > "$tmpdir/redpearl-zero.log" <<'EOF'
redPeaRL 0.7.0-beta.6 | 144.6 TH/s | 144.3 avg 15m | A 0 R 0 | 502 GH/J 288 W 2.53 GHz 750 mV | 54C hot 85C mem 82C fan 1033 rpm
EOF
assert_rc "redpearl A 0 status line -> has_accepted false" 1 has_accepted "$tmpdir/redpearl-zero.log"
assert_eq "redpearl devfee is 1%" "1" "$(miner_devfee redpearl)"

mkdir -p "$tmpdir/opt/redpearl"
MINER_VENDOR=amd GPU_DESC="gfx1201"
assert_eq "redpearl allowed on gfx1201 (RX 9070 XT)" "" "$(miner_skip_reason redpearl)"
MINER_VENDOR=amd GPU_DESC="gfx1200"
assert_eq "redpearl allowed on gfx1200 (RX 9060 XT)" "" "$(miner_skip_reason redpearl)"
for g in gfx1100 gfx1030 ""; do
  MINER_VENDOR=amd GPU_DESC="$g"
  case "$(miner_skip_reason redpearl)" in
    *"RX 9070 XT / RX 9060 XT"*) echo "ok   redpearl skipped on '${g:-unknown}'" ;;
    *) echo "FAIL redpearl skipped on '${g:-unknown}': got '$(miner_skip_reason redpearl)'"; fails=$((fails + 1)) ;;
  esac
done
MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce RTX 5090"
case "$(miner_skip_reason redpearl)" in
  *"RX 9070 XT / RX 9060 XT only"*) echo "ok   redpearl skipped on NVIDIA" ;;
  *) echo "FAIL redpearl skipped on NVIDIA: got '$(miner_skip_reason redpearl)'"; fails=$((fails + 1)) ;;
esac

MINER_VENDOR=amd POOL="stratum+ssl://prl.kryptex.network:8048" POOL_HOSTPORT="prl.kryptex.network:8048" \
  WALLET="prl1ptest" WORKER_NAME="worker1"
cmd="$(miner_cmd redpearl)"
want="RP_ACCEPT_EULA=true RP_STATS=false RP_LOG_FILE=off $tmpdir/opt/redpearl/redpearl-miner --prl --no-cpu --gpu-no-tune --daemon-address stratum+ssl://prl.kryptex.network --port 8048 --wallet prl1ptest --worker-name worker1 --password x"
assert_eq "redpearl miner_cmd format" "$want" "$cmd"

# --- redPeaRL green: RTX 5000 Ada is not an RTX 50-series card ---
unset GPU_CC
MINER_VENDOR=nvidia GPU_DESC="NVIDIA RTX 5000 Ada Generation"
case "$(miner_skip_reason green)" in
  *"RTX 50-series"*) echo "ok   green skipped on RTX 5000 Ada (by name)" ;;
  *) echo "FAIL green skipped on RTX 5000 Ada (by name): got '$(miner_skip_reason green)'"; fails=$((fails + 1)) ;;
esac
MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce RTX 5090" GPU_CC="8.9"
case "$(miner_skip_reason green)" in
  *"compute capability 12.0"*) echo "ok   green skipped when compute capability is 8.9" ;;
  *) echo "FAIL green skipped when compute capability is 8.9: got '$(miner_skip_reason green)'"; fails=$((fails + 1)) ;;
esac
MINER_VENDOR=nvidia GPU_DESC="NVIDIA GeForce RTX 5080" GPU_CC="12.0"
assert_eq "green allowed when compute capability is 12.0" "" "$(miner_skip_reason green)"
unset GPU_CC

if [ "$fails" -gt 0 ]; then
  echo "$fails case(s) failed"
  exit 1
fi
echo "all miner-parsers cases passed"
