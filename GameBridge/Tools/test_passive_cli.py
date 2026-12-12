"""Integration checks of the built diagnostic, synthetic data and forced safe mode only."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


@unittest.skipUnless(os.environ.get("GAMEBRIDGE_CHECK_BINARY"), "Set GAMEBRIDGE_CHECK_BINARY to a newly built diagnostic")
class PassiveCLITests(unittest.TestCase):
    @staticmethod
    def synthetic_pe_header():
        header = bytearray(512)
        header[:2] = b"MZ"
        header[60] = 64
        header[64:68] = b"PE\0\0"
        return header

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="gamebridge-cli-fixture-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.data = self.root / "uncreated data"
        self.binary = Path(os.environ["GAMEBRIDGE_CHECK_BINARY"])
        self.environment = dict(os.environ, GAMEBRIDGE_SAFE_MODE="1")

    def invoke(self, *arguments):
        return subprocess.run([str(self.binary), *map(str, arguments)], env=self.environment,
                              capture_output=True, text=True, timeout=10)

    def snapshot(self):
        return {str(path.relative_to(self.root)): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in self.root.rglob("*") if path.is_file()}

    def test_catalog_has_unique_entries_and_records_only_documented_gameplay(self):
        result = self.invoke("catalog")
        self.assertEqual(result.returncode, 0, result.stderr)
        entries = json.loads(result.stdout)
        self.assertEqual(len(entries), 25)
        self.assertEqual(len({entry["steamID"] for entry in entries}), 25)
        self.assertEqual({entry["steamID"] for entry in entries if entry["compatibility"] == "verified"},
                         {"730", "2694490"})
        self.assertEqual(sum(entry["compatibility"] == "untested" for entry in entries), 23)
        self.assertEqual({entry["steamID"] for entry in entries if entry["nativeMacAvailable"]},
                         {"2694490", "1086940", "1091500", "892970", "413150"})
        self.assertFalse(self.data.exists())

    def test_status_and_plan_do_not_create_data_or_execute_a_runtime(self):
        status = self.invoke("status", self.data)
        self.assertEqual(status.returncode, 0, status.stderr)
        report = json.loads(status.stdout)
        self.assertTrue(report["passive"])
        self.assertFalse(report["gameplayVerified"])
        plan = self.invoke("plan", "730", self.data, "--execute")
        self.assertEqual(plan.returncode, 0, plan.stderr)
        report = json.loads(plan.stdout)
        self.assertFalse(report["executed"])
        self.assertEqual(report["arguments"][1:], ["-silent", "-nochatui", "-nofriendsui", "-nobigpicture", "-skipstreamingdrivers",
                                                   "-applaunch", "730", "+fps_max", "120"])
        self.assertTrue(report["launchBlockers"])
        self.assertFalse(self.data.exists())

    def test_report_excludes_local_details_and_rejects_execution(self):
        summary = self.invoke("plan", "730", self.data, "--report")
        self.assertEqual(summary.returncode, 0, summary.stderr)
        report = json.loads(summary.stdout)
        self.assertEqual(report["gameKey"], "steam-730")
        self.assertFalse(report["gameplayVerified"])
        self.assertNotIn("arguments", report)
        self.assertNotIn(str(self.root), summary.stdout)
        self.assertNotEqual(self.invoke("plan", "730", self.data, "--report", "--execute").returncode, 0)
        self.assertFalse(self.data.exists())

    def test_forced_safe_mode_rejects_all_active_commands_before_mutation(self):
        for command in ("install-runtime", "prepare", "install-steam", "install-steam-silent", "open-steam", "play-cs2"):
            with self.subTest(command=command):
                result = self.invoke(command, self.data, "--execute")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Safe mode", result.stderr)
                self.assertFalse(self.data.exists())

    def test_experimental_installer_is_explicit_and_safe_mode_wins(self):
        for flags in ([], ["--execute"], ["--execute", "--allow-experimental"]):
            result = self.invoke("install-engine", "native-wine-fex-mullion", self.data, *flags)
            self.assertNotEqual(result.returncode, 0)
            if "--allow-experimental" in flags:
                self.assertIn("Safe mode", result.stderr)
            self.assertFalse(self.data.exists())

    def test_engine_check_cannot_run_in_safe_mode(self):
        result = self.invoke("check-engine", self.data, "--provider-root", self.root,
                             "--execute", "--allow-experimental")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Safe mode", result.stderr)
        self.assertFalse(self.data.exists())

    def fixture_provider(self, with_translator=False):
        provider = self.root / "fixture provider"
        components = []
        for name in ("wine", "wineserver"):
            file = provider / "bin" / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(b"#!/usr/bin/false\n")
            file.chmod(0o755)
            components.append({"path": "bin/" + name, "sha256": hashlib.sha256(file.read_bytes()).hexdigest(), "executable": True})
        manifest = {"schemaVersion": 1, "id": "passive-fixture", "name": "Synthetic provider",
                    "version": "1", "architecture": "universal", "minOS": "14.0", "rosettaRequired": False,
                    "wineRelativePath": "bin/wine", "wineserverRelativePath": "bin/wineserver",
                    "components": components, "experimental": False, "graphicsCapabilities": ["dxmt-d3d11-metal"]}
        if with_translator:
            source = provider / "translator/libarm64ecfex.dll"
            source.parent.mkdir()
            source.write_bytes(b"synthetic translator bytes; never executed")
            components.append({"path": "translator/libarm64ecfex.dll", "sha256": hashlib.sha256(source.read_bytes()).hexdigest(), "executable": False})
            manifest["prefixComponents"] = [{"sourcePath": "translator/libarm64ecfex.dll", "targetPath": "drive_c/windows/system32/libarm64ecfex.dll"}]
            manifest["registryEntries"] = [{"key": r"HKLM\Software\Microsoft\Wow64\amd64", "type": "REG_SZ", "value": "libarm64ecfex.dll"}]
        (provider / "provider.json").write_text(json.dumps(manifest))
        return provider, manifest

    def test_standalone_run_is_blocked_before_prefix_or_receipt_creation(self):
        provider, _ = self.fixture_provider()
        before = self.snapshot()
        result = self.invoke("run-exe", self.root / "missing.exe", self.data, "--provider-root", provider, "--execute")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Safe mode", result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.data.exists())

    def test_ready_provider_information_is_not_a_launch_blocker(self):
        provider, _ = self.fixture_provider()
        before = self.snapshot()
        result = self.invoke("plan", "730", self.data, "--provider-root", provider)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report["providerState"], "ready")
        self.assertTrue(any("File integrity" in issue for issue in report["issues"]))
        self.assertFalse(any("File integrity" in issue for issue in report["launchBlockers"]))
        self.assertEqual(len(report["launchBlockers"]), 2)  # Missing prefix receipt and Steam only.
        self.assertFalse(report["executed"])
        self.assertFalse(self.data.exists())
        self.assertEqual(self.snapshot(), before)

    def test_plan_verifies_prefix_translator_files_and_registry_without_mutation(self):
        provider, manifest = self.fixture_provider(with_translator=True)
        prefix = self.data / "prefixes/passive-fixture"
        translator = prefix / "drive_c/windows/system32/libarm64ecfex.dll"
        translator.parent.mkdir(parents=True)
        original = (provider / "translator/libarm64ecfex.dll").read_bytes()
        translator.write_bytes(original)
        steam = prefix / "drive_c/Program Files (x86)/Steam/steam.exe"
        steam.parent.mkdir(parents=True)
        steam.write_bytes(self.synthetic_pe_header())
        (prefix / ".gamebridge-ready").write_text(json.dumps({"schemaVersion": 1, "providerID": manifest["id"], "providerVersion": manifest["version"], "createdAt": 0}))
        registry = prefix / "system.reg"
        valid_registry = '[Software\\\\Microsoft\\\\Wow64\\\\amd64]\n@="libarm64ecfex.dll"\n'
        registry.write_text(valid_registry)
        for scenario in ("valid", "missing DLL", "changed DLL", "FIFO DLL", "symlink DLL", "missing registry", "wrong registry"):
            with self.subTest(scenario=scenario):
                if translator.exists() or translator.is_symlink(): translator.unlink()
                translator.write_bytes(original)
                registry.write_text(valid_registry)
                if scenario == "missing DLL": translator.unlink()
                elif scenario == "changed DLL": translator.write_bytes(b"damaged translator")
                elif scenario == "FIFO DLL":
                    translator.unlink()
                    os.mkfifo(translator)
                elif scenario == "symlink DLL":
                    translator.unlink()
                    translator.symlink_to(provider / "translator/libarm64ecfex.dll")
                elif scenario == "missing registry": registry.write_text("synthetic unrelated section\n")
                elif scenario == "wrong registry": registry.write_text(valid_registry.replace("libarm64ecfex.dll", "other.dll"))
                before = self.snapshot()
                result = self.invoke("plan", "730", self.data, "--provider-root", provider)
                self.assertEqual(result.returncode, 0, result.stderr)
                report = json.loads(result.stdout)
                self.assertEqual(report["providerState"], "ready")
                self.assertTrue(report["prefixMarkerPresent"])
                self.assertTrue(report["steamExecutablePresent"])
                self.assertFalse(report["executed"])
                if scenario == "valid": self.assertEqual(report["launchBlockers"], [])
                else: self.assertTrue(any("prefix translator" in issue for issue in report["launchBlockers"]))
                self.assertEqual(self.snapshot(), before)

    def test_experimental_plan_requires_opt_in_and_both_registry_bindings(self):
        provider, manifest = self.fixture_provider(with_translator=True)
        manifest["experimental"] = True
        source = provider / "translator/libwow64fex.dll"
        source.write_bytes(b"synthetic WoW64 translator")
        manifest["components"].append({"path": "translator/libwow64fex.dll",
                                       "sha256": hashlib.sha256(source.read_bytes()).hexdigest()})
        manifest["prefixComponents"].append({"sourcePath": "translator/libwow64fex.dll",
                                             "targetPath": "drive_c/windows/system32/libwow64fex.dll"})
        manifest["registryEntries"].append({"key": r"HKLM\Software\Microsoft\Wow64\x86",
                                            "type": "REG_SZ", "value": "libwow64fex.dll"})
        (provider / "provider.json").write_text(json.dumps(manifest))
        prefix = self.data / "prefixes/passive-fixture"
        for entry in manifest["prefixComponents"]:
            target = prefix / entry["targetPath"]
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes((provider / entry["sourcePath"]).read_bytes())
        steam = prefix / "drive_c/Program Files (x86)/Steam/steam.exe"
        steam.parent.mkdir(parents=True)
        steam.write_bytes(self.synthetic_pe_header())
        (prefix / ".gamebridge-ready").write_text(json.dumps({
            "schemaVersion": 1, "providerID": manifest["id"], "providerVersion": manifest["version"], "createdAt": 0}))
        registry = prefix / "system.reg"
        amd64 = '[Software\\\\Microsoft\\\\Wow64\\\\amd64]\n@="libarm64ecfex.dll"\n'
        x86 = '[Software\\\\Microsoft\\\\Wow64\\\\x86]\n@="libwow64fex.dll"\n'
        registry.write_text(amd64 + x86)

        def blockers(*flags):
            result = self.invoke("plan", "730", self.data, "--provider-root", provider, *flags)
            self.assertEqual(result.returncode, 0, result.stderr)
            plan = json.loads(result.stdout)
            self.assertFalse(plan["executed"])
            return plan["launchBlockers"]

        self.assertTrue(any("--allow-experimental" in issue for issue in blockers()))
        self.assertEqual(blockers("--allow-experimental"), [])
        registry.write_text(amd64)
        self.assertTrue(any("libwow64fex.dll" in issue for issue in blockers("--allow-experimental")))

    def test_corrupt_library_and_invalid_arguments_preserve_files(self):
        self.data.mkdir()
        (self.data / "library.json").write_bytes(b"unreadable user fixture")
        before = self.snapshot()
        result = self.invoke("library", self.data)
        self.assertNotEqual(result.returncode, 0)
        for arguments in (("--execute",), ("--prefix",), ("--prefix", self.root), ("plan", "$(literal)", self.data)):
            with self.subTest(arguments=arguments):
                result = self.invoke(*arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Fatal error", result.stderr)
        self.assertEqual(self.snapshot(), before)


if __name__ == "__main__":
    unittest.main()
