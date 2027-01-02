# Pearl (PRL) GPU miner container for SaladCloud — NVIDIA and AMD RDNA4 GPUs

Container image for SaladCloud **NVIDIA** GPU classes (RTX 3060 through
RTX 5090) and **AMD RDNA4** GPU classes (RX 9070 XT, RX 9060 XT) that mines [Pearl](https://pearlchain.live/) (PRL) on the
**pearlhash** proof-of-useful-work algorithm. Sibling of
[pearl-salad](https://github.com/pvandenburg1234-eng/pearl-salad), the AMD /
ROCm image: same miner-probing entrypoint. One image serves both: at start it
checks which GPU it can see and uses the NVIDIA or the AMD miner set (see
[GPU vendor detection](#gpu-vendor-detection)).

NVIDIA is where pearlhash runs best. Public benchmarks (TH/s): RTX 5090 ~320,
RTX 4090 ~230–290, RTX 5080 ~183, RTX 5070 Ti ~137, RTX 3080 ~105. For
comparison the best AMD card, the RX 9070 XT, does ~71.

It bundles six miners and auto-selects the first one that produces an
accepted share on the node it lands on. The default order is
`green peak srb bz krig` on NVIDIA and `redpearl srb krig` on AMD.

0. [redPeaRL GeForce edition](https://github.com/redPeaRL-miner/redpearl-miner-releases-nvidia/releases/tag/v8.0.1-green)
   (`green`) — pearlhash on NVIDIA RTX 50xx (compute capability 12.0), 1%
   devfee. Skipped on other cards.
1. [PeakMiner](https://github.com/peakminer/peakminer) — pearlhash on NVIDIA
   RTX 20xx/30xx/40xx/50xx (2% devfee). Standalone
   Linux binary with CUDA 12 runtime bundled and auto-detected TLS/SSL.
   Automatically skipped on unsupported GTX 10xx/16xx cards so fallback starts
   immediately.
2. [krig-miner](https://github.com/kryptex/krig-miner) — Kryptex's miner,
   CUDA backend, 0% devfee. **Only works with Kryptex's own pool**; it refuses
   every other pool, so the entrypoint skips it unless `POOL` is a
   `kryptex.network` address. **Verified on a Salad RTX 3080 Ti 2026-09-24**
   (16.2 TH/s on a host power-capped to 176 W; see the table below).
3. [SRBMiner-MULTI](https://github.com/doktor83/SRBMiner-Multi) — pearlhash on
   NVIDIA (2% devfee). Big NVIDIA efficiency gains in 3.6.9+. **Verified on a
   Salad RTX 3080 Ti 2026-09-24**: 22.0 TH/s and the first accepted share on
   the same power-capped host. Uses CUDA directly; its OpenCL probe logs
   `CL_UNKNOWN_ERROR`, which is harmless.
4. [BzMiner](https://github.com/bzminer/bzminer) — pearl on NVIDIA (2% devfee).
   **Verified on a Salad RTX 3080 Ti 2026-09-24**: 20.8 TH/s on the same
   power-capped host, `ampere-sm86-direct` profile. Its device table is the
   only place any miner shows the card's clocks and power under Salad.
5. [redPeaRL Radeon edition](https://github.com/redPeaRL-miner/redpearl-miner-releases/releases/tag/v0.7.0-beta.8.8)
   (`redpearl`) — pearlhash on AMD RX 9070 XT / RX 9060 XT (RDNA4), 1% devfee.
   The image includes the ROCm runtime it needs. Skipped on other cards.

WildRig-Multi is **not included** in this image (it is in the AMD sibling).
It is OpenCL-only, with no CUDA path, and NVIDIA's WSL driver ships no OpenCL:
`clinfo` lists zero platforms on Salad NVIDIA nodes, SRBMiner and BzMiner both
log the missing platform before falling back to CUDA, and NVIDIA's CUDA-on-WSL
guide lists OpenCL as not supported. Three Salad hosts, zero hashes, idle
power draw. Removed in v1.4.0.

Once you see `ACCEPTED SHARE - this miner works on this node` in the logs,
please update the list above with the card and hashrate.

| Card (Salad class) | Miner | Rate | Notes | Date |
|---|---|---|---|---|
| RTX 3080 Ti | SRBMiner 3.6.9 | 22.0 TH/s, 1 share in 5 min | host power-capped: 176 W, core 915–990 MHz (card reports 1755 MHz nominal), fan 64%, Ryzen 5 2600 host | 2026-09-24 |
| RTX 3080 Ti | BzMiner 100.36 | 20.8 TH/s, 0 shares | same host | 2026-09-24 |
| RTX 3080 Ti | krig 1.5.2 | 16.2 TH/s, 0 shares | same host; `pattern=H100 (shape rtx-3080)` | 2026-09-24 |
| RTX 3080 Ti | WildRig 0.51.2 | none | no OpenCL under WSL2 | 2026-09-24 |
| RTX 3080 | krig 1.5.2 | 67 TH/s, 0.295 TH/W | production node; host capped at 228 W (~71% of 320 W), core 1155–1200 MHz, fan 56% | 2026-09-24 |
| RTX 3080 | SRBMiner 3.6.9 | **92 TH/s**, 0.404 TH/W | same node and cap; core 1380 MHz. 37% faster than krig on Ampere. | 2026-09-24 |
| RTX 3080 | BzMiner 100.36 | 88.6 TH/s, 0.390 TH/W | same node and cap; core 1350 MHz, 3 shares. 3.6% behind SRBMiner at the same devfee. | 2026-09-24 |
| RTX 3080 Ti (2nd host) | krig 1.5.2 | 88.6 falling to 73 TH/s | slim v1.2.0 bench. Host has a ~70 °C temperature target: the power limit stepped 350 → 308 → 242 → 220 W in the first two minutes under load. Passed the cold startup check; this is what the periodic check (v1.3.0) is for. | 2026-09-24 |
| RTX 3080 Ti (2nd host) | SRBMiner 3.6.9 | 80 TH/s at 219 W | same host, settled at the temperature target. Still ahead of krig. | 2026-09-24 |
| RTX 3080 Ti (2nd host) | BzMiner 100.36 | 75.5 TH/s at 223 W | same host; core 930 MHz. Same ordering as the 3080: SRBMiner > BzMiner > krig on Ampere. | 2026-09-24 |
| RTX 3080 (uncapped host) | SRBMiner 3.6.9 | **113.8 TH/s** at 349.5 W | first full-power Ampere host: core 1680 MHz, 77 °C, fan 58%. Above the ~105 public figure. At $0.06/h Lowest that is ~2.5x return, ahead of the 9070 XT; at $0.087/h Low it is ~1.7x. | 2026-09-24 |
| RTX 3080 (same uncapped host, bench) | BzMiner 100.36 | 110.5 TH/s at ~347 W | core 1650 MHz, 0.318 TH/W. 3% behind SRBMiner in the same bench run, the same gap as on the capped hosts. 1 of 4 NVIDIA hosts uncapped so far. | 2026-09-24 |
| RTX 3080 (same uncapped host, bench) | krig 1.5.2 | 90.8 TH/s at 349 W | core 1560 MHz, 0.260 TH/W, 78 °C. At the same power krig holds 120 MHz less clock than SRBMiner and does 20% less work per watt; its 0% devfee doesn't close a 23% gap. Full-power Ampere order confirmed: srb > bz > krig. | 2026-09-24 |

| RTX 4070 (clean host, bench) | SRBMiner 3.6.9 | 107.6 TH/s at 180 W | core 2385 MHz, 68 °C, fan 32%, 0.60 TH/W. First Ada card: runs at full boost well under its 200 W limit, so owners have little reason to cap it. Middle East host (Kryptex UAE, 21 ms). | 2026-09-24 |
| RTX 4070 (same host, bench) | BzMiner 100.36 | 107.7 TH/s at 180 W | core 2550 MHz, 71 °C, 3 shares in 3 min. Dead heat with SRBMiner on Ada; the 3% Ampere gap does not carry over. | 2026-09-24 |
| RTX 4070 (same host, bench) | krig 1.5.2 | 98.0 TH/s at 172 W | core 2550 MHz, 70 °C, 0.57 TH/W. 91% of the leaders on Ada (80% on Ampere); its 0% devfee still doesn't cover the gap. | 2026-09-24 |

| RTX 5080 Laptop (bench, Low tier) | SRBMiner 3.6.9 | 122.6 TH/s at 150 W | 0.82 TH/W, the best efficiency of any card so far. Core 2050–2080 MHz. Temperature climbed 75 → 82 → 86 °C over the 5-min window at full 150 W. Reported power limit is `[N/A]` (default 80 W shown) - see `POWER_TEMP_MAX`. | 2026-09-25 |
| RTX 5080 Laptop (same host) | BzMiner 100.36 | 119.0 TH/s | `blackwell-sm120-compact` profile, 3 shares. Laptop firmware trimmed it to 140 W / 1985 MHz at 86 °C by minute four. First Blackwell run: the CUDA 12.8 base works. | 2026-09-25 |
| RTX 5080 Laptop (same host) | krig 1.5.2 | no result | refused the pool as "not the official Kryptex PRL pool" on the global endpoint: this host's network intercepts TLS (the region probe read 1–4 ms to every region worldwide; real latency 500 ms). Network, not the card. | 2026-09-25 |
| RTX 5080 Laptop (2nd host, bench) | SRBMiner 3.6.9 | 126.5 TH/s at 158 W | opened at 175 W / 2235 MHz / 85 °C, then the laptop's firmware settled it at ~158 W / 2115 MHz / 86 °C and held there for 15 min with a flat hashrate. **86 °C is this class's steady state, not a fault.** Europe host, 47 ms. | 2026-09-25 |
| RTX 5080 Laptop (2nd host) | BzMiner 100.36 | 124.0 TH/s at 156–162 W | 86 °C throughout, 1 share in 5 min. | 2026-09-25 |
| RTX 5080 Laptop (2nd host) | krig 1.5.2 | 117.1 TH/s at 155 W | 4 shares; 93% of SRBMiner, 6% behind after devfee. Confirms the first host's krig failure was its network, not Blackwell. | 2026-09-25 |
| RTX 3060 Ti (production, Low tier, 2 hosts) | SRBMiner 3.6.9 | **65.0 and 63.3 TH/s** at 200 W | both at their full 200 W limit, 0.32 TH/W, steady for 2 h+. At $0.047/h (Low) it returns ~1.8x its cost, the best per dollar in the fleet; but only 2 of 8 cheap-Ampere hosts passed the health checks (the rest power-capped to 60–65 % or throttling at 88–92 °C). Not benched against the other miners (SRBMiner won every Ampere bench). | 2026-09-28 |
| RTX 3080 Ti Laptop (production, Low tier) | SRBMiner 3.6.9 | 57 TH/s for 18 min; another host 4–10 TH/s | both reached the 88 °C ceiling and reallocated themselves; the slow one held 88 °C with the GPU clock at 230–450 MHz (poor cooling). | 2026-09-28 |

The percentage printed just before the clock in krig's and SRBMiner's stats
lines is **fan speed**, not GPU utilization (SRBMiner's table header labels
that column Fan).

Per-class picks so far (see the AMD sibling for RDNA4). Every bench run and
sustained fleet number, including the 27 Sep runs below, is in
**[BENCHMARKS.md](BENCHMARKS.md)**:

| Salad GPU class | `MINERS=` | Why |
|---|---|---|
| RTX 5090 | `krig` | ~410 TH/s at 600 W and 0% devfee vs BzMiner 410.8 (402.6 after devfee) and SRBMiner 393.6, one full-power host (2026-09-27). Hosts vary: 262-412 TH/s across seven production 5090s; set `POWER_CAP_MIN_PCT=80`-`90`. |
| RTX 5080 | `krig` | ~220.8 at 360 W vs BzMiner 225.3 (220.8 after devfee, a tie) vs SRBMiner 214.5, one full-power host (2026-09-27). |
| RTX 5070 Ti | `srb` | ~172 effective (175.6 reported) vs BzMiner 100.40 168.7 vs krig 167.7 at the full 300 W (30 Sep); on a 250 W-capped host SRBMiner also led (163.5 vs 160.1 vs 159.5). The old 3% tie rule had picked krig. |
| RTX 4080 | `srb` | 194.6 at 320 W vs BzMiner 186.0 vs krig ~183.8 (2026-09-27). |
| RTX 4070 Ti SUPER | `srb` | 166.2 vs BzMiner 156.5 vs krig ~152.9 on a host whose limit was raised to 314 W. |
| RTX 3090 | `srb` | 123.3 at 349 W vs BzMiner 116.5 vs krig ~97. |
| RTX 3080 / 3080 Ti | `srb` | 113.8 vs BzMiner 110.5 vs krig 90.8 on an uncapped 3080, all three in one bench run; same order on two capped hosts. |
| RTX 4070 (and likely other Ada) | `srb` | 107.6 vs BzMiner 107.7 (tie) vs krig 98.0 on one clean host. Either of the first two is fine. |
| RTX 5080 Laptop | `srb` | 122–126 TH/s on two hosts (BzMiner 119–124, krig 117). Runs at 86 °C by design, ~150–160 W. At $0.08 Lowest that is ~2.0x, level with the 9070 XT on net dollars; the class had spare machines on the demand monitor. |
| others | run the bench | |

That 3080 Ti node was a bad sample: a 3080 Ti at full clocks benchmarks around
116 TH/s. All three CUDA miners agreed on ~20, and the telemetry (only visible
in krig's and BzMiner's stats lines on NVIDIA) shows why: the host had the
card power-limited to half its TDP. Bench a class on two or three nodes before
concluding anything about it. Salad NVIDIA hosts show their clocks and watts;
AMD hosts don't.

**Read the economics note in `Dockerfile` first.** Renting GPUs to mine is usually
a net loss, and Pearl's difficulty has climbed steeply since its April 2026
launch. Test with one replica for 24 h before scaling.

## 1. Get the image built (no Docker needed)

1. Push this folder to a **public** GitHub repository (this one is
   `pearl-salad-nvidia`).
2. On GitHub open the **Actions** tab — the `build-and-push` workflow runs
   automatically (~5 min). A push to `main` updates
   `ghcr.io/<you>/pearl-salad-nvidia:latest`; a git tag `vX.Y.Z` publishes
   `ghcr.io/<you>/pearl-salad-nvidia:vX.Y.Z` (see **Releases** below).
3. Make the package public: your GitHub profile → **Packages** →
   `pearl-salad-nvidia` → **Package settings** → **Change visibility** → Public.
   SaladCloud can only pull public images (or you'd have to configure registry
   credentials in the container group).

## 2. Get a Pearl wallet address

Use the official desktop wallet from
[pearl-research-labs/pearl releases](https://github.com/pearl-research-labs/pearl/releases),
or the community browser extension at [pearlchain.live/wallet](https://pearlchain.live/wallet).
Pearl mainnet addresses are bech32m and **always start with `prl1p`**. The
entrypoint warns if `WALLET` doesn't start with `prl1`. Don't mine to an
exchange deposit address.

## 3. Deploy on SaladCloud

Portal → **Container Groups → Deploy**:

| Setting | Value |
|---|---|
| Image | `ghcr.io/<you>/pearl-salad-nvidia:v0.1.0` — pin a release tag, not `:latest`, so a Batch reallocation can't pull an untested build |
| Replicas | `1` for testing |
| GPU | an **NVIDIA** class (RTX 40 / 50 series give the best TH/s per dollar) or an **AMD RDNA4** class (RX 9070 XT, RX 9060 XT). The image detects the vendor at start. |
| vCPU / RAM | 2 vCPU / 4 GB |
| Storage | smallest |
| Priority | Batch |
| Command | *(leave empty)* |
| Gateway / health probes | none / off |

Environment variables:

| Name | Value |
|---|---|
| `WALLET` | your Pearl address (`prl1p…`) — **required** |
| `POOL` | `stratum+ssl://prl.kryptex.network:8048` (default; Kryptex, 1% fee, dashboard at `pool.kryptex.com/prl`). TLS on 8048 because krig-miner refuses plain TCP; the other miners get `--tls` / `stratum+ssl://` from the same URL. If you set the plain port 7048, krig is silently given 8048. Kryptex is the only pool krig-miner will talk to, and 1% pool fee + krig's 0% devfee beats any 0% pool + SRBMiner's 2% devfee. The **region is auto-selected** at startup by TCP latency from the node (`prl prl-us prl-eu prl-br prl-sg prl-hk prl-ru prl-ae`); the log shows the probe results. Set `POOL_AUTO=0` to use `POOL` exactly as given. Alternative: HeroMiners, `stratum+tcp://ca.pearl.herominers.com:1200` (0% fee, PPS+; regions `ca us us2 us3 de es fi fr ru tr hk sg kr au br` are auto-probed the same way; krig is skipped there and SRBMiner takes over). |
| `WORKER` | optional label; Salad's machine id is used if unset |
| `MINERS` | order to try. Unset by default: the detected vendor's default is used, `MINERS_NVIDIA` on NVIDIA and `MINERS_AMD` on AMD. If set, it is used as given, minus miners that cannot run on the detected vendor (logged). Pin one with e.g. `MINERS=peak` or `MINERS=srb` |
| `MINERS_NVIDIA` | default order on NVIDIA, `green peak srb bz krig` |
| `MINERS_AMD` | default order on AMD, `redpearl srb krig` |
| `GPU_VENDOR` | unset. `nvidia` or `amd` skips detection and uses that vendor |
| `NO_SHARE_TIMEOUT` | seconds a miner gets to produce an accepted share before the next is tried (default `600` — Pearl shares are STARK proofs and the first one can be slow on weak cards) |
| `SHARE_STALL_TIMEOUT` | once a miner has shares, seconds without a new accepted share before it is killed and the next is tried (default `1800`, `0` disables) |
| `POOL_CHECK` | `1`. After the region is picked, open a TLS connection to the pool and verify its certificate (curl, 8 s). No handshake at all, not even to the global `prl.kryptex.network:8048`, means the host cannot reach the pool, and the replica is handed back to Salad right away instead of paying `NO_SHARE_TIMEOUT` per miner for nothing (a 5070 Ti Laptop host did exactly that: TCP fine, every TLS connect failed, GPU idle). Handshake works but the certificate does not verify means something on the host's network intercepts TLS: SRBMiner and BzMiner mine through it, krig refuses such a pool as "not the official Kryptex PRL pool", so krig is skipped on that host and the next miner starts. `0` disables. |
| `MAX_FAILED_PASSES` | `1`. Full passes through `MINERS` with no accepted share from any miner that ran, after which the replica is handed back to Salad (one pass is `NO_SHARE_TIMEOUT` x the miners that ran). Before this the loop retried forever on a node that could not mine. A pass where every miner was skipped is a configuration error and is retried, not reallocated. Off Salad it just keeps retrying. |
| `REDPEARL_EXTRA_ARGS` / `GREEN_EXTRA_ARGS` / `PEAK_EXTRA_ARGS` / `KRIG_EXTRA_ARGS` / `SRB_EXTRA_ARGS` / `BZ_EXTRA_ARGS` / `WILDRIG_EXTRA_ARGS` | optional extra flags per miner |
| `AXIOM_TOKEN` | optional; an Axiom **ingest** token (add it as a secret in Salad). When set, the container posts its own log (the `===` lines and the miner output) to Axiom every `SHIP_INTERVAL` seconds (default `10`), in the same record shape as Salad's Axiom forwarder (`@timestamp`, `log.message`, `resource.labels.*` from Salad's `SALAD_*` variables) plus `via=container`. Written because Salad's external-logging forwarder stopped delivering on 2026-09-25. Line times are the post time (up to `SHIP_INTERVAL` late). Shipping never stops mining: failed posts are retried, rejected ones dropped. `AXIOM_DATASET` (default `salad-prl`) and `AXIOM_HOST` (default `us-east-1.aws.edge.axiom.co`; `api.axiom.co` does not serve this ingest path) override the target. If Salad's own Axiom logging also works on the group, lines arrive twice; use one or the other. |
| `LOG_SHIP` | `1`. `0` turns the log shipping off even when `AXIOM_TOKEN` is set. |
| `POWER_CAP_MIN_PCT` | `70`. At startup the entrypoint reads the card's current power limit and its default from `nvidia-smi`. Below this percentage the host has power-capped the card (a 3080 Ti at 176 W of 350 W hashed ~20 TH/s instead of ~116) and the replica is handed back to Salad for a different node. Salad excludes a rejected node from the group for a while, so keep this loose. |
| `POWER_CAP_ACTION` | `reallocate` (call Salad's metadata service, wait to be stopped) or `warn` (log it and mine anyway). Off Salad the service doesn't exist and it always just warns. |
| `POWER_CHECK_INTERVAL` | `60`. While a miner runs, re-read the power limit, draw, temperature and the driver's thermal-slowdown flags this often. Catches hosts whose tuning software trims the limit after the card warms up (a 3080 Ti went 350 → 308 → 242 → 220 W in two minutes under a 70 °C target), which the one-shot startup check on a cold card can't see. `0` disables. |
| `POWER_CAP_GRACE` | `3`. Consecutive bad readings (limit below `POWER_CAP_MIN_PCT`, thermal slowdown active, or temperature at/above `POWER_TEMP_MAX`) before the miner is stopped and the replica handed back. Three minutes by default, so a momentary dip costs nothing. |
| `POWER_TEMP_MAX` | `88` °C. Temperature ceiling for the periodic check, a fallback for hosts whose driver reports the slowdown flags as `[N/A]`. Laptop GPUs report no power limit at all (`[N/A]`), so on them this ceiling and the **hardware** slowdown flag are the whole protection. The **software** slowdown flag is not counted on laptops (since v1.5.1): laptop firmware sets it while holding its temperature target, and a 5080 Laptop reporting it sat at 123 to 127 W, 84 °C and 105 TH/s. It is logged once as `software thermal slowdown reported`. On desktop cards (limit reported) either flag still counts. `0` disables the ceiling. |
| `HASHRATE_MIN` | per-class default (since v1.4.9 / v1.6.8). Once the miner has its first accepted share, the median of its own reported rate per `HASHRATE_WINDOW` is compared with a floor for the card's class, ~75 % of what we measured (RX 9070 XT 95, RX 9060 XT 55, RTX 5090 300, 5080 165, 5070 Ti 135, 4090 210, laptops 65-95; full table in `hashrate_class_floor` in `common.sh`; classes never measured have none). After `HASHRATE_GRACE` low windows in a row the replica is handed back to Salad: a card can pass every power and heat check and still hash at a fraction of its class (two RTX 5090s at 575/575 W did 37 and 65 TH/s on 3 Oct). A number here overrides the class floor for the group; `0` disables. |
| `HASHRATE_WARMUP` / `HASHRATE_WINDOW` / `HASHRATE_GRACE` | `300` s after the first share before measuring / `300` s per window / `2` low windows before acting, so a crippled host is gone ~15 min after its first share. A window with fewer than 3 readings (pool outage, a miner stuck at 0.00) is not judged. |
| `EXPECT_GPU` | unset (since v1.4.12 / v1.6.11). The card the group pays for, as a case-insensitive extended regex matched at start-up against what the container sees (NVIDIA: the nvidia-smi name, e.g. `NVIDIA GeForce RTX 5090`; AMD: gfx target plus marketing name, e.g. `gfx1201 AMD Radeon RX 9070 XT`). On a mismatch the replica is handed back to Salad before any miner starts (`EXPECT_GPU_ACTION=warn` only logs it). Fail-safe: no GPU identified, or an invalid pattern, is logged and skipped - never a reallocation; with several visible GPUs one match is enough. On the AMD image, no AMD chip but an NVIDIA card nvidia-smi can name counts as the wrong card (the RTX 4060 Ti host that mined in our 9070 XT slots 29 Sep - 1 Oct). Tested in CI under dash (`tests/gpu-class-check.sh`, 22 cases) before every image build. Salad does not tell a container its group's GPU class, so set it per group: `RTX 5090( D)?$` (desktop 5090 / 5090 D - each card name is matched on its own, so `$` anchors; plain `5090` would also match a 5090 Laptop), `(5090\|4090)$`, `gfx1201` (RX 9070 XT), `gfx1200` (RX 9060 XT). Added after Salad placed an RTX 3060 in our RTX 5090-only group twice on 4 Oct 2026, billed as a 5090. |
| `HASHRATE_ACTION` | `reallocate` (default) or `warn` (log `HOST HASHES BELOW ITS CLASS` and keep mining; the check then stops). |

There is no `ALGO` variable: every miner spells pearlhash differently
(`--coin pearl`, `--algorithm pearlhash`, `-a pearl`, `--algo pearlhash`), so
the entrypoint hardcodes it per miner.

## 4. Verify

Open the container's logs in the Salad portal. You should see:

1. `nvidia-smi` printing the card name, driver version and VRAM.
2. `Probing Kryptex Pearl regions` followed by `Using nearest region` and
   `pool check: TLS handshake and certificate OK`.
3. `NVIDIA power limit: ... W of ... W default (..%)`. If the host is capped,
   the next lines are `HOST IS POWER-CAPPED` and the reallocation request;
   the replacement instance is the one to read.
4. `=== [srb] starting ...` then, within a few minutes,
   `=== [srb] ACCEPTED SHARE - this miner works on this node ===` (or the
   same for `bz` or `krig` if earlier miners were skipped).

Then check `https://pool.kryptex.com/prl` with your wallet address to see
hashrate and estimated earnings; compare that to what Salad bills per hour.

### Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `HOST IS POWER-CAPPED` then `asking Salad to reallocate` | Working as intended: the host runs the card well below its default power limit and would hash at a fraction of the class rate. Salad moves the replica within a minute or two. If a whole class keeps getting rejected, lower `POWER_CAP_MIN_PCT` or set `POWER_CAP_ACTION=warn`. |
| `host check: ... bad reading N/3` then `HOST IS THROTTLING` | The host lowered the power limit or the driver is thermal-throttling after the card warmed up. After `POWER_CAP_GRACE` readings the miner is stopped and Salad moves the replica. The `host check:` lines carry the watts, temperature and clock, so a 70 °C target shows as the limit stepping down while the temperature sits at 70. |
| `host check: software thermal slowdown reported ... not counted` (laptop) | Informational. The laptop's firmware is holding its temperature target, which is how every 5080 Laptop host runs at 84 to 86 °C. Only the hardware flag or `POWER_TEMP_MAX` will reject a laptop. If a laptop host settles at clearly bad watts without tripping either (a 5070 Ti Laptop fell 95 → 72 W at 86 °C), it stays; judge it by the pool hashrate and reallocate it by hand. |
| `nvidia-smi not found` or `nvidia-smi failed` | The driver wasn't injected. Either the group is on an AMD class (use `pearl-salad`), or `NVIDIA_VISIBLE_DEVICES` / `NVIDIA_DRIVER_CAPABILITIES` were overridden in the env vars. Leave them alone. |
| Instance fails/reallocates with an **empty** log | The base image's `NVIDIA_REQUIRE_CUDA` gate refused the node's driver before the entrypoint ran. This image clears that variable in the Dockerfile; if you rebased onto a stock `nvidia/cuda` image, add `ENV NVIDIA_REQUIRE_CUDA=` back. |
| RTX 50-series node, miner reports no CUDA device / kernel load error | Blackwell needs CUDA 12.8+ kernels. The base is 12.8; krig ships its own `sm_120` kernels. If SRBMiner/BzMiner fail here, pin `MINERS=krig`. |
| `no accepted share after 600s - killing and trying next miner` | That miner can't hash on this node; the entrypoint moves on. Once you see `ACCEPTED SHARE - this miner works`, pin it with `MINERS=<name>` to skip the probing on future reallocations. |
| `pool check: no TLS handshake to ...` then `asking Salad to reallocate` | The node's network lets TCP through but no TLS session to the pool ever completes (seen on a 5070 Ti Laptop host: BzMiner `TLS connect failed`, SRBMiner silent, GPU idle). Nothing can mine there; Salad moves the replica. `POOL_CHECK=0` to skip the check. |
| `pool check: TLS handshake works but the certificate does NOT verify` | The host's network intercepts TLS (on such a host the region probe reads 1-4 ms to every region on earth, and krig says `not the official Kryptex PRL pool`). SRBMiner and BzMiner mine through it; krig is skipped. |
| `no miner produced an accepted share this pass` then `asking Salad to reallocate` | Every miner in `MINERS` ran and none got a share within `NO_SHARE_TIMEOUT`. The node can't mine (network, driver, GPU); Salad moves the replica. Raise `MAX_FAILED_PASSES` to retry on the same node first. |
| SRBMiner `CL_UNKNOWN_ERROR when getting number of OpenCL platforms`, BzMiner `no OpenCL platforms` | Harmless. NVIDIA's WSL driver has no OpenCL; both miners log it and use CUDA. |
| Shares rejected as stale, pool latency > ~150 ms | Node is far from the pool region. With `POOL_AUTO=1` (default) the entrypoint picks the nearest region of whichever pool is in use; check the `Probing ... regions` lines. |
| `WARNING: Pearl mainnet addresses start with 'prl1p'` | Wrong wallet. Wrapped Pearl (WPRL, an Ethereum `0x…` address) is not a mining payout address. |
| Instance keeps restarting | Batch priority nodes get reallocated; that's normal. Check for `ERROR: set the WALLET` in logs. |

### Not yet wired up

- **MDL merge mining.** HeroMiners lets you earn modelOS (MDL) on top of PRL
  with the same shares. It needs an MDL address passed alongside the PRL one;
  the exact field format wasn't confirmed when this image was made. Add it via
  the `*_EXTRA_ARGS` variables once you have it.
- **Overclocking / power limits.** krig-miner has `--gpu-plimit` and friends,
  but they need NVML write access, which Salad containers don't have.
- **Hashrate floor (`HASHRATE_MIN`).** A per-group minimum in TH/s: a worker
  whose miner-reported rate stays under it for ten minutes would be handed
  back to Salad. This is the only check that can see a merely *weak* host,
  as opposed to a broken one. Two cases from 2026-09-25 that nothing catches
  today: an RTX 5080 Laptop pinned by its owner's power profile at 95 W and
  96 TH/s, cool at 66 °C, next to another at 175 W and 130 TH/s (laptops
  report no power limit, so the cap is invisible to the power checks and
  nothing is throttling), and an RX 9070 XT at 105 TH/s in a group doing
  119 to 135 (AMD exposes no watts or temperature under Salad). Both were
  still profitable, and the classes had no spare machines to swap to, so
  this stays unbuilt for now. When built it would sit in `host_check_tick`
  next to the power checks and use `parse_hashrate` on the miner log; the
  floor is per class, so it is a group variable, not a default.

## Benchmarking the miners (`pearl-salad-nvidia-bench`)

The production image picks the first miner that gets a share, which is a
compatibility test, not a speed test. Miners don't change often, so instead of
benchmarking on every start there is a separate image, built from the same
Dockerfile with the same miner binaries, that you run when you want to know
which miner is fastest on a GPU class (for example after a miner ships a big
update):

```
ghcr.io/<you>/pearl-salad-nvidia-bench:<same tag as production>
```

Deploy it exactly like the production image (one replica, one GPU class, same
`WALLET`). It mines with each miner in turn for `BENCH_SECONDS` (default 300),
parses the hashrate the miner reports, applies that miner's devfee, and prints:

```
 MINER    STATUS   REPORTED TH/s  SAMPLES  SHARES  DEVFEE EFFECTIVE TH/s
 srb      ok              91.94       12       1      2%          90.10
 bz       ok              88.60       10       3      2%          86.83
 krig     ok              67.19       10       0      0%          67.19
 RECOMMENDED for this GPU class:  MINERS=srb
```

(illustrative numbers). Then it keeps mining with the winner until you stop
the group, so the paid node time isn't wasted. Set `MINERS=<winner>` on the
production group for that GPU class. A Salad GPU class pins the card model, so
one run per class is enough until a miner update changes the picture.

Miners within 3% of the top are treated as a tie and the lower devfee wins:
reported rates are only accurate to a few percent, and the pool's 24-hour
worker figure is what actually pays.

| Variable | Default | Meaning |
|---|---|---|
| `BENCH_SECONDS` | `300` | mining window per miner |
| `BENCH_SKIP_SAMPLES` | `2` | warm-up hashrate reports ignored before taking the median |
| `MINERS` | the detected vendor's default order | which miners to test, in order |
| `BENCH_THEN` | `mine` | `mine` with the winner, `hold` (idle `BENCH_HOLD` s, then exit) or `exit` (Salad restarts the container, so stop the group once you've read the table) |

The hashrate parser and share counter are verified against the real output of
all four miners from the AMD sibling's Salad runs (krig `Total:` lines,
SRBMiner's colour-coded stats table, BzMiner's `34.07th` unit and `shares=N`
counter, WildRig's `n/a TH/s`). The NVIDIA builds of the same miners are
expected to log the same way. If one shows `failed` with hashrate lines visible
in the log, paste those lines and the parser needs a rule.

## Releases

Images are versioned with git tags. The workflow builds every push to `main`
as `:latest` (for testing), and every tag `vX.Y.Z` as `:vX.Y.Z` and `:vX.Y`.
Release tags never move, so Salad groups pinned to one keep running the exact
build you tested. The entrypoint prints the version as its first log line.

To cut a release after testing `:latest` on one replica:

```bash
git tag -a v1.0.0 -m "what changed" && git push origin v1.0.0
```

Bump the **patch** number for miner version bumps and doc fixes, **minor** for
new behaviour (new miner, new pool, new env var), **major** if an env var
changes meaning or a default pool switches. This image starts at 0.x because
no miner has been verified on a Salad NVIDIA node yet; v1.0.0 is for the
first verified build.

| Version | Date | Notes |
|---|---|---|
| v1.8.0 | 2026-12-31 | Added redPeaRL GeForce edition 8.0.1-green (`green`, NVIDIA RTX 50xx) and redPeaRL Radeon edition 0.7.0-beta.8.8 (`redpearl`, AMD RX 9070 XT / 9060 XT), both 1% devfee, SHA-256 verified and tracked by `update-miners.py`. One image for NVIDIA and AMD: the GPU vendor is detected at start (override `GPU_VENDOR`). Periodic no-share check while mining (`SHARE_STALL_TIMEOUT`). |
| v1.7.0 | 2026-12-08 | Added PeakMiner 2.22.3 as first priority for NVIDIA RTX 30xx–50xx (`MINERS="peak srb bz krig"`), updated SRBMiner 3.9.3, BzMiner 100.93, and krig-miner 1.8.2 (all SHA-256 verified), added PeakMiner parser tests (`tests/miner-parsers.sh`), and added automated daily/manual miner updates & GHCR rebuilds (`update-miners.yml` + `scripts/update-miners.py`). |
| v1.6.1 | 2026-09-26 | Log shipping posts at once (and waits up to 5 s for the post) before asking Salad to reallocate, and first thing on SIGTERM. v1.6.0 lost the last seconds of a rejected node's log - the lines that say why it was rejected - because Salad stops the container before the next 10 s post (seen on 5070 Ti Laptop machine 323f6072, whose network cannot complete TLS to the pool). Same scripts as pearl-salad v1.4.1. |
| v1.6.0 | 2026-09-26 | In-container log shipping to Axiom (`AXIOM_TOKEN`, off with `LOG_SHIP=0`), because Salad's external-logging forwarder has delivered nothing since 12:32 UTC 25 Sep while the portal and the containers' own network work. Same `common.sh`/`entrypoint.sh`/`bench.sh` as pearl-salad v1.4.0. |
| v1.5.1 | 2026-09-25 | Laptop rule for the periodic host check: on hosts that report no power limit, the software thermal slowdown flag no longer counts as a bad reading (logged once instead); the hardware flag and `POWER_TEMP_MAX` still do. v1.5.0 rejected a healthy 5080 Laptop host (123 to 127 W, 84 °C, 105 TH/s, shares accepted) after three minutes purely on that flag, which laptop firmware sets while holding its temperature target. Desktop behaviour unchanged. |
| v1.5.0 | 2026-09-25 | Two node traps. `POOL_CHECK`: after region selection, a TLS handshake with certificate verification against the pool; no handshake (even to the global endpoint) hands the replica back to Salad at once, an unverifiable certificate marks the network as TLS-intercepting and skips krig. `MAX_FAILED_PASSES`: a full pass through `MINERS` with no accepted share from any miner hands the replica back instead of retrying forever; the bench does the same when no miner produced a hashrate. Both came from laptop hosts on 2026-09-25: a 5070 Ti Laptop where no TLS connect to 8048 ever completed (GPU idle, billed anyway), and a 5080 Laptop where an intercepting network made krig refuse the pool. Same shared scripts as pearl-salad v1.3.0. |
| v1.4.1 | 2026-09-25 | Periodic host check works on laptops: when the driver reports no power limit (`[N/A]`, as every laptop GPU does) the thermal-slowdown flags are still evaluated, and a temperature ceiling `POWER_TEMP_MAX` (88 °C) covers drivers that report the flags as `[N/A]` too. Before this the check returned early on laptops and never looked. First 5080 Laptop bench: 122.6 TH/s SRBMiner at 150 W, 86 °C by minute five. |
| v1.4.0 | 2026-09-24 | WildRig removed (OpenCL-only; no OpenCL on Salad NVIDIA nodes, verified four ways). Default `MINERS` is now `srb bz krig`, the measured Ampere ranking, so a group mines on the right miner without setting anything. Bench runs three miners, 15 min instead of 20. |
| v1.3.0 | 2026-09-24 | Periodic host check while mining (`POWER_CHECK_INTERVAL`, `POWER_CAP_GRACE`): re-reads the power limit and thermal-slowdown flags every minute and reallocates after three bad readings. Catches temperature-target hosts that pass the cold startup check and then trim the limit under load. Bench does the same. |
| v1.2.0 | 2026-09-24 | Base image `nvidia/cuda:12.8.1-base` instead of `-runtime`: download drops from 2.3 GB to ~0.4 GB, so reallocations come back faster. The `inspect-miner-deps` workflow showed no miner uses the CUDA toolkit (krig dlopens the driver's `libcuda.so.1`, BzMiner is static, SRBMiner links only libc, WildRig uses apt's OpenCL loader). Same miners, same entrypoint. |
| v1.1.0 | 2026-09-24 | Reject power-capped hosts at startup: reads `nvidia-smi` power limit vs default, and below `POWER_CAP_MIN_PCT` (70) asks Salad's metadata service to reallocate the replica. `POWER_CAP_ACTION=warn` to only log. The 3080 Ti node from the first bench would have been rejected in its first second. |
| v1.0.0 | 2026-09-24 | Same code as v0.3.2, promoted: first verified run on a Salad NVIDIA node (RTX 3080 Ti, driver 616.56, CUDA 12.8 base, driver gate cleared). krig, SRBMiner and BzMiner all hash and SRBMiner's share was accepted; WildRig confirmed dead without OpenCL. |
| v0.3.2 | 2026-09-24 | BzMiner prints its device table every 5 min instead of every 30 s (Salad's group log view caps at 1000 rows); `--no-color`. |
| v0.3.1 | 2026-09-24 | Bench parser: BzMiner summary rows carry `pool hr | miner hr` once shares arrive; take the miner column, not the pool estimate. |
| v0.3.0 | 2026-09-24 | Benchmark image `pearl-salad-nvidia-bench` (same Dockerfile, `bench` stage) and shared `common.sh`. Share detector now understands BzMiner's `shares=N` counter. `NVIDIA_DISABLE_REQUIRE=true` alongside the empty `NVIDIA_REQUIRE_CUDA`. Diagnostics when a miner is dropped. Still unverified on an NVIDIA node. |
| v0.2.0 | 2026-09-23 | Base → CUDA 12.8.1 (Salad's RTX 50-series requirement) with the driver-version gate cleared so older 30/40-series nodes start. Entrypoint hardening as pearl-salad v1.1.0 (bounded log, SIGTERM, restart-after-shares, stricter share detector, timeout 600). BzMiner 100.36. Still unverified on NVIDIA. |
| v0.1.0 | 2026-09-23 | First release. Same entrypoint as pearl-salad v1.0.0; unverified on NVIDIA |

## GPU vendor detection

At start, `entrypoint.sh` and `bench.sh` call `detect_vendor` and log the result,
for example `=== GPU vendor: amd (rocminfo lists gfx1201) ===`:

1. `GPU_VENDOR=nvidia` or `GPU_VENDOR=amd` is used as given.
2. NVIDIA if `nvidia-smi` lists an NVIDIA card.
3. AMD if `/dev/kfd` and a `/dev/dri` render node exist, if `rocminfo` or
   `rocm-smi` lists a gfx target, if Salad's AMD runtime markers are present
   (`HSA_ENABLE_DXG_DETECTION` or `/opt/rocm-host/lib/librocdxg*`), or if sysfs
   lists a PCI device with vendor `0x1002`.
4. If both are seen, NVIDIA is used and the log says AMD was also seen.
5. If neither is seen, an inherited `MINER_VENDOR` is kept, otherwise NVIDIA,
   and the GPU readiness check decides what to do.

`select_miners` then picks the order: `MINERS` if set (minus miners that cannot
run on the detected vendor: `green` and `peak` on AMD, `redpearl` on NVIDIA),
otherwise `MINERS_NVIDIA` (default `green peak srb bz krig`) or `MINERS_AMD`
(default `redpearl srb krig`). The image does not set `MINERS` or
`MINER_VENDOR`.

## Automatic miner updates

`.github/workflows/update-miners.yml` checks GitHub Releases daily at 06:00 UTC
(and on-demand via **Actions → update-miners → Run workflow**) for newer
versions of redPeaRL green, redPeaRL Radeon edition, PeakMiner, SRBMiner-MULTI, BzMiner, and krig-miner using
`scripts/update-miners.py`.

When any miner has a new release:
1. It updates the corresponding `ARG *_VERSION` and `ARG *_SHA256` (using
   GitHub's official release asset SHA-256 digest) in `Dockerfile`.
2. It commits and pushes the updated `Dockerfile` to `main`.
3. It immediately invokes `build.yml` on that commit to run the shell tests and
   rebuild & push `ghcr.io/<you>/pearl-salad-nvidia:latest` and
   `pearl-salad-nvidia-bench:latest` (plus `:sha-<short>`).
4. Optional manual inputs on `workflow_dispatch`: `dry_run` (check only) and
   `bump_tag` (also tag and push the next patch release `vX.Y.Z+1`).

To run the same check locally:

```bash
python3 scripts/update-miners.py --check   # check only
python3 scripts/update-miners.py           # update Dockerfile in-place
```

On SaladCloud, container groups pointed at `:latest` pick up newly built images
automatically on reallocation or restart; groups pinned to `:vX.Y.Z` stay on
that release until you update the tag.

## Files

- `Dockerfile` — image definition (CUDA 12.8 *base* image on Ubuntu 24.04 + ROCm HIP runtime libraries + redPeaRL green, redPeaRL Radeon edition, PeakMiner, SRBMiner, BzMiner, krig-miner); two stages, `miner` (production) and `bench`
- `scripts/update-miners.py` — checks GitHub Releases for all six miners and updates `Dockerfile` versions + SHA-256 checksums
- `.github/workflows/update-miners.yml` — daily/manual workflow that updates `Dockerfile` and triggers `build.yml` to push fresh GHCR packages
- `.github/workflows/inspect.yml` — on-demand: prints what each bundled miner links against and dlopens, for deciding what the image must ship
- `tests/vendor-detect.sh` — GPU vendor detection and per-vendor miner order, with stubbed `nvidia-smi` / `rocminfo`
- `common.sh` — shared by both entrypoints: GPU vendor detection, GPU check, pool region probe, miner commands, share detector, hashrate parser
- `entrypoint.sh` — production: miner selection by accepted shares
- `bench.sh` — benchmark image: hashrate table + `MINERS=` recommendation
- `.github/workflows/build.yml` — tests, builds, and pushes to GHCR on every push to `main`, release tag, or `update-miners.yml` run
