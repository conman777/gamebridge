#!/usr/bin/env python3
"""Fetch one hash-named Steam package with bounded HTTPS range requests."""
import concurrent.futures
import hashlib
import re
import subprocess
import sys
from pathlib import Path

url, folder = sys.argv[1:]
match = re.fullmatch(r"https://client-update\.steamstatic\.com/([A-Za-z0-9_-]+\.zip\.vz\.([0-9a-f]{40})_([0-9]+))", url)
if not match:
    raise SystemExit("Expected a hash-named official Steam update package.")
name, expected, length = match[1], match[2], int(match[3])
if not 1 <= length <= 300_000_000:
    raise SystemExit("Unexpected package size.")
directory = Path(folder)
directory.mkdir(parents=True, exist_ok=True)
count = 8
size = (length + count - 1) // count

def fetch(index):
    first, last = index * size, min(length - 1, (index + 1) * size - 1)
    part = directory / f"{name}.part-{index}"
    existing = part.stat().st_size if part.exists() else 0
    if existing == last - first + 1:
        return part
    if existing > last - first + 1:
        raise RuntimeError(f"Unexpected existing range size: {part}")
    first += existing
    tail = directory / f"{name}.tail-{index}"
    code = subprocess.check_output(["/usr/bin/curl", "--silent", "--show-error", "--fail", "--location",
        "--proto", "=https", "--proto-redir", "=https", "--retry", "2", "--connect-timeout", "20",
        "--max-time", "600", "--range", f"{first}-{last}", "--output", str(tail),
        "--write-out", "%{http_code}", url], text=True)
    if code != "206" or tail.stat().st_size != last - first + 1:
        raise RuntimeError(f"Invalid range response for part {index}: {code}")
    with part.open("ab") as output, tail.open("rb") as incoming:
        for block in iter(lambda: incoming.read(1024 * 1024), b""):
            output.write(block)
    tail.unlink()
    return part

with concurrent.futures.ThreadPoolExecutor(max_workers=count) as pool:
    parts = list(pool.map(fetch, range(count)))
temporary = directory / (name + ".assembled")
sha = hashlib.sha1()
with temporary.open("wb") as output:
    for part in parts:
        with part.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                output.write(block)
                sha.update(block)
if sha.hexdigest() != expected or temporary.stat().st_size != length:
    raise SystemExit("Assembled package checksum mismatch; not published.")
temporary.replace(directory / name)
for part in parts:
    part.unlink()
print(f"Verified {length:,} bytes; SHA-1 {expected}.")
