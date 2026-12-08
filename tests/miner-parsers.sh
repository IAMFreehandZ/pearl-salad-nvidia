#!/bin/sh
# Test miner_cmd, miner_devfee, miner_skip_reason, has_accepted, count_accepted,
# and parse_hashrate (common.sh) for PeakMiner, SRBMiner, BzMiner, and krig.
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

if [ "$fails" -gt 0 ]; then
  echo "$fails case(s) failed"
  exit 1
fi
echo "all miner-parsers cases passed"
