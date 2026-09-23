#!/usr/bin/env python3
"""Stage exactly the official packages requested by this prefix's Steam updater.

Does not modify Steam binaries, manifests, settings, or authentication. Steam
must be stopped before publishing the verified files into its package cache.
"""
import argparse
import concurrent.futures
import hashlib
import json
import re
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("data_directory", type=Path)
parser.add_argument("--publish", action="store_true")
parser.add_argument("--cache", type=Path, help="Read-only vendor package cache to reuse after verification")
args = parser.parse_args()
root = args.data_directory.resolve()
steam = root / "prefixes/steam/drive_c/Program Files (x86)/Steam"
log = (steam / "logs/bootstrap_log.txt").read_text(errors="replace")
urls = sorted(set(re.findall(r"Add pending download: (https://(?:cdn\.steamstatic\.com/client/|client-update\.steamstatic\.com/)[A-Za-z0-9_.-]+)", log)))
if not 1 <= len(urls) <= 80:
    raise SystemExit("Unexpected Steam package count; refusing to fetch.")
staging = root / "downloads/steam-update-cache"
staging.mkdir(parents=True, exist_ok=True)

def digest(path):
    value = hashlib.sha1()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()

def package_info(url):
    name = url.rsplit("/", 1)[1]
    match = re.fullmatch(r"[A-Za-z0-9_-]+\.zip(?:\.vz)?\.([0-9a-f]{40})(?:_([0-9]+))?", name)
    if not match:
        raise RuntimeError(f"Unexpected package name: {name}")
    return name, match[1], int(match[2]) if match[2] else None

def valid(path, expected, size):
    return path.is_file() and (size is None or path.stat().st_size == size) and digest(path) == expected

def fetch(url):
    name, expected, size = package_info(url)
    target = staging / name
    if not valid(target, expected, size) and args.cache:
        cached = args.cache / name
        if valid(cached, expected, size):
            subprocess.run(["/bin/cp", "-c", str(cached), str(target)], check=True)
    if not valid(target, expected, size):
        partial = staging / (name + ".partial")
        subprocess.run(["/usr/bin/curl", "--fail", "--silent", "--show-error", "--location",
                        "--proto", "=https", "--proto-redir", "=https", "--retry", "2", "--connect-timeout", "20",
                        "--max-time", "300", url, "-o", str(partial)], check=True)
        if not valid(partial, expected, size):
            raise RuntimeError(f"Package checksum or size mismatch: {name}")
        partial.replace(target)
    return {"url": url, "name": name, "sha1": expected, "bytes": target.stat().st_size}

if args.publish:
    # Call only after stopping this prefix's updater, to avoid file-write races.
    results = []
    package = steam / "package"
    package.mkdir(exist_ok=True)
    for url in urls:
        name, expected, size = package_info(url)
        source = staging / name
        if not valid(source, expected, size):
            raise SystemExit(f"A verified staged package is missing: {name}")
        results.append((source, package / name))
    for source, destination in results:
        source.replace(destination)
    print(f"Published {len(results)} verified packages.", flush=True)
else:
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(fetch, urls))
    report = {"packages": results, "total_bytes": sum(x["bytes"] for x in results)}
    (root / "steam-update-prefetch.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"Verified {len(results)} official packages, {report['total_bytes']:,} bytes.", flush=True)
