#!/usr/bin/env python3
"""Check GitHub Releases for the bundled miners and update Dockerfile ARGs.

Uses only the Python 3 standard library. Reads GITHUB_TOKEN from the
environment if available to avoid unauthenticated API rate limits.

Usage:
  python3 scripts/update-miners.py            # update Dockerfile in-place
  python3 scripts/update-miners.py --check    # dry run; exit 2 if updates exist
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

DOCKERFILE = Path(__file__).resolve().parent.parent / "Dockerfile"

MINERS = [
    {
        "key": "GREEN",
        "name": "redPeaRL green",
        "repo": "redPeaRL-miner/redpearl-miner-releases-nvidia",
        "asset": lambda v: f"redpearl-miner-{v}-linux-x64.tar.gz",
        # Only the GeForce-edition "-green" releases of that repo.
        "tag_suffix": "-green",
        # The version goes into a download URL in the Dockerfile RUN line.
        "version_re": r"^[0-9][0-9A-Za-z._-]*$",
    },
    {
        "key": "PEAK",
        "name": "peakminer",
        "repo": "peakminer/peakminer",
        "asset": lambda v: f"peakminer-{v}-linux-x86_64",
    },
    {
        "key": "KRIG",
        "name": "krig-miner",
        "repo": "kryptex/krig-miner",
        "asset": lambda v: f"krig-miner-{v}-linux-x64.tar.gz",
    },
    {
        "key": "SRB",
        "name": "SRBMiner",
        "repo": "doktor83/SRBMiner-Multi",
        "asset": lambda v: f"SRBMiner-Multi-{v.replace('.', '-')}-Linux.tar.gz",
    },
    {
        "key": "BZ",
        "name": "BzMiner",
        "repo": "bzminer/bzminer",
        "asset": lambda v: f"bzminer_v{v}_linux.tar.gz",
    },
]


def github_headers() -> dict[str, str]:
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "pearl-salad-nvidia-updater",
    }
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def fetch_latest_release(repo: str) -> dict:
    url = f"https://api.github.com/repos/{repo}/releases/latest"
    req = urllib.request.Request(url, headers=github_headers())
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def fetch_latest_release_with_suffix(repo: str, suffix: str) -> dict | None:
    """Newest published (non-draft, non-prerelease) release whose tag ends in suffix."""
    url = f"https://api.github.com/repos/{repo}/releases?per_page=100"
    req = urllib.request.Request(url, headers=github_headers())
    with urllib.request.urlopen(req, timeout=30) as resp:
        releases = json.loads(resp.read().decode("utf-8"))
    for rel in releases:
        if rel.get("draft") or rel.get("prerelease"):
            continue
        if str(rel.get("tag_name", "")).endswith(suffix):
            return rel
    return None


def compute_sha256(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "pearl-salad-nvidia-updater"})
    h = hashlib.sha256()
    with urllib.request.urlopen(req, timeout=180) as resp:
        while True:
            chunk = resp.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def get_arg(text: str, name: str) -> str | None:
    m = re.search(rf"^ARG\s+{re.escape(name)}=(\S+)\s*$", text, re.MULTILINE)
    return m.group(1) if m else None


def set_arg(text: str, name: str, value: str) -> str:
    new_text, count = re.subn(
        rf"^(ARG\s+{re.escape(name)}=)\S+(\s*)$",
        rf"\g<1>{value}\g<2>",
        text,
        count=1,
        flags=re.MULTILINE,
    )
    if count != 1:
        raise RuntimeError(f"Expected 1 ARG {name}=... line in Dockerfile, found {count}")
    return new_text


def write_github_output(values: dict[str, str]) -> None:
    out_path = os.environ.get("GITHUB_OUTPUT")
    if not out_path:
        return
    with open(out_path, "a", encoding="utf-8") as fh:
        for k, v in values.items():
            fh.write(f"{k}={v}\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check",
        action="store_true",
        help="Check for updates without modifying Dockerfile (exit 2 if updates exist).",
    )
    parser.add_argument(
        "--dockerfile",
        type=Path,
        default=DOCKERFILE,
        help="Path to Dockerfile (default: repo root Dockerfile).",
    )
    args = parser.parse_args()

    text = args.dockerfile.read_text(encoding="utf-8")
    changes: list[str] = []

    for miner in MINERS:
        key = miner["key"]
        ver_arg = f"{key}_VERSION"
        sha_arg = f"{key}_SHA256"
        cur_ver = get_arg(text, ver_arg)
        cur_sha = get_arg(text, sha_arg)
        if not cur_ver or not cur_sha:
            print(f"ERROR: missing {ver_arg} or {sha_arg} in {args.dockerfile}", file=sys.stderr)
            return 1

        try:
            if miner.get("tag_suffix"):
                rel = fetch_latest_release_with_suffix(miner["repo"], miner["tag_suffix"])
            else:
                rel = fetch_latest_release(miner["repo"])
        except urllib.error.URLError as exc:
            print(f"ERROR: failed to query {miner['repo']}: {exc}", file=sys.stderr)
            return 1
        if rel is None:
            print(
                f"WARNING: {miner['repo']} has no release with a tag ending in {miner['tag_suffix']!r}; skipping",
                file=sys.stderr,
            )
            continue

        tag = rel.get("tag_name", "")
        latest_ver = tag.lstrip("v")
        if miner.get("version_re") and not re.fullmatch(miner["version_re"], latest_ver):
            print(
                f"ERROR: {miner['name']} version {latest_ver!r} (tag {tag!r}) is not a valid version string; not updating",
                file=sys.stderr,
            )
            return 1
        asset_name = miner["asset"](latest_ver)
        asset = next((a for a in rel.get("assets", []) if a.get("name") == asset_name), None)
        if not asset:
            print(
                f"WARNING: {miner['name']} {tag} has no asset named {asset_name!r}; skipping",
                file=sys.stderr,
            )
            continue

        digest = asset.get("digest") or ""
        if digest.startswith("sha256:"):
            latest_sha = digest.split(":", 1)[1]
        else:
            print(f"Computing SHA-256 for {asset_name} (no GitHub digest field)...")
            latest_sha = compute_sha256(asset["browser_download_url"])

        if latest_ver == cur_ver and latest_sha == cur_sha:
            print(f"ok      {miner['name']:10s} {cur_ver} (up to date)")
            continue

        if latest_ver != cur_ver:
            desc = f"{miner['name']} {cur_ver} -> {latest_ver}"
        else:
            desc = f"{miner['name']} {cur_ver} (sha256 updated)"
        print(f"update  {desc}")
        changes.append(desc)
        text = set_arg(text, ver_arg, latest_ver)
        text = set_arg(text, sha_arg, latest_sha)

    if not changes:
        print("All miners are up to date.")
        write_github_output({"updated": "false", "summary": ""})
        return 0

    summary = ", ".join(changes)
    if args.check:
        print(f"Updates available: {summary}")
        write_github_output({"updated": "true", "summary": summary})
        return 2

    args.dockerfile.write_text(text, encoding="utf-8", newline="\n")
    print(f"Updated {args.dockerfile}: {summary}")
    write_github_output({"updated": "true", "summary": summary})
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
