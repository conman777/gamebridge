"""Synthetic offline tests; no runtime, Steam or game access."""

import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("analyze-mvk-trace.py")
SPEC = importlib.util.spec_from_file_location("analyze_mvk_trace", SCRIPT)
ANALYZER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ANALYZER)


class TraceAnalyzerTests(unittest.TestCase):
    def run_fixture(self, data, *arguments):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "synthetic-private-path.trace"
            path.write_bytes(data)
            result = subprocess.run(
                [sys.executable, str(SCRIPT), str(path), *arguments],
                capture_output=True, text=True, check=False,
            )
        self.assertEqual(result.stderr, "")
        return result, json.loads(result.stdout)

    def test_only_completed_duration_records_are_reported(self):
        fixture = (
            b"unrelated account=synthetic-secret payload=0xDEADBEEF\n"
            b"[mvk-trace] vkQueueSubmit() { [17/29/synthetic-thread]\n"
            b"[mvk-trace] } vkQueueSubmit [50.0000 ms]\n"
            b"[mvk-trace] } vkQueueSubmit [75.2500 ms]\n"
            b"[mvk-trace] [17/29/synthetic-thread] } vkQueueSubmit [2.5000 ms]\n"
            b"[mvk-trace] } vkQueueSubmit [17/29/synthetic-thread] [3.2500 ms]\n"
            b"[mvk-trace] } vkQueueSubmit [4.0000 ms] [17/29/synthetic-thread]\n"
            b"[mvk-trace] } vkQueuePresentKHR [0.2500 ms]\n"
            b"[mvk-trace] } vkQueueSubmit\n"
            b"[mvk-trace] } vkQueueSubmit [nan ms]\n"
            b"[mvk-trace] } vkQueueSubmit [-1 ms]\n"
            b"[mvk-trace] } vkQueueSubmit [100 ms] payload=0xDEADBEEF\n"
        )
        result, report = self.run_fixture(fixture)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(report["matched_call_count"], 6)
        self.assertEqual(report["functions"]["vkQueueSubmit"], {
            "count": 5, "total_ms": 135.0, "max_ms": 75.25,
            "count_over_50ms": 1, "top_ms": [75.25, 50.0, 4.0, 3.25, 2.5],
        })
        for private in ("synthetic-secret", "DEADBEEF", "synthetic-thread", "synthetic-private-path"):
            self.assertNotIn(private, result.stdout)

    def test_offset_keeps_complete_lines_and_skips_partial_line(self):
        first = b"[mvk-trace] } vkQueueSubmit [99.0000 ms]\n"
        second = b"[mvk-trace] } vkQueueSubmit [1.0000 ms]\n"
        for offset in (1, len(first)):
            result, report = self.run_fixture(first + second, "--offset", str(offset))
            self.assertEqual(result.returncode, 0)
            self.assertEqual(report["functions"]["vkQueueSubmit"]["count"], 1)
            self.assertEqual(report["functions"]["vkQueueSubmit"]["total_ms"], 1.0)

    def test_oversized_line_is_discarded_and_top_ten_bounded(self):
        fixture = b"x" * (ANALYZER.MAX_LINE_BYTES * 3)
        fixture += b"[mvk-trace] } vkQueueSubmit [9999 ms]\n"
        fixture += b"".join(
            f"[mvk-trace] }} vkQueueSubmit [{value}.0000 ms]\n".encode()
            for value in range(30)
        )
        result, report = self.run_fixture(fixture)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(report["skipped_oversized_lines"], 1)
        self.assertEqual(report["matched_call_count"], 30)
        self.assertEqual(report["functions"]["vkQueueSubmit"]["top_ms"], list(range(29, 19, -1)))

    def test_distinct_function_limit_is_explicit(self):
        fixture = b"".join(
            f"[mvk-trace] }} vkSynthetic{value} [1 ms]\n".encode()
            for value in range(ANALYZER.MAX_FUNCTIONS + 1)
        )
        result, report = self.run_fixture(fixture)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(report, {"error": "function_limit_exceeded"})

    def test_truncated_oversized_line_stops_instead_of_looping(self):
        stream = io.BytesIO(b"x" * (ANALYZER.MAX_LINE_BYTES + 2))
        with self.assertRaisesRegex(ANALYZER.AnalysisError, "input_changed_during_read"):
            ANALYZER.bounded_line(stream, ANALYZER.MAX_LINE_BYTES * 3)

    def test_invalid_offsets_do_not_expose_paths(self):
        for offset, error in (("-1", "invalid_offset"), ("100", "offset_beyond_file"), ("secret", "invalid_arguments")):
            result, report = self.run_fixture(b"abc\n", "--offset", offset)
            self.assertEqual(result.returncode, 2)
            self.assertEqual(report, {"error": error})


if __name__ == "__main__":
    unittest.main()
