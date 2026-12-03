"""Synthetic acceptance-evidence checks; no native binary or runtime execution."""

from contextlib import redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT_DIR = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("native_acceptance", SCRIPT_DIR / "run-native-acceptance.py")
acceptance = importlib.util.module_from_spec(SPEC)
with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
    SPEC.loader.exec_module(acceptance)


class NativeAcceptanceTests(unittest.TestCase):
    def artifacts(self):
        return {role: {"path": "/synthetic/" + role, "sha256": "a" * 64, "dev": 4, "ino": index + 1,
                       "size": 64, "format": file_format}
                for index, (role, file_format) in enumerate(acceptance.FORMATS.items())}

    def output(self, artifacts):
        lines = ["GAMEBRIDGE_STAGE_PASS stage=" + stage for stage in sorted(acceptance.REQUIRED_STAGES)]
        lines.append("GAMEBRIDGE_FIXTURE_PASS cpu_api=1 graphics_api=1 runtime_provider=UNVERIFIED")
        for pid in (101, 102):
            for role in ("fixture", "fex", "d3d11", "dxgi", "winemetal"):
                entry = artifacts[role]
                lines.append(f"GAMEBRIDGE_IMAGE_LOADED pid={pid} dev={entry['dev']} ino={entry['ino']} size={entry['size']} path_hex={entry['path'].encode().hex()}")
            for role in ("ntdll", "winemetal_unix"):
                lines.append(f"dyld[{pid}]: {artifacts[role]['path']}")
        return "\n".join(lines)

    def test_full_fixture_and_actual_loaded_identities_still_leave_display_and_game_pending(self):
        artifacts = self.artifacts()
        result = acceptance.evaluate_output(self.output(artifacts), artifacts, 0, {"stopped": True}, True)
        self.assertTrue(result["native_pipeline_api_verified"])
        self.assertTrue(result["child_native_routing_verified"])
        self.assertFalse(result["display_verified"])
        self.assertFalse(result["overall_acceptance_passed"])

    def test_success_marker_without_loaded_descriptor_evidence_fails(self):
        artifacts = self.artifacts()
        output = "\n".join(line for line in self.output(artifacts).splitlines() if not line.startswith("GAMEBRIDGE_IMAGE_LOADED"))
        self.assertFalse(acceptance.evaluate_output(output, artifacts, 0, {"stopped": True}, True)["native_pipeline_api_verified"])

    def test_other_inode_or_missing_child_cannot_verify_native_pipeline(self):
        artifacts = self.artifacts()
        for output in (self.output(artifacts).replace("ino=4 ", "ino=999 "),
                       "\n".join(line for line in self.output(artifacts).splitlines() if "pid=102 " not in line and "dyld[102]" not in line)):
            with self.subTest(output=output[:60]):
                self.assertFalse(acceptance.evaluate_output(output, artifacts, 0, {"stopped": True}, True)["native_pipeline_api_verified"])

    def test_cleanup_failure_changed_artifacts_and_cpu_only_are_incomplete(self):
        artifacts = self.artifacts()
        output = self.output(artifacts)
        for actual, cleanup, unchanged in ((output, {"stopped": False}, True), (output, {"stopped": True}, False),
                                            (output + "\nGAMEBRIDGE_CPU_ONLY_DIAGNOSTIC_PASS", {"stopped": True}, True)):
            self.assertFalse(acceptance.evaluate_output(actual, artifacts, 0, cleanup, unchanged)["native_pipeline_api_verified"])

    def test_ordinary_amd64_header_does_not_establish_arm64ec(self):
        header = bytearray(1024)
        header[:2] = b"MZ"
        struct.pack_into("<I", header, 0x3C, 64)
        header[64:68] = b"PE\0\0"
        struct.pack_into("<H", header, 68, 0x8664)
        acceptance.inspect_format(header, "pe-amd64")
        with self.assertRaises(ValueError):
            acceptance.inspect_format(header, "pe-arm64ec")

    def test_default_plan_is_passive_and_uses_full_fixture(self):
        with tempfile.TemporaryDirectory(prefix="native-acceptance-test-") as folder:
            lab = Path(folder) / "uncreated"
            output = io.StringIO()
            with patch.object(acceptance, "lab_root", return_value=lab), patch.object(acceptance, "validate_lab"), \
                 patch.object(acceptance, "run_bounded", side_effect=AssertionError("runtime forbidden")) as run, \
                 redirect_stdout(output):
                self.assertEqual(acceptance.main([]), 0)
            plan = json.loads(output.getvalue())
            self.assertTrue(plan["dry_run"])
            self.assertNotIn("--cpu-only", plan["command"])
            self.assertFalse(lab.exists())
            run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
