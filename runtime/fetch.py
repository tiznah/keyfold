#!/usr/bin/env python3
"""Fetch bottles from Homebrew's formula catalog and verify before extraction."""
import concurrent.futures
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
import sys
import os

os.chdir(Path(__file__).resolve().parent)
cache = Path("cache")
cache.mkdir(exist_ok=True)
tag = "arm64_tahoe"
lockfile = Path("bottles.json")
locked = json.loads(lockfile.read_text()) if lockfile.exists() else {}

def curl(url, path, auth=False):
    tmp = path.with_suffix(".download")
    cmd = ["/usr/bin/curl", "-qfsSL", "--proto", "=https", "--retry", "2", "--max-time", "100"]
    if auth:
        # Public GHCR anonymous pull convention. QQ== represents a single letter A.
        cmd += ["-H", "Authorization: Bearer QQ=="]
    subprocess.run(cmd + [url, "-o", str(tmp)], check=True)
    tmp.replace(path)

def resolve(name):
    if not re.fullmatch(r"[a-z0-9-]+", name):
        raise ValueError(name)
    if name in locked:
        data = locked[name]
    else:
        formula = cache / (name + ".json")
        if not formula.exists(): curl("https://formulae.brew.sh/api/formula/" + name + ".json", formula)
        doc = json.loads(formula.read_text())
        blob = doc["bottle"]["stable"]["files"][tag]
        data = dict(name=name, version=doc["versions"]["stable"], sha256=blob["sha256"],
                    license=doc["license"], url=blob["url"], tag=tag, source=doc["urls"]["stable"]["url"])
    digest = data["sha256"]
    if not re.fullmatch("[0-9a-f]{64}", digest) or data["url"] != "https://ghcr.io/v2/homebrew/core/" + name + "/blobs/sha256:" + digest:
        raise ValueError("Unexpected Homebrew URL or SHA-256 for " + name)
    output = cache / (name + ".tar.gz")
    if not output.exists(): curl(data["url"], output, True)
    actual = sha256(output.read_bytes()).hexdigest()
    if actual != digest: raise ValueError(f"{name}: SHA-256 mismatch {actual}")
    print("VERIFIED", name, data["version"], digest, flush=True)
    subprocess.run(["/usr/bin/tar", "-xzf", str(output), "-C", str(cache), "--no-same-owner", "--no-same-permissions"], check=True)
    return data

if __name__ == "__main__":
    targets=sys.argv[1:] or list(locked)
    if not targets: sys.exit("Supply formula names or an existing bottles.json")
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        data=list(pool.map(resolve, targets))
    locked.update((d['name'],d) for d in data)
    lockfile.write_text(json.dumps(locked, indent=2, sort_keys=True) + "\n")
