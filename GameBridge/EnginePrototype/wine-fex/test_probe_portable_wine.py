"""Passive startup-probe planning uses synthetic paths and forbids subprocesses."""

from contextlib import redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT_DIR = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("portable_probe", SCRIPT_DIR / "probe-portable-wine.py")
probe = importlib.util.module_from_spec(SPEC)
with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
    SPEC.loader.exec_module(probe)


class PassiveProbeTests(unittest.TestCase):
    def test_fex_integration_plan_never_compiles_or_starts_any_process(self):
        with tempfile.TemporaryDirectory(prefix="portable-probe-test-") as folder:
            lab = Path(folder) / "uncreated lab"
            output = io.StringIO()
            with patch.object(probe, "lab_root", return_value=lab), patch.object(probe, "validate_lab"), \
                 patch.object(probe, "run_bounded", side_effect=AssertionError("process forbidden")) as bounded, \
                 patch.object(probe.subprocess, "run", side_effect=AssertionError("process forbidden")) as run, \
                 redirect_stdout(output):
                status = probe.main(["--dry-run", "--fixture", "integration", "--fex", "--fex-16k"])
            self.assertEqual(status, 0)
            self.assertFalse(lab.exists())
            plan = json.loads(output.getvalue())
            self.assertTrue(plan["graphics_skipped"])
            self.assertEqual(plan["command"][-1], "--cpu-only")
            bounded.assert_not_called()
            run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
