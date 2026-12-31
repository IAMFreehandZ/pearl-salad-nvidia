# ============================================================================
#  Pearl (PRL, pearlhash) GPU miner for SaladCloud  (NVIDIA and AMD RDNA4 GPU classes)
#
#  Sibling of pearl-salad (the AMD / ROCm image). Same share-probing
#  entrypoint, CUDA base instead of ROCm. Pearl is a proof-of-useful-work
#  chain: every share is an int8 matrix-multiply plus a STARK proof, so
#  hashrates read in TH/s and shares are heavy. NVIDIA is where pearlhash
#  runs best (RTX 4090 ~230-290 TH/s, RTX 5090 ~320 TH/s).
#
#  Ships FIVE miners and lets the entrypoint pick the first one that actually
#  produces accepted shares on the node it lands on (default order puts
#  redPeaRL green first on NVIDIA RTX 50xx, then PeakMiner for RTX 20xx-50xx,
#  falling back to SRB > Bz > krig):
#    0. redPeaRL green (pearlhash on NVIDIA RTX 50xx only, 1% devfee)
#    1. PeakMiner      (pearlhash on NVIDIA RTX 20xx-50xx, 2% devfee)
#    2. SRBMiner-MULTI (pearlhash on NVIDIA, 2% devfee)
#    3. BzMiner        (pearl on NVIDIA, 2% devfee)
#    4. krig-miner     (Kryptex; CUDA backend, 0% devfee)
#  WildRig is NOT included: it is OpenCL-only, and NVIDIA's WSL driver ships no
#  OpenCL (clinfo lists zero platforms on Salad nodes; NVIDIA's CUDA-on-WSL
#  guide lists OpenCL as not supported). Three Salad hosts, zero hashes.
#
#  How NVIDIA GPUs work on SaladCloud:
#    * Salad nodes are Windows PCs; containers run under WSL2 with the NVIDIA
#      container toolkit. The host injects the driver (libcuda.so.1,
#      libnvidia-ml.so.1, nvidia-smi) - the image must NOT ship a driver.
#    * The image must be a CUDA image. This one is nvidia/cuda 12.8 "base"
#      (Salad requires CUDA 12.8 for RTX 50-series / Blackwell), with the
#      base image's driver-version gate (NVIDIA_REQUIRE_CUDA) cleared so
#      older-driver 30/40-series nodes are not refused at container start.
#      The miners bring their own kernels and only need libcuda from the
#      driver, so no CUDA toolkit is shipped (~0.4 GB download, not 2.3).
#    * NVIDIA_VISIBLE_DEVICES=all and NVIDIA_DRIVER_CAPABILITIES=compute,utility
#      come from the base image; they are what tells the toolkit to inject
#      the driver. Don't unset them.
#    * `nvidia-smi` is the readiness check; the entrypoint runs it first.
#    * Never mix NVIDIA and AMD classes in one container group.
#
#  ---- BUILD & PUSH ---------------------------------------------------------
#  No Docker locally? Push this folder to a GitHub repo - the included
#  .github/workflows/build.yml builds and pushes ghcr.io/<you>/pearl-salad-nvidia
#  automatically (see README.md).  With Docker:
#    docker build -t YOURUSER/pearl-salad-nvidia:latest .
#    docker push  YOURUSER/pearl-salad-nvidia:latest
#
#  ---- SaladCloud container-group settings ----------------------------------
#    Image Name : ghcr.io/<you>/pearl-salad-nvidia:latest   (must be PUBLIC)
#    Replicas   : 1   (for testing)
#    GPU        : an NVIDIA class (RTX 3060 .. RTX 5090). Do NOT mix with AMD.
#    vCPU / RAM : 2 vCPU / 4 GB
#    Storage    : minimum
#    Priority   : Batch (cheapest, interruptible - fine for mining)
#    Command    : leave EMPTY (the ENTRYPOINT below runs the miner)
#    Gateway    : none        Health probe : OFF
#    Environment Variables:
#      WALLET = <your Pearl address, prl1p...>   (REQUIRED)
#      POOL   = <pool host:port>                 (see options below)
#      MINERS = optional; default "green peak srb bz krig"
#      WORKER = optional; Salad's machine id is used automatically if unset
#
#  ---- POOL options ---------------------------------------------------------
#    Pearl - Kryptex, 1% fee, DEFAULT. The only pool krig-miner (0% devfee)
#    will talk to. Region auto-selected by latency at startup (prl prl-us
#    prl-eu prl-br prl-sg prl-hk prl-ru prl-ae; POOL_AUTO=0 to pin). TLS port
#    8048 because krig-miner refuses plain TCP (7048 works for the others):
#      POOL   = stratum+ssl://prl.kryptex.network:8048
#    Pearl - HeroMiners, 0% fee (alternative; krig is skipped, SRBMiner 2%
#    devfee takes over; regions ca us us2 us3 de es fi fr ru tr hk sg kr au br):
#      POOL   = stratum+tcp://ca.pearl.herominers.com:1200
#
#  ---- HONEST NOTE ON ECONOMICS ---------------------------------------------
#    On public SaladCloud rental prices, renting a GPU to mine generally LOSES
#    money (rent >= coin yield). Pearl's difficulty has been climbing fast since
#    its April 2026 launch. Treat this as a test. Deploy ONE replica for 24h
#    and compare the pool's estimated daily earnings to the all-in $/hr Salad
#    bills you BEFORE scaling replicas.
# ============================================================================

# CUDA "base" image: the NVIDIA env vars that make the container toolkit inject
# the host driver (libcuda.so.1, nvidia-smi), and nothing else. We inspected
# the miners (see .github/workflows/inspect.yml): krig dlopens libcuda.so.1
# straight from the driver, BzMiner is fully static, SRBMiner links only libc,
# and WildRig wants an OpenCL loader that apt provides. None of them use the
# CUDA toolkit, so the 2.8 GB "runtime" flavour (cudart, cublas, cufft, ...)
# was dead weight: it took the download from ~0.4 GB to 2.3 GB on every Salad
# reallocation. 12.8 is the first CUDA with Blackwell (sm_120) support, which
# SaladCloud requires for RTX 50-series.
FROM nvidia/cuda:12.8.1-base-ubuntu24.04 AS base

ENV DEBIAN_FRONTEND=noninteractive

# The nvidia/cuda base sets NVIDIA_REQUIRE_CUDA=cuda>=12.8, which the NVIDIA
# container toolkit enforces at container START: a node whose host driver is
# older than the matching release is refused before the entrypoint even runs,
# with nothing in the Salad log. The miners bring their own CUDA kernels and
# only need libcuda from the driver, and CUDA 12.x runtimes work on any 12.x
# driver (minor-version compatibility), so drop the constraint and let older
# 30/40-series nodes run too.
ENV NVIDIA_REQUIRE_CUDA=
# Belt and braces: the empty string works because libnvidia-container's
# expression evaluator treats an empty predicate as satisfied, but
# NVIDIA_DISABLE_REQUIRE is the documented switch and short-circuits before
# any NVIDIA_REQUIRE_* value is even read.
ENV NVIDIA_DISABLE_REQUIRE=true

# Set by the build workflow to the git tag (v1.2.3) or branch; the entrypoint
# prints it so the Salad log says which image version a node is running.
ARG IMAGE_VERSION=dev
ENV IMAGE_VERSION=${IMAGE_VERSION}

# OpenCL ICD loader + clinfo, kept only as a diagnostic: gpu_check prints the
# platform list, and on Salad's NVIDIA nodes it is empty (NVIDIA ships no
# OpenCL for WSL). The ICD file would point at libnvidia-opencl.so.1 if a
# host ever did provide it. Nothing in the image mines through OpenCL.
# Ubuntu sources over HTTPS: some networks intercept plain HTTP (the owner's home
# router does - a local build failed on apt on 17 Oct). The nvidia/cuda base
# already carries ca-certificates (its own CUDA apt repo is HTTPS).
RUN sed -i 's|http://|https://|g' /etc/apt/sources.list.d/*.sources /etc/apt/sources.list 2>/dev/null; \
    apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates wget curl ocl-icd-libopencl1 clinfo procps \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /etc/OpenCL/vendors \
    && echo "libnvidia-opencl.so.1" > /etc/OpenCL/vendors/nvidia.icd

# Each miner tarball lays itself out differently (some have a top-level dir,
# some don't). Extract into a scratch dir, find the binary, and move whatever
# directory contains it to /opt/<name>. That way a version bump can't break
# the build because the archive layout changed.

# --- redPeaRL GeForce edition (green) ----------------------------------------
# 8.0.1-green: NVIDIA GeForce RTX 50 series only (compute capability 12.0),
# 1 % devfee, NVIDIA driver 570 or newer. The tarball holds the binary plus
# lib/libcudart.so.12, which the binary loads from the lib/ folder next to it,
# so the whole directory is kept as /opt/green. Needs glibc 2.38 or newer
# (the Ubuntu 24.04 base has 2.39). SHA-256 = GitHub's release asset digest.
ARG GREEN_VERSION=8.0.1-green
ARG GREEN_SHA256=f537c11bb80ff69186d3273841b6b40cf89aee21ece7a450c528666850ea94fe
RUN wget -qO /tmp/green.tgz \
      https://github.com/redPeaRL-miner/redpearl-miner-releases-nvidia/releases/download/v${GREEN_VERSION}/redpearl-miner-${GREEN_VERSION}-linux-x64.tar.gz \
 && echo "${GREEN_SHA256}  /tmp/green.tgz" | sha256sum -c - \
 && mkdir -p /tmp/green && tar xzf /tmp/green.tgz -C /tmp/green \
 && bin="$(find /tmp/green -type f -name redpearl-miner | head -1)" \
 && [ -n "$bin" ] && mv "$(dirname "$bin")" /opt/green \
 && chmod +x /opt/green/redpearl-miner && rm -rf /tmp/green /tmp/green.tgz \
 && ls -la /opt/green /opt/green/lib

# --- redPeaRL Radeon edition (redpearl) ---------------------------------------
# 0.7.0-beta.8.8: AMD Radeon RX 9070 XT / RX 9060 XT only (RDNA4, gfx1201 /
# gfx1200), 1 % devfee. Needs the ROCm HIP runtime 6.4 or newer (installed
# below) and glibc 2.38 or newer. The tarball holds the binary plus lib/, kept
# together as /opt/redpearl. SHA-256 = GitHub's release asset digest.
ARG REDPEARL_VERSION=0.7.0-beta.8.8
ARG REDPEARL_SHA256=3f987e42394e916fe12dcf4bbb14a23fa42621efaf9bacb64c7433037732cb5a
RUN wget -qO /tmp/redpearl.tgz \
      https://github.com/redPeaRL-miner/redpearl-miner-releases/releases/download/v${REDPEARL_VERSION}/redpearl-miner-${REDPEARL_VERSION}-linux-x64.tar.gz \
 && echo "${REDPEARL_SHA256}  /tmp/redpearl.tgz" | sha256sum -c - \
 && mkdir -p /tmp/redpearl && tar xzf /tmp/redpearl.tgz -C /tmp/redpearl \
 && bin="$(find /tmp/redpearl -type f -name redpearl-miner | head -1)" \
 && [ -n "$bin" ] && mv "$(dirname "$bin")" /opt/redpearl \
 && chmod +x /opt/redpearl/redpearl-miner && rm -rf /tmp/redpearl /tmp/redpearl.tgz \
 && ls -la /opt/redpearl /opt/redpearl/lib

# --- 0. PeakMiner -----------------------------------------------------------
# 2.22.3 (3 Dec): NVIDIA RTX 20xx/30xx/40xx/50xx (pearlhash, 2% devfee).
# Standalone Linux x86_64 binary with CUDA 12 runtime bundled; SHA-256 is
# GitHub's release asset digest.
ARG PEAK_VERSION=2.24.0
ARG PEAK_SHA256=2a0f05fe185e42561eaad36a5b48a74d904e6d5e80fa879e0848e822483a0b0b
RUN mkdir -p /opt/peak \
 && wget -qO /opt/peak/peakminer \
      https://github.com/peakminer/peakminer/releases/download/v${PEAK_VERSION}/peakminer-${PEAK_VERSION}-linux-x86_64 \
 && echo "${PEAK_SHA256}  /opt/peak/peakminer" | sha256sum -c - \
 && chmod +x /opt/peak/peakminer \
 && ls -la /opt/peak

# --- 1. krig-miner (Kryptex) -------------------------------------------------
# 1.8.2 (19 Nov): 0 % devfee on Kryptex, 3 % on other pools; Pearl RTX 50xx
# improvements. Same linux-x64 archive as the AMD image. SHA-256s in this file
# are the GitHub release asset digests.
ARG KRIG_VERSION=1.8.2
ARG KRIG_SHA256=7a104c3dba3a41b9787fc43413f0cedaae78dab4284ab856633821161634c01d
RUN wget -qO /tmp/krig.tgz \
      https://github.com/kryptex/krig-miner/releases/download/v${KRIG_VERSION}/krig-miner-${KRIG_VERSION}-linux-x64.tar.gz \
 && echo "${KRIG_SHA256}  /tmp/krig.tgz" | sha256sum -c - \
 && mkdir -p /tmp/krig && tar xzf /tmp/krig.tgz -C /tmp/krig \
 && bin="$(find /tmp/krig -type f -name 'krig-miner*' ! -name '*.txt' ! -name '*.md' | head -1)" \
 && [ -n "$bin" ] && mv "$(dirname "$bin")" /opt/krig \
 && ( [ -x /opt/krig/krig-miner ] || mv "/opt/krig/$(basename "$bin")" /opt/krig/krig-miner ) \
 && chmod +x /opt/krig/krig-miner && rm -rf /tmp/krig /tmp/krig.tgz \
 && ls -la /opt/krig

# --- 2. SRBMiner-MULTI ------------------------------------------------------
# 3.9.3 (3 Dec): efficiency improvements on 'pearlhash' for NVIDIA 2000/3000/
# 4000/5000 GPUs and improved efficiency fine-tuner. SHA-256 = GitHub's asset
# digest.
ARG SRB_VERSION=4.0.0
ARG SRB_SHA256=d8a4003122082f42bc7224e9350f5e3c02e42b41a8414bb0fc9861036568b142
RUN wget -qO /tmp/srb.tgz \
      https://github.com/doktor83/SRBMiner-Multi/releases/download/${SRB_VERSION}/SRBMiner-Multi-$(echo ${SRB_VERSION} | tr . -)-Linux.tar.gz \
 && echo "${SRB_SHA256}  /tmp/srb.tgz" | sha256sum -c - \
 && mkdir -p /tmp/srb && tar xzf /tmp/srb.tgz -C /tmp/srb \
 && bin="$(find /tmp/srb -type f -name SRBMiner-MULTI | head -1)" \
 && [ -n "$bin" ] && mv "$(dirname "$bin")" /opt/srb \
 && chmod +x /opt/srb/SRBMiner-MULTI && rm -rf /tmp/srb /tmp/srb.tgz \
 && ls -la /opt/srb

# --- 3. BzMiner --------------------------------------------------------------
# 100.93 (7 Dec): Pearl efficiency improvements on RTX 5070 / 5060 Ti, fewer
# shares lost on devfee switch. SHA-256 = GitHub's asset digest.
ARG BZ_VERSION=101.01
ARG BZ_SHA256=81d379e79ac292e54001c4baa5c893315283b718ab065d59b8c8e2eecfcb8ce9
RUN wget -qO /tmp/bz.tgz \
      https://github.com/bzminer/bzminer/releases/download/v${BZ_VERSION}/bzminer_v${BZ_VERSION}_linux.tar.gz \
 && echo "${BZ_SHA256}  /tmp/bz.tgz" | sha256sum -c - \
 && mkdir -p /tmp/bz && tar xzf /tmp/bz.tgz -C /tmp/bz \
 && bin="$(find /tmp/bz -type f -name bzminer | head -1)" \
 && [ -n "$bin" ] && mv "$(dirname "$bin")" /opt/bz \
 && chmod +x /opt/bz/bzminer && rm -rf /tmp/bz /tmp/bz.tgz \
 && ls -la /opt/bz

# (No WildRig stage: OpenCL-only, and there is no OpenCL on Salad's NVIDIA
# nodes. The entrypoint reports "not installed" if MINERS names it.)

# --- ROCm HIP runtime for AMD nodes ------------------------------------------
# redPeaRL Radeon edition loads libamdhip64 from /opt/rocm/lib (its RUNPATH);
# krig and SRBMiner use the ROCm/HIP runtime on AMD too. Only the runtime
# libraries are installed, from AMD's ROCm apt repo for Ubuntu 24.04 (noble):
# hip-runtime-amd (libamdhip64, libhiprtc), hsa-rocr, rocprofiler-register,
# comgr (libhiprtc compiles kernels at run time through it), rocminfo (GPU
# detection) and rocm-core. --no-install-recommends skips recommended packages.
# The libraries find each other through their own RUNPATH ($ORIGIN). The packages
# install into /opt/rocm-<version>, so /opt/rocm is linked to it.
ARG ROCM_APT=https://repo.radeon.com/rocm/apt/latest
RUN apt-get update && apt-get install -y --no-install-recommends gnupg \
 && wget -qO- https://repo.radeon.com/rocm/rocm.gpg.key | gpg --dearmor -o /usr/share/keyrings/rocm.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/rocm.gpg] ${ROCM_APT} noble main" > /etc/apt/sources.list.d/rocm.list \
 && apt-get update && apt-get install -y --no-install-recommends \
      hip-runtime-amd hsa-rocr rocprofiler-register comgr rocminfo rocm-core libdrm-amdgpu1 libelf1 libnuma1 \
 && rm -rf /var/lib/apt/lists/* \
 && ln -sfn "$(ls -d /opt/rocm-[0-9]* | head -1)" /opt/rocm \
 && ls -la /opt/rocm /opt/rocm/lib
ENV PATH="/opt/rocm/bin:${PATH}"

# Runtime defaults - override these in the SaladCloud env vars.
# redPeaRL green is first priority on NVIDIA RTX 50xx and is skipped on every
# other card; PeakMiner is next. The entrypoint still falls through to the
# next miner if the first can't get a share on a node.
ENV POOL=stratum+ssl://prl.kryptex.network:8048 \
    WALLET=REPLACE_WITH_YOUR_WALLET \
    WORKER=salad01 \
    NO_SHARE_TIMEOUT=600

# MINERS is deliberately not set: at start the entrypoint detects the GPU
# vendor and uses MINERS_NVIDIA (default "green peak srb bz krig") or
# MINERS_AMD (default "redpearl srb krig"). A MINERS set by the user wins,
# minus miners that cannot run on the detected vendor. GPU_VENDOR=nvidia|amd
# skips detection.

COPY common.sh entrypoint.sh bench.sh /
RUN chmod +x /entrypoint.sh /bench.sh

# --- bench image: same miners, different entrypoint ---------------------------
# Published as ghcr.io/<you>/pearl-salad-nvidia-bench. Runs every miner for a
# fixed window and prints a hashrate table + MINERS= recommendation (bench.sh).
FROM base AS bench
ENTRYPOINT ["/bench.sh"]

# --- production image (last stage = default for a plain `docker build`) -------
FROM base AS miner
ENTRYPOINT ["/entrypoint.sh"]
