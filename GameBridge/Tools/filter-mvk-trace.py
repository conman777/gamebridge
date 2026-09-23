#!/usr/bin/env python3
"""Drain Wine output, saving only slow MoltenVK call durations and aggregate counts.
Non-trace output is discarded. This process exits when the source pipe closes.
"""
import json
from pathlib import Path
import re
import sys
import time

output = Path(sys.argv[1])
pattern = re.compile(rb'\[mvk-trace\].*?\}\s*(vk\w+).*?\[\s*([0-9]+(?:\.[0-9]+)?)\s*ms\]')
stats = {}
last_save = time.monotonic()

def save():
    target = output.with_suffix('.summary.json')
    temporary = target.with_suffix('.tmp')
    temporary.write_text(json.dumps({'scope': 'MoltenVK calls only; tracing adds overhead', 'functions': stats}, indent=2))
    temporary.replace(target)

with output.open('x') as sink:
    try:
        for line in sys.stdin.buffer:
            match = pattern.search(line)
            if not match:
                continue
            name = match[1].decode('ascii')
            duration = float(match[2])
            row = stats.setdefault(name, {'count': 0, 'total_ms': 0.0, 'max_ms': 0.0, 'over_50ms': 0})
            row['count'] += 1
            row['total_ms'] += duration
            row['max_ms'] = max(row['max_ms'], duration)
            row['over_50ms'] += duration >= 50
            if duration >= 2:
                sink.write(f'[mvk-trace] }} {name} [{duration:.6f} ms]\n')
                sink.flush()
            if time.monotonic() - last_save >= 2:
                save()
                last_save = time.monotonic()
    finally:
        save()
