#!/usr/bin/env python3
"""Summarize MoltenVK duration records without copying log text into output.

Usage: python3 analyze-mvk-trace.py TRACE_FILE [--offset BYTE_OFFSET]
Reads a snapshot of the file length; does not follow appended data. An offset
inside a line skips that partial line. Memory is bounded by a 4096-byte line
limit, 1024 distinct function names, and ten durations per function.

MoltenVK 1.4 emits: [mvk-trace] } vkFunction [12.3456 ms]
Source: KhronosGroup/MoltenVK v1.4.0, MoltenVK/Vulkan/vulkan.mm.
"""

import argparse
import heapq
import json
import math
import os
import re
import sys


MAX_LINE_BYTES = 4096
MAX_FUNCTIONS = 1024
TOP_COUNT = 10
# Thread decorations are discarded, including an optional thread name.
THREAD = rb"\[(?:0x)?[0-9a-fA-F]+(?:/(?:0x)?[0-9a-fA-F]+(?:/[^\]\r\n]{0,256})?)?\]"
DURATION = re.compile(
    rb"\s*\[mvk-trace\]\s*(?:" + THREAD + rb"\s*)?\}\s*"
    rb"(?P<function>vk[A-Z][A-Za-z0-9_]{0,125})(?:\(\))?\s+"
    rb"(?:" + THREAD + rb"\s+)?"
    rb"\[(?P<duration>[0-9]{1,20}(?:\.[0-9]{1,9})?)\s+ms\]"
    rb"(?:\s+" + THREAD + rb")?\s*"
)


class AnalysisError(Exception):
    """Carries a fixed, non-sensitive error code only."""


def bounded_line(stream, end):
    """Return one bounded line, or None after discarding an oversized line."""
    line = stream.readline(min(MAX_LINE_BYTES + 1, end - stream.tell()))
    if len(line) <= MAX_LINE_BYTES:
        return line
    while not line.endswith(b"\n") and stream.tell() < end:
        line = stream.readline(min(MAX_LINE_BYTES + 1, end - stream.tell()))
        if not line:
            raise AnalysisError("input_changed_during_read")
    return None


def analyze(path, offset=0):
    if offset < 0:
        raise AnalysisError("invalid_offset")
    functions = {}
    matched = oversized = 0
    with open(path, "rb") as stream:
        end = os.fstat(stream.fileno()).st_size
        if offset > end:
            raise AnalysisError("offset_beyond_file")
        if offset:
            stream.seek(offset - 1)
            if stream.read(1) != b"\n" and offset < end:
                bounded_line(stream, end)
        while stream.tell() < end:
            line = bounded_line(stream, end)
            if line is None:
                oversized += 1
                continue
            if not line:
                # The file may have been truncated after taking the snapshot.
                raise AnalysisError("input_changed_during_read")
            record = DURATION.fullmatch(line)
            if record is None:
                continue
            name = record["function"].decode("ascii")
            duration = float(record["duration"])
            if name not in functions:
                if len(functions) >= MAX_FUNCTIONS:
                    raise AnalysisError("function_limit_exceeded")
                functions[name] = {
                    "count": 0,
                    "total_ms": 0.0,
                    "max_ms": 0.0,
                    "count_over_50ms": 0,
                    "top_ms": [],
                }
            stats = functions[name]
            total = stats["total_ms"] + duration
            if not math.isfinite(total):
                raise AnalysisError("numeric_limit_exceeded")
            stats["count"] += 1
            stats["total_ms"] = total
            stats["max_ms"] = max(stats["max_ms"], duration)
            stats["count_over_50ms"] += duration > 50.0
            if len(stats["top_ms"]) < TOP_COUNT:
                heapq.heappush(stats["top_ms"], duration)
            else:
                heapq.heappushpop(stats["top_ms"], duration)
            matched += 1
    for stats in functions.values():
        stats["total_ms"] = round(stats["total_ms"], 4)
        stats["top_ms"].sort(reverse=True)
    return {
        "schema_version": 1,
        "offset_bytes": offset,
        "snapshot_end_bytes": end,
        "matched_call_count": matched,
        "skipped_oversized_lines": oversized,
        "functions": dict(sorted(functions.items())),
    }


class SafeParser(argparse.ArgumentParser):
    def error(self, message):
        raise AnalysisError("invalid_arguments")


def main(argv=None):
    parser = SafeParser(description=__doc__)
    parser.add_argument("input_file")
    parser.add_argument("--offset", type=int, default=0, metavar="BYTES")
    try:
        args = parser.parse_args(argv)
        result = analyze(args.input_file, args.offset)
    except AnalysisError as error:
        print(json.dumps({"error": str(error)}))
        return 2
    except (OSError, ValueError, OverflowError):
        # Never include exception text: it can contain the input path.
        print(json.dumps({"error": "input_read_failed"}))
        return 2
    print(json.dumps(result, indent=2, allow_nan=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
