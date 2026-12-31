#!/bin/sh
# Test GPU vendor detection (detect_vendor) and the per-vendor miner order
# (select_miners) in common.sh, with stubbed nvidia-smi / rocminfo on PATH.
# Run with the shell the images use:  dash tests/vendor-detect.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
. "$here/common.sh"

fails=0
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
mkdir -p "$tmpdir/none" "$tmpdir/nv" "$tmpdir/amd" "$tmpdir/both"

cat > "$tmpdir/nv/nvidia-smi" <<'EOF'
#!/bin/sh
echo "NVIDIA GeForce RTX 5080"
EOF
cat > "$tmpdir/amd/rocminfo" <<'EOF'
#!/bin/sh
echo "  Name:                    gfx1201"
echo "  Marketing Name:          AMD Radeon RX 9070 XT"
EOF
cp "$tmpdir/nv/nvidia-smi" "$tmpdir/both/nvidia-smi"
cp "$tmpdir/amd/rocminfo" "$tmpdir/both/rocminfo"
chmod +x "$tmpdir"/*/nvidia-smi "$tmpdir"/*/rocminfo 2>/dev/null

assert_eq() {
  name="$1"; want="$2"; got="$3"
  if [ "$got" = "$want" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name: want '$want', got '$got'"
    fails=$((fails + 1))
  fi
}

# detect CASE_DIR [VAR=VALUE ...] -> prints MINER_VENDOR
detect() {
  d="$1"; shift
  ( unset GPU_VENDOR MINER_VENDOR MINERS
    PATH="$tmpdir/$d:/usr/bin:/bin"; export PATH
    for kv in "$@"; do export "${kv?}"; done
    detect_vendor >/dev/null
    printf '%s' "$MINER_VENDOR" )
}

assert_eq "GPU_VENDOR=amd overrides an NVIDIA card" "amd" "$(detect nv GPU_VENDOR=amd)"
assert_eq "GPU_VENDOR=nvidia overrides an AMD card" "nvidia" "$(detect amd GPU_VENDOR=nvidia)"
assert_eq "nvidia-smi lists a card -> nvidia" "nvidia" "$(detect nv)"
assert_eq "rocminfo lists gfx1201 -> amd" "amd" "$(detect amd)"
assert_eq "both seen -> nvidia" "nvidia" "$(detect both)"
assert_eq "invalid GPU_VENDOR is ignored" "amd" "$(detect amd GPU_VENDOR=intel)"
assert_eq "nothing seen, MINER_VENDOR=amd inherited -> amd" "amd" "$(detect none MINER_VENDOR=amd)"
assert_eq "nothing seen, nothing inherited -> nvidia" "nvidia" "$(detect none)"

out="$( (unset GPU_VENDOR; PATH="$tmpdir/both:/usr/bin:/bin"; export PATH; detect_vendor) )"
case "$out" in
  *"AMD also seen"*) echo "ok   both seen -> log mentions the AMD sighting" ;;
  *) echo "FAIL both seen -> log mentions the AMD sighting: got '$out'"; fails=$((fails + 1)) ;;
esac

order() {
  ( unset MINERS MINERS_NVIDIA MINERS_AMD
    for kv in "$@"; do export "${kv?}"; done
    select_miners >/dev/null
    printf '%s' "$MINERS" )
}
assert_eq "NVIDIA default order" "green peak srb bz krig" "$(order MINER_VENDOR=nvidia)"
assert_eq "AMD default order" "redpearl srb krig" "$(order MINER_VENDOR=amd)"
assert_eq "MINERS_NVIDIA default override" "srb bz" "$(order MINER_VENDOR=nvidia MINERS_NVIDIA='srb bz')"
assert_eq "MINERS_AMD default override" "krig srb" "$(order MINER_VENDOR=amd MINERS_AMD='krig srb')"
assert_eq "user MINERS on NVIDIA drops redpearl" "green srb bz" "$(order MINER_VENDOR=nvidia MINERS='green redpearl srb bz')"
assert_eq "user MINERS on AMD drops green and peak" "redpearl srb krig" "$(order MINER_VENDOR=amd MINERS='green peak redpearl srb krig')"
assert_eq "user MINERS on AMD keeps bz if asked" "bz srb" "$(order MINER_VENDOR=amd MINERS='bz srb')"
assert_eq "user MINERS wins over MINERS_AMD" "krig" "$(order MINER_VENDOR=amd MINERS=krig MINERS_AMD='redpearl srb krig')"

if [ "$fails" -gt 0 ]; then
  echo "$fails case(s) failed"
  exit 1
fi
echo "all vendor-detect cases passed"
