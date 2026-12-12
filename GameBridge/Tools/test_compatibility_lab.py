"""Offline tests for planning and reading logs. No compiler or runtime is involved."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("compatibility-lab.py")
spec = importlib.util.spec_from_file_location("compatibility_lab", SCRIPT)
lab = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lab)


class CompatibilityLabTests(unittest.TestCase):
    def test_avx2_requires_both_vector_state_and_verified_results(self):
        sample = "VECTORS bits=64 avx=1 avx2=1 win_avx2=0\n"
        result = lab.read_metrics("vectors", sample + "PASS vectors")
        self.assertEqual(result, {"avx": True, "avx2": True, "windowsAVX2": False})
        for text in [sample, sample + sample + "PASS vectors", "PASS vectors",
                     "VECTORS bits=64 avx=0 avx2=1 win_avx2=1\nPASS vectors",
                     "VECTORS bits=32 avx=1 avx2=1 win_avx2=1\nPASS vectors"]:
            with self.assertRaises(ValueError):
                lab.read_metrics("vectors", text)

    def test_default_is_passive_even_with_an_output_path(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "unused"
            stdout = io.StringIO()
            with patch.object(sys, "argv", [str(SCRIPT), "--output", str(output)]), \
                    patch.object(lab.subprocess, "Popen") as child, contextlib.redirect_stdout(stdout):
                self.assertEqual(lab.main(), 0)
            child.assert_not_called()
            self.assertFalse(output.exists())
            plan = json.loads(stdout.getvalue())
            self.assertTrue(plan["passive"])
            self.assertEqual(plan["parallelism"], 1)
            self.assertFalse(plan["startsSteam"])
            self.assertEqual(plan["cases"], list(lab.CASES))

    def test_safe_mode_rejects_execution_before_compiling(self):
        stderr = io.StringIO()
        with patch.object(sys, "argv", [str(SCRIPT), "--execute"]), \
                patch.dict(lab.os.environ, GAMEBRIDGE_SAFE_MODE="1"), \
                patch.object(lab.subprocess, "Popen") as child, contextlib.redirect_stderr(stderr):
            with self.assertRaises(SystemExit):
                lab.main()
        child.assert_not_called()
        self.assertIn("Safe mode", stderr.getvalue())

    def test_wrong_architecture_and_incomplete_frames_do_not_pass(self):
        platform = "PLATFORM bits=32 page=4096 atomic_ms=4.2 audio_query=0 controller_query=1167\nPASS platform"
        self.assertEqual(lab.read_metrics("wow64", platform)["bits"], 32)
        with self.assertRaises(ValueError):
            lab.read_metrics("platform", platform)
        frames = "STRESS frames=210 fps=99.3 p1_fps=65.1 p95_ms=12.4 p99_ms=17.2"
        self.assertEqual(lab.read_metrics("dx11", frames)["p99Ms"], 17.2)
        with self.assertRaises(ValueError):
            lab.read_metrics("dx11", frames.replace("210", "4"))
        with self.assertRaises(ValueError):
            lab.read_metrics("dx9", "Program exited successfully")

    def test_pixel_and_dll_results_require_the_exact_architecture_and_api(self):
        frame = "PASS readback dx11 bits=32 pixels=153 feature=0xb000"
        self.assertEqual(lab.read_metrics("readback11-x86", frame), {"pixels": 153, "featureLevel": "0xb000"})
        for case in ("readback11", "readback12", "modules", "modules-x86"):
            with self.assertRaises(ValueError):
                lab.read_metrics(case, frame)
        with self.assertRaises(ValueError):
            lab.read_metrics("readback11-x86", frame.replace("153", "152"))

    def test_presentation_requires_exact_frame_and_bitness_markers(self):
        present = "PASS present dx11 bits=64 frames=4"
        self.assertEqual(lab.read_metrics("present11", present)["frames"], 4)
        dx12 = "PASS present dx12 bits=64 frames=4 pixels=61440"
        older = "PASS present dx9 bits=32 frames=4 pixels=24576"
        self.assertEqual(lab.read_metrics("present9-x86", older), {"frames": 4, "pixels": 24576})
        for case in ["present8-x86", "present9", "dx9", "present11-x86"]:
            with self.assertRaises(ValueError):
                lab.read_metrics(case, older)
        self.assertEqual(lab.read_metrics("present12", dx12), {"frames": 4, "pixels": 61440})
        for invalid in [present, dx12.replace("61440", "61439"), dx12 + "0"]:
            with self.assertRaises(ValueError):
                lab.read_metrics("present12", invalid)
        for invalid in [present + "0", present.replace("64", "32"), "PASS readback dx11 bits=64 pixels=153"]:
            with self.assertRaises(ValueError):
                lab.read_metrics("present11", invalid)
        with self.assertRaises(ValueError):
            lab.read_metrics("readback11", "PASS readback dx11 bits=64 pixels=1530 feature=0xb000")

    def test_vulkan_and_legacy_readback_require_complete_results(self):
        marker = "PASS vulkan bits=32 devices="
        self.assertEqual(lab.read_metrics("wine-vulkan-x86", marker + "1\r\n"), {"devices": 1})
        for value in ("", "0", "1abc", "4294967296"):
            with self.assertRaises(ValueError):
                lab.read_metrics("wine-vulkan-x86", marker + value)
        with self.assertRaises(ValueError):
            lab.read_metrics("wine-vulkan", marker + "1")
        with self.assertRaises(ValueError):
            lab.read_metrics("dx9-x64", "PASS dx9 readback bits=64 pixels=40960")

    def test_dx12_without_upscaling_cannot_pass_the_metalfx_case(self):
        text = ("[d3d12-scene] Render 2560x1440 | xess=OFF\n"
                "[d3d12-scene] 160 frames: 72.0 FPS (avg 13.89 ms | p50 13.20 ms | p95 15.50 ms | p99 21.00 ms)")
        self.assertEqual(lab.read_metrics("dx12", text)["fps"], 72)
        with self.assertRaises(ValueError):
            lab.read_metrics("metalfx", text)
        self.assertEqual(lab.read_metrics("metalfx", text.replace("OFF", "ON (MetalFX4)"))["frames"], 160)
