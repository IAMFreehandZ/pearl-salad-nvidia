#!/bin/sh
# Test the share stall check (share_stall_tick) in common.sh with a fake clock.
# Run with the shell the images use:  dash tests/share-stall.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
. "$here/common.sh"

fails=0
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
log="$tmpdir/log"
NOW=1000
date() { echo "$NOW"; }

tick() {  # tick NAME WANT(0|1) LINE...
  name="$1"; want="$2"; shift 2
  : > "$log"; for l in "$@"; do printf '%s\n' "$l" >> "$log"; done
  if share_stall_tick "$log" >/dev/null; then got=0; else got=1; fi
  if [ "$got" = "$want" ]; then echo "ok   $name"; else echo "FAIL $name (want $want got $got)"; fails=$((fails + 1)); fi
}

SHARE_STALL_TIMEOUT=600
# per-share lines (redPeaRL)
share_stall_reset
NOW=1300; tick "event line resets clock" 0 "Stratum: share accepted (57 ms)"
NOW=1850; tick "550s quiet ok" 0 "redPeaRL 8.0.1-green | 178.0 TH/s | 177.6 avg 15m | A 92 R 0"
NOW=1900; tick "600s quiet stalls" 1 "redPeaRL 8.0.1-green | 178.0 TH/s | 177.6 avg 15m | A 92 R 0"
# running counter (PeakMiner)
NOW=1000; share_stall_reset
NOW=1100; tick "counter 98 first" 0 "Total       65.3 TH/s   98 / 0   eff 100.0%"
NOW=1650; tick "counter same, 550s since reset" 0 "Total       65.3 TH/s   98 / 0   eff 100.0%"
NOW=1750; tick "counter rises" 0 "Total       65.3 TH/s   99 / 0   eff 100.0%"
NOW=2349; tick "counter flat 599s" 0 "Total       65.3 TH/s   99 / 0   eff 100.0%"
NOW=2350; tick "counter flat 600s stalls" 1 "Total       65.3 TH/s   99 / 0   eff 100.0%"
# BzMiner shares=N
NOW=1000; share_stall_reset
NOW=1500; tick "bz shares=3" 0 "pearl hashrate 34.12th  shares=3"
NOW=2200; tick "bz shares=3 flat 700s stalls" 1 "pearl hashrate 34.12th  shares=3"
# empty log
NOW=1000; share_stall_reset
NOW=1599; tick "empty 599s" 0
NOW=1600; tick "empty 600s stalls" 1
# disabled
SHARE_STALL_TIMEOUT=0
NOW=1000; share_stall_reset
NOW=99999; tick "disabled" 0

[ "$fails" -eq 0 ] && echo "all share-stall tests passed" || { echo "$fails share-stall test(s) failed"; exit 1; }
