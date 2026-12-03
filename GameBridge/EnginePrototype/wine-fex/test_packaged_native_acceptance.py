"""Offline guards/evidence tests. Only synthetic files and system workers execute."""
import sys
sys.dont_write_bytecode = True

import argparse
from contextlib import redirect_stdout, redirect_stderr
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
def module(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value
runner = module("packaged_acceptance", "run-packaged-acceptance.py")
fixtures = module("provider_fixture_data", "test_prepare_native_provider.py")


class PackagedAcceptanceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="acceptance-test-", dir=runner.WORKSPACE / "GameBridge/.build-artifacts")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.provider = self.root / "provider"
        self.provider.mkdir()
        entries = []
        images = {"wine/bin/wine": fixtures.macho_bytes(file_type=2), "wine/bin/wineserver": fixtures.macho_bytes(file_type=2),
                  **{path: fixtures.macho_bytes() for path in runner.NATIVE_ROLES.values()},
                  **{path: fixtures.pe_bytes(0x8664, hybrid=True) for path in runner.COPIES}}
        for relative, data in images.items():
            target = self.provider / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
            executable = relative.startswith("wine/bin/")
            target.chmod(0o755 if executable else 0o644)
            entries.append({"path": relative, "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data), "executable": executable})
        self.manifest = {"schemaVersion": 1, "id": "native-wine-fex-dxmt", "architecture": "arm64", "minOS": "14.0",
                         "version": "synthetic", "experimental": True, "rosettaRequired": False,
                         "wineRelativePath": "wine/bin/wine", "wineserverRelativePath": "wine/bin/wineserver", "components": entries,
                         "relativeEnvironment": {"WINELOADER": ["wine/bin/wine"], "WINESERVER": ["wine/bin/wineserver"], "WINEDLLPATH": ["dxmt", "wine/lib/wine"]},
                         "prefixComponents": [{"sourcePath": source, "targetPath": "drive_c/windows/system32/" + name} for source, name in runner.COPIES.items()],
                         "registryEntries": [{"key": r"HKLM\Software\Microsoft\Wow64\amd64", "valueName": None, "value": "libarm64ecfex.dll", "type": "REG_SZ"}]}
        self.receipt = self.root / "provider-receipt.json"
        self.build_dir = self.root / "fixture"
        self.build_dir.mkdir()
        self.executable = self.build_dir / "gamebridge-integration.exe"
        self.executable.write_bytes(fixtures.pe_bytes(0x8664, hybrid=False, dll=False))
        scripts = ("build-fixture.py", "process_group.py", "native_support.py", "prepare-native-provider.py")
        self.build = {"schema_version": 1, "fixture": "native-combined", "build_passed": True, "returncode": 0,
                      "machine": "AMD64", "runtime_launched": False, "executable": str(self.executable), "bytes": self.executable.stat().st_size,
                      "sha256": self.sha(self.executable), "sources": {name: self.sha(HERE / name) for name in ("integration.c", "shaders.h")},
                      "build_scripts": {name: self.sha(HERE / name) for name in scripts}, "inputs_stable": True}
        records = {}
        for key in [*("source:" + name for name in ("integration.c", "shaders.h")), *("script:" + name for name in scripts), "tool:zig", "header:windows.h", "header:d3d11.h", "header:dxgi.h"]:
            group, name = key.split(":", 1)
            path = HERE / name if group in ("source", "script") else self.root / name
            records[key] = {"path": str(path), "resolved_path": str(path), "bytes": 1, "sha256": self.sha(path) if path.exists() else "a" * 64,
                            "device": 2, "inode": 3, "mtime_ns": 4, "ctime_ns": 4}
        self.build.update(input_identities_before=records, input_identities_after=records, compiler=records["tool:zig"])
        self.fixture_receipt = self.build_dir / "build-result.json"
        self.output = self.root / "acceptance-run"
        self.seal()

    @staticmethod
    def sha(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def seal(self):
        (self.provider / "provider.json").write_text(json.dumps(self.manifest))
        self.receipt.write_text(json.dumps({"recipe": "prepare-native-provider", "prepared": True, "experimental": True,
                                           "shipping_eligible": False, "files": len(self.manifest["components"]),
                                           "manifest_sha256": self.sha(self.provider / "provider.json")}))
        self.fixture_receipt.write_text(json.dumps(self.build))
        self.args = argparse.Namespace(provider=self.provider, provider_receipt=self.receipt,
            provider_receipt_sha256=self.sha(self.receipt), fixture_receipt=self.fixture_receipt,
            fixture_receipt_sha256=self.sha(self.fixture_receipt), output_dir=self.output, cpu_only=False, timeout=30)

    def argv(self):
        result = []
        for key in ("provider", "provider_receipt", "provider_receipt_sha256", "fixture_receipt", "fixture_receipt_sha256", "output_dir"):
            result += ["--" + key.replace("_", "-"), str(getattr(self.args, key))]
        return result

    def test_default_and_verified_plan_never_write_or_spawn(self):
        before = set(self.root.rglob("*"))
        for argv in ([], self.argv(), self.argv() + ["--cpu-only"]):
            with patch.object(runner, "run_capped", side_effect=AssertionError("native execution forbidden")), \
                 patch.object(runner, "OwnedForeground", side_effect=AssertionError("native execution forbidden")), redirect_stdout(io.StringIO()) as out:
                self.assertEqual(runner.main(argv), 0)
                self.assertFalse(json.loads(out.getvalue())["runtime_launched"])
        self.assertEqual(before, set(self.root.rglob("*")))
        self.assertFalse(self.output.exists())

    def test_safe_mode_blocks_run_before_inputs_or_writes(self):
        with patch.dict(os.environ, {"GAMEBRIDGE_SAFE_MODE": "1"}), patch.object(runner, "verify_inputs", side_effect=AssertionError("must reject first")), redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as failure:
                runner.main(self.argv() + ["--run"])
        self.assertEqual(failure.exception.code, 2)
        self.assertFalse(self.output.exists())

    def test_historical_cross_receipt_cannot_reach_future_executor(self):
        with patch.dict(os.environ, {"GAMEBRIDGE_SAFE_MODE": "0"}), patch.object(runner, "verify_inputs", return_value={"receipt_allows_run": False}), \
             patch.object(runner, "execute", side_effect=AssertionError("native execution forbidden")), redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as failure:
                runner.main(self.argv() + ["--run"])
        self.assertEqual(failure.exception.code, 2)
        self.assertFalse(self.output.exists())

    def test_historical_cross_helper_hashes_remain_passive_only(self):
        cross = self.build_dir / "gamebridge-cross-process-graphics.exe"
        self.executable.rename(cross)
        self.build.update(fixture="cross-process-graphics", executable=str(cross),
                          sources={"cross-process-graphics.c": self.sha(HERE / "cross-process-graphics.c")},
                          build_scripts={"build-cross-process-graphics.py": self.sha(HERE / "build-cross-process-graphics.py"), "process_group.py": "0" * 64})
        self.seal()
        context = runner.verify_inputs(self.args)
        self.assertFalse(context["receipt_allows_run"])
        self.assertIn("historical", context["fixture_provenance"])

    def test_receipt_seal_and_strict_success_fields_are_required(self):
        self.args.fixture_receipt_sha256 = "0" * 64
        with self.assertRaisesRegex(ValueError, "differs"):
            runner.verify_inputs(self.args)
        for key, bad in (("build_passed", "true"), ("returncode", False), ("runtime_launched", True), ("inputs_stable", False), ("schema_version", True)):
            with self.subTest(key=key):
                original = self.build[key]
                self.build[key] = bad; self.seal()
                with self.assertRaises(ValueError):
                    runner.verify_inputs(self.args)
                self.build[key] = original
        self.seal()
        self.assertEqual(runner.verify_inputs(self.args)["kind"], "native-combined")

    def test_missing_current_source_or_helper_binding_is_rejected(self):
        for group, key in (("sources", "shaders.h"), ("build_scripts", "native_support.py")):
            value = self.build[group].pop(key); self.seal()
            with self.assertRaisesRegex(ValueError, group):
                runner.verify_inputs(self.args)
            self.build[group][key] = value

    def test_incomplete_or_contradictory_combined_provenance_is_rejected(self):
        original = self.build["input_identities_before"]
        for value in ({"source": "synthetic-stable-record"}, {**original, "unexpected": original["tool:zig"]}):
            self.build["input_identities_before"] = self.build["input_identities_after"] = value
            self.seal()
            with self.assertRaisesRegex(ValueError, "provenance"):
                runner.verify_inputs(self.args)
        self.build["input_identities_before"] = self.build["input_identities_after"] = original

    def test_hybrid_fixture_is_not_an_ordinary_amd64_test_program(self):
        self.executable.write_bytes(fixtures.pe_bytes(0x8664, hybrid=True, dll=False))
        self.build["sha256"] = self.sha(self.executable); self.seal()
        with self.assertRaisesRegex(ValueError, "ordinary AMD64"):
            runner.verify_inputs(self.args)

    def test_full_inventory_detects_damage_unlisted_file_and_duplicate_prefix(self):
        extra = self.provider / "unlisted"
        extra.write_text("not declared")
        with self.assertRaisesRegex(ValueError, "unlisted"):
            runner.verify_inputs(self.args)
        extra.unlink()
        self.manifest["prefixComponents"].append(self.manifest["prefixComponents"][0]); self.seal()
        with self.assertRaisesRegex(ValueError, "duplicate"):
            runner.verify_inputs(self.args)
        self.manifest["prefixComponents"].pop(); self.seal()
        (self.provider / "fex/libarm64ecfex.dll").write_bytes(b"damaged")
        with self.assertRaisesRegex(ValueError, "identity differs"):
            runner.verify_inputs(self.args)

    def test_existing_linked_external_and_input_overlapping_outputs_fail(self):
        self.output.mkdir()
        link = self.root / "link"
        link.symlink_to(self.root, target_is_directory=True)
        for path in (self.output, link / "acceptance-linked", Path("/private/tmp/acceptance-external"), self.provider / "acceptance-overlap"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                runner.output_path(path, [self.provider])

    def test_environment_is_private_and_ignores_caller_variables(self):
        context = runner.verify_inputs(self.args)
        poison = {"HOME": "/unrelated", "DYLD_INSERT_LIBRARIES": "bad", "FEX_ROOTFS": "bad", "HTTP_PROXY": "bad", "STEAM_SECRET": "bad"}
        with patch.dict(os.environ, poison):
            env = runner.clean_environment(context, self.output)
        for key in poison:
            if key != "HOME": self.assertNotIn(key, env)
        self.assertEqual(env["HOME"], str(self.output / "home"))
        self.assertEqual(env["WINEPREFIX"], str(self.output / "prefix"))
        self.assertIn("mscoree,mshtml=", env["WINEDLLOVERRIDES"])
        self.assertIn("winhttp=", env["WINEDLLOVERRIDES"])
        self.assertNotIn("wininet", env["WINEDLLOVERRIDES"])

    def test_registry_requires_one_exact_default_value_and_regular_file(self):
        path = self.root / "system.reg"
        valid = '[Software\\\\Microsoft\\\\Wow64\\\\amd64] 123\n@="libarm64ecfex.dll"\n'
        path.write_text(valid); runner.verify_registry(path)
        for data in (valid + valid, valid.replace("libarm64ecfex.dll", "other.dll"), valid + '@="other.dll"\n'):
            path.write_text(data)
            with self.assertRaises(ValueError): runner.verify_registry(path)
        path.unlink(); os.mkfifo(path)
        with self.assertRaisesRegex(ValueError, "regular file"): runner.snapshot(path)

    def test_final_registry_or_copy_failure_cannot_keep_integrity_true(self):
        context = runner.verify_inputs(self.args)
        prefix = self.root / "prefix"
        prefix.mkdir()
        (prefix / "system.reg").write_text('[Software\\\\Microsoft\\\\Wow64\\\\amd64]\n@="libarm64ecfex.dll"\n')
        copied = {"fex": runner.snapshot(self.provider / "fex/libarm64ecfex.dll")}
        self.assertEqual(runner.final_integrity(context, self.args, prefix, copied), (True, None))
        (prefix / "system.reg").write_text("invalid registry")
        valid, error = runner.final_integrity(context, self.args, prefix, copied)
        self.assertFalse(valid); self.assertIn("translator", error)
        (prefix / "system.reg").write_text('[Software\\\\Microsoft\\\\Wow64\\\\amd64]\n@="libarm64ecfex.dll"\n')
        copied["fex"] = {**copied["fex"], "path": str(self.root / "missing-copy")}
        self.assertFalse(runner.final_integrity(context, self.args, prefix, copied)[0])

    def artifacts(self):
        return {role: {"path": str(self.root / role), "dev": 2, "ino": index + 10, "size": 64}
                for index, role in enumerate(("fixture", "fex", "ntdll", "d3d11", "dxgi", "winemetal", "winemetal_unix"))}

    def evidence(self, artifacts, *, cpu=False, cross=False):
        lines = ["GAMEBRIDGE_STAGE_PASS stage=" + stage for stage in sorted(runner.CPU_STAGES | (set() if cpu else {"d3d11_swapchain"}))]
        lines.append("GAMEBRIDGE_CPU_ONLY_DIAGNOSTIC_PASS cpu=1 graphics=SKIPPED overall=INCOMPLETE" if cpu else "GAMEBRIDGE_CROSS_PROCESS_RESULT api_checks=PASS foreign_hwnd=1 create_swapchain=1 clear_present=1 resize=1 release_destroy=1 child_cleanup=1 displayed_pixels=UNVERIFIED runtime_provider=UNVERIFIED" if cross else "GAMEBRIDGE_FIXTURE_PASS cpu_api=1 graphics_api=1 runtime_provider=UNVERIFIED")
        for pid in (101, 102):
            for role, value in artifacts.items():
                if role in runner.NATIVE_ROLES:
                    lines.append(f"dyld[{pid}]: <12345678-1234-1234-1234-123456789abc> {value['path']}")
                elif not cpu or role in ("fixture", "fex"):
                    lines.append(f"GAMEBRIDGE_IMAGE_LOADED pid={pid} dev={value['dev']} ino={value['ino']} size={value['size']} path_hex={value['path'].encode().hex()}")
        return "\n".join(lines)

    def evaluate(self, output, artifacts, **overrides):
        options = dict(kind="native-combined", cpu_only=False, exit_status=0, stopped=True, unchanged=True)
        options.update(overrides)
        return runner.evaluate(output, artifacts, **options)

    def test_complete_api_evidence_keeps_display_games_and_shipping_pending(self):
        artifacts = self.artifacts()
        result = self.evaluate(self.evidence(artifacts), artifacts)
        self.assertTrue(result["native_pipeline_api_verified"])
        self.assertFalse(result["overall_acceptance_passed"])
        self.assertFalse(result["displayed_pixels_verified"])
        self.assertFalse(result["shipping_eligible"])
        cross = self.evaluate(self.evidence(artifacts, cross=True), artifacts, kind="cross-process-graphics")
        self.assertTrue(cross["cross_process_graphics_api_verified"])

    def test_cpu_diagnosis_never_verifies_full_pipeline(self):
        artifacts = self.artifacts()
        result = self.evaluate(self.evidence(artifacts, cpu=True), artifacts, cpu_only=True)
        self.assertTrue(result["cpu_diagnostic_verified"])
        self.assertFalse(result["native_pipeline_api_verified"])
        self.assertFalse(result["overall_acceptance_passed"])

    def test_missing_child_conflicting_inode_wrong_dyld_and_malformed_evidence_fail(self):
        artifacts = self.artifacts(); valid = self.evidence(artifacts)
        cases = [valid.replace("ino=11 ", "ino=999 "), valid.replace("dyld[", "ignored["),
                 "\n".join(line for line in valid.splitlines() if "pid=102 " not in line and "dyld[102]" not in line),
                 valid.replace("> " + artifacts["ntdll"]["path"], "> /wrong" + artifacts["ntdll"]["path"]),
                 valid + "\nGAMEBRIDGE_IMAGE_LOADED pid=101 dev=2 ino=10 size=64 path_hex=abc",
                 valid + "\ndyld[101]: <12345678-1234-1234-1234-123456789abc> /old-lab/" + Path(artifacts["ntdll"]["path"]).name,
                 valid.replace("GAMEBRIDGE_STAGE_PASS stage=tls_worker", "GAMEBRIDGE_STAGE_FAIL stage=tls_worker")]
        for output in cases:
            with self.subTest(output=output[-60:]):
                self.assertFalse(self.evaluate(output, artifacts)["native_pipeline_api_verified"])
        for override in ({"unchanged": False}, {"stopped": False}, {"exit_status": 1}):
            self.assertFalse(self.evaluate(valid, artifacts, **override)["native_pipeline_api_verified"])

    def test_system_foreground_worker_and_child_are_stopped_and_reaped(self):
        pidfile = self.root / "worker-child"
        code = "import signal,subprocess,time,pathlib; signal.signal(signal.SIGTERM,signal.SIG_IGN); c=subprocess.Popen(['/bin/sleep','60']); pathlib.Path(" + repr(str(pidfile)) + ").write_text(str(c.pid)); time.sleep(60)"
        owner = runner.OwnedForeground(["/usr/bin/python3", "-c", code], environment={"PATH": "/usr/bin:/bin"}, cwd=self.root, log=self.root / "worker.log")
        owner.start()
        self.addCleanup(lambda: owner.close() if owner.process.poll() is None else None)
        deadline = time.monotonic() + 5
        while not pidfile.exists() and time.monotonic() < deadline: time.sleep(0.02)
        self.assertTrue(pidfile.exists())
        child = int(pidfile.read_text())
        self.assertIsNotNone(owner.close())
        self.assertIsNotNone(owner.process.poll())
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            try: os.kill(child, 0)
            except ProcessLookupError: break
            time.sleep(0.02)
        else: self.fail("Owned worker child remained after group cleanup")

    def test_spawn_interruption_does_not_orphan_system_worker(self):
        popen = subprocess.Popen; processes = []
        def interrupted_spawn(*args, **kwargs):
            process = popen(*args, **kwargs); processes.append(process)
            os.kill(os.getpid(), signal.SIGTERM)
            return process
        with patch.object(runner.subprocess, "Popen", side_effect=interrupted_spawn):
            with self.assertRaises(SystemExit) as failure:
                runner.OwnedForeground(["/bin/sleep", "60"], environment={}, cwd=self.root, log=self.root / "interrupt.log").start()
        self.assertEqual(failure.exception.code, 143)
        self.assertIsNotNone(processes[0].poll())

    def test_cleanup_spawn_preserves_ignored_interruption(self):
        popen = subprocess.Popen
        def interrupted_spawn(*args, **kwargs):
            process = popen(*args, **kwargs)
            os.kill(os.getpid(), signal.SIGTERM)
            return process
        with runner.signal_handlers(signal.SIG_IGN), patch.object(runner.subprocess, "Popen", side_effect=interrupted_spawn):
            owner = runner.OwnedForeground(["/bin/sleep", "60"], environment={}, cwd=self.root, log=self.root / "ignored-interrupt.log")
            owner.start()
        self.assertIsNone(owner.process.poll())
        owner.close()
        self.assertIsNotNone(owner.process.poll())

    def test_system_worker_timeout_and_log_overflow_preserve_bounded_logs(self):
        path = self.root / "timeout.log"
        with self.assertRaises(subprocess.TimeoutExpired):
            runner.run_capped(["/bin/sleep", "60"], environment={}, cwd=self.root, log=path, timeout=0.05)
        self.assertTrue(path.exists())
        capped = self.root / "overflow.log"
        with patch.object(runner, "MAX_LOG", 1024), self.assertRaisesRegex(RuntimeError, "log exceeded"):
            runner.run_capped(["/usr/bin/yes"], environment={}, cwd=self.root, log=capped, timeout=5)
        self.assertEqual(capped.stat().st_size, 1024)

    def test_log_cap_does_not_truncate_system_worker_prefix_data(self):
        payload, log = self.root / "large-data", self.root / "small.log"
        code = "import pathlib; p=pathlib.Path(" + repr(str(payload)) + "); p.write_bytes(b'x'*(33*1024*1024)); print('data write passed')"
        with patch.object(runner, "MAX_LOG", 1024):
            result = runner.run_capped(["/usr/bin/python3", "-c", code], environment={}, cwd=self.root, log=log, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(payload.stat().st_size, 33 * 1024 * 1024)
        self.assertTrue(log.read_text().strip().endswith("data write passed"))

    def test_log_writer_error_and_unconfirmed_eof_fail_closed(self):
        path = self.root / "write-error.log"
        original = Path.open
        class BrokenWriter:
            def __init__(self, file): self.file = file
            def write(self, data): raise OSError("simulated log write error")
            def close(self): self.file.close()
        def opened(selected, *args, **kwargs):
            file = original(selected, *args, **kwargs)
            return BrokenWriter(file) if selected == path else file
        with patch.object(Path, "open", opened), self.assertRaisesRegex(RuntimeError, "log.*simulated log write error"):
            runner.run_capped(["/usr/bin/python3", "-c", "print('worker output')"], environment={}, cwd=self.root, log=path, timeout=5)
        unclosed = runner.CappedLog(self.root / "unclosed.log")
        duplicate_writer = os.dup(unclosed.write_fd)
        try:
            with self.assertRaisesRegex(RuntimeError, "EOF/completion unconfirmed"):
                unclosed.finish()
            self.assertTrue(unclosed.done.is_set())
        finally:
            os.close(duplicate_writer)

    def test_repeated_interrupt_during_post_kill_drain_cannot_skip_reaping(self):
        owner = runner.OwnedForeground(["/bin/sleep", "60"], environment={}, cwd=self.root, log=self.root / "repeated-interrupt.log")
        owner.start()
        finish = owner.log.finish
        def interrupted_drain():
            os.kill(os.getpid(), signal.SIGTERM)
            os.kill(os.getpid(), signal.SIGINT)
            finish()
        def interrupted(signum, frame): raise SystemExit(128 + signum)
        with runner.signal_handlers(interrupted), patch.object(owner.log, "finish", side_effect=interrupted_drain):
            owner.close()
        self.assertIsNotNone(owner.process.poll())
        self.assertTrue(owner.log.done.is_set() and owner.log.eof)
        self.assertFalse(owner.log.thread.is_alive())


if __name__ == "__main__":
    unittest.main()
