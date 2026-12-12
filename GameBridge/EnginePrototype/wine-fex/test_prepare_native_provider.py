"""Synthetic offline provider checks, authored for a later authorized test run.

These tests use only temporary fixture files. They never start Wine, an engine,
Steam, a game, or a compiler. Explicit preparation tests stage synthetic files
only; this module must not be executed during source-only development.
"""

import sys

sys.dont_write_bytecode = True

import argparse
from contextlib import ExitStack, contextmanager, redirect_stderr, redirect_stdout
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch


SCRIPT_DIR = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location(
    "prepare_native_provider", SCRIPT_DIR / "prepare-native-provider.py")
provider = importlib.util.module_from_spec(SPEC)
with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
    SPEC.loader.exec_module(provider)


ARM64 = 0x0100000C
X86_64 = 0x01000007
MH_EXECUTE = 2
MH_DYLIB = 6
PE_ARM64 = 0xAA64
PE_ARM64EC = 0xA641
PE_AMD64 = 0x8664
LC_LOAD_DYLIB = 0x0C
LC_RPATH = 0x8000001C
LC_BUILD_VERSION = 0x32
LC_VERSION_MIN_MACOSX = 0x24
PE_RDATA_OFFSET = 0x400
PE_CONFIG_OFFSET = 0x500
PE_CODEMAP_OFFSET = 0x480


def version_value(version):
    return version[0] << 16 | version[1] << 8 | version[2]


def deployment_bytes(*, minimum=(14, 0, 0), sdk=(27, 0, 0), platform=1, command=LC_BUILD_VERSION):
    if command == LC_BUILD_VERSION:
        return struct.pack("<6I", command, 24, platform, version_value(minimum), version_value(sdk), 0)
    return struct.pack("<4I", command, 16, version_value(minimum), version_value(sdk))


def command_bytes(command, text, *, dylib=False):
    encoded = text.encode("utf-8") + b"\0"
    header_size = 24 if dylib else 12
    size = (header_size + len(encoded) + 7) & ~7
    header = (struct.pack("<IIIIII", command, size, header_size, 0, 0, 0)
              if dylib else struct.pack("<III", command, size, header_size))
    return header + encoded + b"\0" * (size - header_size - len(encoded))


def macho_bytes(*, cpu=ARM64, file_type=MH_DYLIB, dependencies=(), rpaths=(),
                minimum=(14, 0, 0), sdk=(27, 0, 0), platform=1,
                deployment=LC_BUILD_VERSION, extra_commands=()):
    commands = [command_bytes(LC_LOAD_DYLIB, text, dylib=True) for text in dependencies]
    commands.extend(command_bytes(LC_RPATH, text) for text in rpaths)
    if deployment is not None:
        commands.append(deployment_bytes(minimum=minimum, sdk=sdk, platform=platform, command=deployment))
    commands.extend(extra_commands)
    payload = b"".join(commands)
    return struct.pack("<IiiIIIII", 0xFEEDFACF, cpu, 0, file_type,
                       len(commands), len(payload), 0, 0) + payload


def fat_macho_bytes(*images):
    offset = (8 + 20 * len(images) + 7) & ~7
    records = []
    payload = bytearray(b"\0" * offset)
    for image in images:
        cpu, subtype = struct.unpack_from("<ii", image, 4)
        records.append(struct.pack(">iiIII", cpu, subtype, offset, len(image), 3))
        payload.extend(image)
        padding = (-len(payload)) & 7
        payload.extend(b"\0" * padding)
        offset = len(payload)
    header = struct.pack(">II", 0xCAFEBABE, len(images)) + b"".join(records)
    payload[:len(header)] = header
    return bytes(payload)


def pe_bytes(machine=PE_ARM64, *, hybrid=None, metadata_version=1,
             code_ranges=((0x1001, 0x10), (0x1022, 0x10)), dll=True, resource_only=False):
    if hybrid is None:
        hybrid = machine in (PE_ARM64EC, 0xA64E)
    dos = bytearray(128)
    dos[:2] = b"MZ"
    struct.pack_into("<I", dos, 0x3C, len(dos))
    optional = bytearray(0xF0)
    struct.pack_into("<H", optional, 0, 0x10B if machine == 0x14C else 0x20B)
    struct.pack_into("<I", optional, 16, 0 if resource_only else 0x1000)
    if machine == 0x14C:
        struct.pack_into("<I", optional, 28, 0x400000)
    else:
        struct.pack_into("<Q", optional, 24, 0x180000000)
    struct.pack_into("<II", optional, 32, 0x1000, 0x200)
    struct.pack_into("<II", optional, 56, 0x3000, 0x200)
    struct.pack_into("<I", optional, 92 if machine == 0x14C else 108, 16)
    if hybrid:
        struct.pack_into("<II", optional, 112 + 10 * 8, 0x2100, 0xD0)
    coff = struct.pack("<HHIIIHH", machine, 2, 0, 0, 0, len(optional), 0x2022 if dll else 0x22)
    sections = b"".join([
        struct.pack("<8sIIIIIIHHI", b".text\0\0\0", 0x40, 0x1000, 0x200, 0x200, 0, 0, 0, 0,
                    0x40000040 if resource_only else 0x60000020),
        struct.pack("<8sIIIIIIHHI", b".rdata\0\0", 0x200, 0x2000, 0x200, 0x400, 0, 0, 0, 0, 0x40000040),
    ])
    result = bytearray(0x600)
    header = bytes(dos) + b"PE\0\0" + coff + bytes(optional) + sections
    result[:len(header)] = header
    result[0x200:0x240] = struct.pack("<I", 0xD65F03C0) * 16
    if hybrid:
        metadata = [metadata_version, 0x2080, len(code_ranges)] + [0] * 20
        struct.pack_into("<23I", result, PE_RDATA_OFFSET, *metadata)
        for index, entry in enumerate(code_ranges):
            struct.pack_into("<II", result, PE_CODEMAP_OFFSET + index * 8, *entry)
        struct.pack_into("<I", result, PE_CONFIG_OFFSET, 0xD0)
        struct.pack_into("<Q", result, PE_CONFIG_OFFSET + 0xC8, 0x180002000)
    return bytes(result)


def write_fixture(path, data, *, executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    if executable:
        path.chmod(0o755)
    return path


def tree_snapshot(root):
    return {str(path.relative_to(root)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in root.rglob("*") if path.is_file()}


class NativeProviderTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="native-provider-test-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        workspace_patch = patch.object(provider, "WORKSPACE", self.root / "synthetic workspace")
        workspace_patch.start()
        self.addCleanup(workspace_patch.stop)
        self.wine = self.root / "synthetic wine"
        self.dxmt = self.root / "synthetic dxmt"
        self.host = self.root / "synthetic host"
        self.loader = self.root / "synthetic loader/wine-16k-standard"
        self.fex = self.root / "synthetic bridge/libarm64ecfex.dll"
        self.output = self.root / "prepared provider"
        for name in ("wine", "wineserver"):
            write_fixture(self.wine / "bin" / name, macho_bytes(file_type=MH_EXECUTE), executable=True)
        for name in ("ntdll.so", "win32u.so", "winemac.so"):
            write_fixture(self.wine / "lib/wine/aarch64-unix" / name, macho_bytes())
        for name in ("ntdll.dll", "kernel32.dll", "win32u.dll"):
            write_fixture(self.wine / "lib/wine/aarch64-windows" / name, pe_bytes())
        write_fixture(self.wine / "lib/wine/aarch64-windows/winemac.drv", pe_bytes())
        write_fixture(self.wine / "share/wine/wine.inf", b"synthetic Wine configuration\n")
        write_fixture(self.loader, macho_bytes(file_type=MH_EXECUTE), executable=True)
        write_fixture(self.fex, pe_bytes(PE_ARM64EC))
        write_fixture(self.dxmt / "aarch64-unix/winemetal.so", macho_bytes())
        for name in ("d3d11.dll", "dxgi.dll", "d3d10core.dll", "winemetal.dll"):
            write_fixture(self.dxmt / "aarch64-windows" / name, pe_bytes(PE_ARM64EC))
        for name in ("libgnutls.30.dylib", "libfreetype.6.dylib", "libgmp.10.dylib",
                     "libnettle.8.dylib", "libhogweed.7.dylib"):
            write_fixture(self.host / "lib" / name, macho_bytes())
        self.args = argparse.Namespace(
            wine_stage=self.wine, portable_loader=self.loader, fex_dll=self.fex,
            dxmt_stage=self.dxmt, host_stage=self.host, output=self.output,
            version="experimental-source", prepare=False, dry_run=False,
            archive=False, shipping=False, export=False)

    def cli_arguments(self):
        return ["--wine-stage", str(self.wine), "--portable-loader", str(self.loader),
                "--fex-dll", str(self.fex), "--dxmt-stage", str(self.dxmt),
                "--host-stage", str(self.host), "--output", str(self.output),
                "--version", self.args.version]

    @contextmanager
    def forbid_processes(self):
        with ExitStack() as stack:
            calls = [stack.enter_context(patch.object(
                subprocess, name, side_effect=AssertionError(f"Forbidden process call: {name}")))
                for name in ("Popen", "run", "call", "check_call", "check_output")]
            yield
            for call in calls:
                call.assert_not_called()

    @contextmanager
    def forbid_preparation(self):
        with ExitStack() as stack:
            preparation = stack.enter_context(patch.object(
                provider, "prepare_package", side_effect=AssertionError("Passive plan prepared files")))
            mutations = [stack.enter_context(patch.object(
                Path, name, side_effect=AssertionError(f"Passive plan called Path.{name}")))
                for name in ("mkdir", "write_bytes", "write_text", "symlink_to", "unlink", "rename", "replace")]
            copies = [stack.enter_context(patch.object(
                shutil, name, side_effect=AssertionError(f"Passive plan called shutil.{name}")))
                for name in ("copyfile", "copy2", "copytree")]
            with self.forbid_processes():
                yield
            preparation.assert_not_called()
            for call in [*mutations, *copies]:
                call.assert_not_called()

    def invoke_main(self, extra=()):
        output, errors = io.StringIO(), io.StringIO()
        with redirect_stdout(output), redirect_stderr(errors):
            try:
                status = provider.main([*self.cli_arguments(), *extra])
            except SystemExit as error:
                status = error.code
        return status, output.getvalue(), errors.getvalue()

    def assert_inputs_rejected(self):
        before = tree_snapshot(self.root)
        with self.forbid_processes(), self.assertRaises((ValueError, OSError)):
            provider.inspect_inputs(self.args)
        self.assertEqual(tree_snapshot(self.root), before)
        self.assertFalse(self.args.output.exists())

    def add_kosmickrisp(self, loader="libvulkan.1.dylib", library_path="../../../lib/libvulkan_kosmickrisp.dylib"):
        write_fixture(self.host / "lib" / loader, macho_bytes())
        write_fixture(self.host / "lib/libvulkan_kosmickrisp.dylib", macho_bytes())
        write_fixture(self.wine / "lib/wine/aarch64-unix/winevulkan.so", macho_bytes())
        return write_fixture(self.host / "share/vulkan/icd.d/libkosmickrisp_icd.json",
                             json.dumps({"file_format_version": "1.0.0",
                                         "ICD": {"api_version": "1.4.0", "library_path": library_path}}).encode())

    def test_dxvk_system_dxgi_keeps_dxmt_builtin_and_requires_matching_legacy_pair(self):
        self.add_kosmickrisp()
        self.args.vkd3d_stage = self.root / "synthetic vkd3d"
        folder = self.args.vkd3d_stage / "aarch64-windows"
        for name in (*provider.VKD3D_STAGE_DLLS, "libxess.dll", "d3d8.dll"):
            write_fixture(folder / name, pe_bytes(PE_ARM64EC))
        with self.assertRaisesRegex(ValueError, "matching D3D9"):
            provider.inspect_inputs(self.args)
        write_fixture(folder / "d3d9.dll", pe_bytes(PE_ARM64EC))
        plan = provider.inspect_inputs(self.args)
        manifest = plan["manifest"]
        targets = {item["targetPath"]: item["sourcePath"] for item in manifest["prefixComponents"]}
        self.assertEqual(len(targets), len(manifest["prefixComponents"]))
        for name in ("dxgi.dll", "libxess.dll", "d3d8.dll", "d3d9.dll"):
            self.assertEqual(targets["drive_c/windows/system32/" + name], "vkd3d/aarch64-windows/" + name)
        self.assertIn("dxmt/aarch64-windows/dxgi.dll", plan["files"])
        self.assertIn("*dxgi=b,n", manifest["environment"]["WINEDLLOVERRIDES"])
        self.assertIn("vkd3d-d3d12-metal", manifest["graphicsCapabilities"])
        self.assertIn("dxvk-d3d9-metal", manifest["graphicsCapabilities"])
        self.assertNotIn("dxvk-d3d9-metal-x86", manifest["graphicsCapabilities"])

    def test_x86_dxmt_needs_matching_modules_and_wow64(self):
        folder = self.dxmt / "i386-windows"
        write_fixture(folder / "dxgi.dll", pe_bytes(0x14C))
        with self.assertRaisesRegex(ValueError, "WoW64 translator"):
            provider.inspect_inputs(self.args)
        self.args.wow64_fex_dll = write_fixture(self.root / "libwow64fex.dll", pe_bytes(PE_ARM64))
        for name in ("kernel32.dll", "kernelbase.dll", "user32.dll", "ntdll.dll", "dxgi.dll"):
            write_fixture(self.wine / "lib/wine/i386-windows" / name, pe_bytes(0x14C))
        with self.assertRaisesRegex(ValueError, "32-bit DXMT stage is missing"):
            provider.inspect_inputs(self.args)
        for name in provider.DXMT_DLLS:
            write_fixture(folder / name, pe_bytes(0x14C))
        plan = provider.inspect_inputs(self.args)
        self.assertNotIn("wine/lib/wine/i386-windows/dxgi.dll", plan["files"])
        self.assertIn("dxmt-d3d11-metal-x86", plan["manifest"]["graphicsCapabilities"])
        for name in provider.DXMT_DLLS:
            self.assertIn({"sourcePath": "dxmt/i386-windows/" + name,
                           "targetPath": "drive_c/windows/syswow64/" + name}, plan["manifest"]["prefixComponents"])
        write_fixture(folder / "d3d11.dll", pe_bytes(PE_ARM64EC))
        with self.assertRaisesRegex(ValueError, "incompatible or ambiguous architecture"):
            provider.inspect_inputs(self.args)

    def test_packages_optional_arm64_vulkan_and_icd(self):
        icd = self.add_kosmickrisp(loader="libvulkan.dylib")
        alias = self.host / "lib/libvulkan.1.dylib"
        alias.symlink_to("libvulkan.dylib")
        plan = provider.inspect_inputs(self.args)
        manifest = plan["manifest"]
        self.assertIn("vulkan-metal", manifest["graphicsCapabilities"])
        self.assertGreaterEqual(int(manifest["minOS"].split(".")[0]), 26)
        self.assertEqual(manifest["relativeEnvironment"]["VK_DRIVER_FILES"], [provider.KOSMICKRISP_ICD])
        self.assertEqual(manifest["environment"]["WINE_VULKAN_MAX_TIMESTAMP_QUERIES"], "4096")
        provider.prepare_package(plan)
        self.assertEqual((self.output / provider.KOSMICKRISP_ICD).read_bytes(), icd.read_bytes())
        for name in ("libvulkan.1.dylib", "libvulkan.dylib", "libvulkan_kosmickrisp.dylib"):
            packaged = self.output / "host/lib" / name
            self.assertTrue(packaged.is_file())
            self.assertFalse(packaged.is_symlink())

    def test_vulkan_declaration_requires_loader_and_winevulkan(self):
        self.add_kosmickrisp()
        for missing in (self.wine / "lib/wine/aarch64-unix/winevulkan.so", self.host / "lib/libvulkan.1.dylib"):
            with self.subTest(missing=missing.name):
                data = missing.read_bytes()
                missing.unlink()
                manifest = provider.inspect_inputs(self.args)["manifest"]
                self.assertNotIn("vulkan-metal", manifest["graphicsCapabilities"])
                self.assertNotIn("VK_DRIVER_FILES", manifest["relativeEnvironment"])
                self.assertNotIn("WINE_VULKAN_MAX_TIMESTAMP_QUERIES", manifest["environment"])
                missing.write_bytes(data)

    def test_rejects_unsafe_or_ambiguous_kosmickrisp_icd(self):
        for library_path in ("/opt/vulkan/libvulkan_kosmickrisp.dylib", "libvulkan_kosmickrisp.dylib",
                             "../../../../lib/libvulkan_kosmickrisp.dylib", "@rpath/libvulkan_kosmickrisp.dylib"):
            with self.subTest(library_path=library_path):
                icd = self.add_kosmickrisp(library_path=library_path)
                self.assert_inputs_rejected()
        icd.write_text('{"ICD":{"library_path":"/tmp/unbundled.dylib",'
                       '"library_path":"../../../lib/libvulkan_kosmickrisp.dylib"}}')
        self.assert_inputs_rejected()

    def test_rejects_non_arm64_kosmickrisp_library(self):
        self.add_kosmickrisp()
        (self.host / "lib/libvulkan_kosmickrisp.dylib").write_bytes(macho_bytes(cpu=X86_64))
        self.assert_inputs_rejected()

    def test_macho_parser_records_native_dependencies_and_rpaths(self):
        image = write_fixture(self.root / "parser.dylib", macho_bytes(
            dependencies=("/usr/lib/libSystem.B.dylib", "@rpath/libexample.dylib"),
            rpaths=("@loader_path",)))
        parsed = provider.parse_macho(image)
        self.assertEqual(len(parsed["slices"]), 1)
        section = parsed["slices"][0]
        self.assertEqual(section["cpu_type"], ARM64)
        self.assertEqual(section["file_type"], MH_DYLIB)
        self.assertEqual(section["dependencies"], ["/usr/lib/libSystem.B.dylib", "@rpath/libexample.dylib"])
        self.assertEqual(section["rpaths"], ["@loader_path"])
        self.assertIsNone(section["install_id"])

    def test_macho_parser_distinguishes_unknown_and_malformed_files(self):
        unknown = write_fixture(self.root / "unknown.bin", b"synthetic non-Mach-O file")
        truncated = write_fixture(self.root / "truncated.dylib", struct.pack("<I", 0xFEEDFACF))
        malformed = write_fixture(self.root / "malformed.dylib",
            struct.pack("<IiiIIIII", 0xFEEDFACF, ARM64, 0, MH_DYLIB, 1, 8, 0, 0)
            + struct.pack("<II", LC_LOAD_DYLIB, 0))
        self.assertIsNone(provider.parse_macho(unknown))
        for image in (truncated, malformed):
            with self.subTest(image=image.name), self.assertRaises(ValueError):
                provider.parse_macho(image)

    def test_macho_parser_exposes_fat_slices_for_admissibility_checks(self):
        image = write_fixture(self.root / "fat.dylib", fat_macho_bytes(
            macho_bytes(), macho_bytes(cpu=X86_64)))
        self.assertEqual([section["cpu_type"] for section in provider.parse_macho(image)["slices"]],
                         [ARM64, X86_64])

    def test_default_and_explicit_dry_run_leave_inputs_and_output_untouched(self):
        before = tree_snapshot(self.root)
        for extra in ((), ("--dry-run",)):
            with self.subTest(extra=extra), self.forbid_preparation():
                status, printed, errors = self.invoke_main(extra)
            self.assertEqual(status, 0)
            self.assertEqual(errors, "")
            self.assertIsInstance(json.loads(printed), dict)
            self.assertEqual(tree_snapshot(self.root), before)
            self.assertFalse(self.output.exists())

    def test_no_input_default_reports_unavailable_without_writes_or_processes(self):
        output = io.StringIO()
        before = tree_snapshot(self.root)
        with self.forbid_preparation(), redirect_stdout(output):
            status = provider.main([])
        plan = json.loads(output.getvalue())
        self.assertEqual(status, 0)
        self.assertFalse(plan["package_available"])
        self.assertFalse(plan["prepared"])
        self.assertFalse(plan["can_launch"])
        self.assertFalse(plan["runtime_launched"])
        self.assertEqual(tree_snapshot(self.root), before)

    def test_passive_inspection_records_hashes_in_experimental_manifest(self):
        before = tree_snapshot(self.root)
        with self.forbid_preparation():
            plan = provider.inspect_inputs(self.args)
        self.assertEqual(plan["output"], self.output)
        self.assertTrue(plan["manifest"]["experimental"])
        self.assertIn(self.loader, plan["files"].values())
        self.assertIn(self.fex, plan["files"].values())
        for component in plan["manifest"]["components"]:
            source = plan["files"][component["path"]]
            data = source.read_bytes()
            self.assertEqual(component["bytes"], len(data))
            self.assertEqual(component["sha256"], hashlib.sha256(data).hexdigest())
            self.assertIsInstance(component["executable"], bool)
        self.assertEqual(tree_snapshot(self.root), before)
        self.assertFalse(self.output.exists())

    def test_wine_graphics_builtins_cannot_shadow_dxmt(self):
        stock = self.wine / "lib/wine/aarch64-windows/d3d11.dll"
        stock.write_bytes(b"stock Wine D3D11")
        with self.forbid_preparation():
            plan = provider.inspect_inputs(self.args)
        relative = "wine/lib/wine/aarch64-windows/d3d11.dll"
        self.assertNotIn(relative, plan["files"])
        self.assertIn("dxmt/aarch64-windows/d3d11.dll", plan["files"])
        self.assertEqual(plan["receipt"]["omitted_wine_graphics_builtins"], [relative])
        self.assertEqual(stock.read_bytes(), b"stock Wine D3D11")

    def test_tools_wrapper_shortcuts_are_omitted_while_portable_loader_and_other_aliases_are_materialized(self):
        original = self.wine / "bin/wine"
        original.write_bytes(macho_bytes(file_type=MH_EXECUTE) + b"original tools wrapper with compiled private paths")
        shortcuts = ("msidb", "msiexec", "notepad", "regedit", "regsvr32", "wineboot", "winecfg",
                     "wineconsole", "winedbg", "winefile", "winemine", "winepath")
        for name in shortcuts:
            (self.wine / "bin" / name).symlink_to("wine")
        (self.wine / "bin/server-alias").symlink_to("wineserver")
        (self.wine / "share/wine/wine-alias.inf").symlink_to("wine.inf")
        before = tree_snapshot(self.root)
        with self.forbid_preparation():
            plan = provider.inspect_inputs(self.args)
        self.assertEqual(plan["files"]["wine/bin/wine"], self.loader)
        self.assertEqual(plan["receipt"]["omitted_wine_bin_shortcuts"], sorted("wine/bin/" + name for name in shortcuts))
        self.assertTrue(all("wine/bin/" + name not in plan["files"] for name in shortcuts))
        self.assertIn("wine/bin/wineserver", plan["files"])
        self.assertIn("wine/bin/server-alias", plan["files"])
        self.assertIn("wine/share/wine/wine-alias.inf", plan["files"])
        self.assertEqual(tree_snapshot(self.root), before)
        with self.forbid_processes():
            provider.prepare_package(plan)
        self.assertEqual((self.output / "wine/bin/wine").read_bytes(), self.loader.read_bytes())
        self.assertNotEqual((self.output / "wine/bin/wine").read_bytes(), original.read_bytes())
        for name in shortcuts:
            self.assertFalse((self.output / "wine/bin" / name).exists())
        for relative, source in (("bin/server-alias", self.wine / "bin/wineserver"),
                                  ("share/wine/wine-alias.inf", self.wine / "share/wine/wine.inf")):
            target = self.output / "wine" / relative
            self.assertTrue(target.is_file())
            self.assertFalse(target.is_symlink())
            self.assertEqual(target.read_bytes(), source.read_bytes())
        receipt_path = self.output.with_name(self.output.name + ".package-result.json")
        after_inputs = {name: digest for name, digest in tree_snapshot(self.root).items()
                        if not name.startswith(self.output.name + "/") and name != receipt_path.name}
        self.assertEqual(after_inputs, before)

    def test_shortcut_omission_cannot_bypass_source_confinement(self):
        external = write_fixture(self.root / "external tools wrapper", macho_bytes(file_type=MH_EXECUTE), executable=True)
        main = self.wine / "bin/wine"
        main.unlink()
        main.symlink_to(external)
        (self.wine / "bin/msiexec").symlink_to("wine")
        omitted = []
        with self.forbid_preparation(), self.assertRaisesRegex(ValueError, "escapes its stage"):
            provider.stage_inventory(self.wine, "wine", {}, provider.Budget(30), omitted_wine_shortcuts=omitted)
        self.assertEqual(omitted, [])

    def test_missing_required_native_or_windows_images_are_rejected(self):
        paths = (self.wine / "lib/wine/aarch64-unix/ntdll.so",
                 self.wine / "lib/wine/aarch64-unix/winemac.so",
                 self.wine / "lib/wine/aarch64-windows/kernel32.dll",
                 self.wine / "lib/wine/aarch64-windows/winemac.drv",
                 self.dxmt / "aarch64-windows/dxgi.dll",
                 self.host / "lib/libgnutls.30.dylib")
        for path in paths:
            data = path.read_bytes()
            path.unlink()
            with self.subTest(path=path):
                self.assert_inputs_rejected()
            path.write_bytes(data)

    def test_wine_11_18_requires_the_exact_winemac_unix_library_name(self):
        driver = self.wine / "lib/wine/aarch64-unix/winemac.so"
        driver.rename(driver.with_name("winemac.drv.so"))
        self.assert_inputs_rejected()

    def test_unknown_magic_and_wrong_native_file_types_are_rejected(self):
        for data in (b"synthetic invalid loader", macho_bytes(file_type=MH_DYLIB)):
            self.loader.write_bytes(data)
            with self.subTest(data=data[:4]):
                self.assert_inputs_rejected()

    def test_x86_and_multiple_macho_slices_are_rejected(self):
        image = self.wine / "bin/wineserver"
        for data in (macho_bytes(cpu=X86_64, file_type=MH_EXECUTE),
                     fat_macho_bytes(macho_bytes(file_type=MH_EXECUTE),
                                     macho_bytes(cpu=X86_64, file_type=MH_EXECUTE)),
                     fat_macho_bytes(macho_bytes(file_type=MH_EXECUTE),
                                     macho_bytes(file_type=MH_EXECUTE))):
            image.write_bytes(data)
            with self.subTest(header=data[:4]):
                self.assert_inputs_rejected()

    def test_abi64_cpu_cannot_turn_a_32_bit_macho_header_into_a_native_loader(self):
        deployment = deployment_bytes()
        invalid = struct.pack("<7I", 0xFEEDFACE, ARM64, 0, MH_EXECUTE, 1, len(deployment), 0) + deployment
        self.loader.write_bytes(invalid)
        self.assert_inputs_rejected()

    def test_wrong_windows_machine_and_non_arm64ec_bridge_are_rejected(self):
        self.fex.write_bytes(pe_bytes(PE_ARM64))
        self.assert_inputs_rejected()
        self.fex.write_bytes(pe_bytes(PE_ARM64EC))
        (self.wine / "lib/wine/aarch64-windows/ntdll.dll").write_bytes(pe_bytes(0x8664))
        self.assert_inputs_rejected()

    def test_compatibility_amd64_headers_require_real_executable_arm64ec_metadata(self):
        self.fex.write_bytes(pe_bytes(PE_AMD64, hybrid=True))
        for name in provider.DXMT_DLLS:
            (self.dxmt / "aarch64-windows" / name).write_bytes(pe_bytes(
                PE_AMD64, hybrid=True, metadata_version=2 if name == "winemetal.dll" else 1))
        before = tree_snapshot(self.root)
        with self.forbid_preparation():
            plan = provider.inspect_inputs(self.args)
        hybrids = [item for item in plan["receipt"]["windows_identity_checks"] if item["arm64ec"]]
        self.assertEqual(len(hybrids), 5)
        self.assertTrue(all(item["raw_machine"] == PE_AMD64 and item["machine"] == PE_ARM64EC for item in hybrids))
        self.assertTrue(all(item["arm64ec_bytes"] > 0 for item in hybrids))
        self.assertTrue(plan["manifest"]["experimental"])
        self.assertFalse(plan["receipt"]["can_launch"])
        self.assertEqual(tree_snapshot(self.root), before)

    def test_all_windows_executable_and_module_suffixes_are_audited_and_wrong_architecture_rejected(self):
        windows = self.wine / "lib/wine/aarch64-windows"
        for suffix in sorted(provider.WINDOWS_MODULE_SUFFIXES - {".dll"}):
            with self.subTest(suffix=suffix):
                path = windows / ("extra-module" + suffix)
                dll = suffix not in (".exe", ".com")
                good = pe_bytes(dll=dll)
                write_fixture(path, good)
                with self.forbid_preparation():
                    plan = provider.inspect_inputs(self.args)
                identity = next(item for item in plan["receipt"]["windows_identity_checks"]
                                if item["image"].endswith(path.name))
                self.assertEqual(identity["format"], "PE32+")
                self.assertEqual(identity["machine"], PE_ARM64)
                self.assertEqual(identity["dll"], dll)
                path.write_bytes(pe_bytes(PE_AMD64, hybrid=False, dll=dll))
                self.assert_inputs_rejected()
                path.unlink()

    def test_non_dll_modules_with_bad_magic_cannot_be_misclassified_as_data(self):
        windows = self.wine / "lib/wine/aarch64-windows"
        for suffix in sorted(provider.WINDOWS_MODULE_SUFFIXES - {".dll"}):
            with self.subTest(suffix=suffix):
                path = write_fixture(windows / ("bad-module" + suffix.upper()), b"MSFT not an executable PE image")
                self.assert_inputs_rejected()
                path.unlink()
        (windows / "winemac.drv").write_bytes(pe_bytes(PE_AMD64, hybrid=False))
        self.assert_inputs_rejected()

    def test_pe_images_with_unusual_suffixes_cannot_bypass_architecture_checks(self):
        path = self.wine / "lib/wine/aarch64-windows/unknown.payload"
        for suffix in (".payload", ".tlb", ".msstyles"):
            with self.subTest(suffix=suffix):
                path = path.with_suffix(suffix)
                write_fixture(path, pe_bytes(PE_AMD64, hybrid=False, resource_only=True))
                self.assert_inputs_rejected()
                path.unlink()

    def test_resource_pe_wrappers_and_raw_type_library_data_have_distinct_truthful_records(self):
        windows = self.wine / "lib/wine/aarch64-windows"
        for name in ("aero.msstyles", "wrapped.tlb", "resource-only.dll"):
            write_fixture(windows / name, pe_bytes(resource_only=True))
        write_fixture(windows / "standalone.tlb", b"MSFT\x02\x00\x00\x00synthetic raw type-library data")
        write_fixture(windows / "native-core.exe", pe_bytes(dll=True))
        with self.forbid_preparation():
            plan = provider.inspect_inputs(self.args)
        images = {Path(item["image"]).name: item for item in plan["receipt"]["windows_identity_checks"]}
        for name in ("aero.msstyles", "wrapped.tlb", "resource-only.dll"):
            self.assertEqual(images[name]["format"], "PE32+")
            self.assertTrue(images[name]["resource_only"])
            self.assertEqual(images[name]["machine"], PE_ARM64)
        self.assertTrue(images["native-core.exe"]["dll"])
        self.assertNotIn("standalone.tlb", images)
        data = next(item for item in plan["receipt"]["windows_data_checks"] if item["image"].endswith("standalone.tlb"))
        self.assertEqual(data["format"], "non-PE-data")
        self.assertEqual(data["magic"], b"MSFT".hex())
        self.assertFalse(data["native_architecture_asserted"])

    def test_ordinary_amd64_and_hybrid_labels_without_metadata_are_rejected(self):
        for machine in (PE_AMD64, PE_ARM64EC, 0xA64E):
            with self.subTest(machine=machine):
                self.fex.write_bytes(pe_bytes(machine, hybrid=False))
                self.assert_inputs_rejected()
        self.fex.write_bytes(pe_bytes(PE_ARM64EC))
        for machine in (PE_ARM64, PE_AMD64):
            with self.subTest(dxmt_machine=machine):
                (self.dxmt / "aarch64-windows/d3d11.dll").write_bytes(pe_bytes(machine, hybrid=False))
                self.assert_inputs_rejected()

    def test_compatibility_code_map_can_span_adjacent_executable_alignment_padding(self):
        data = bytearray(pe_bytes(PE_AMD64, hybrid=True))
        data.extend(b"\0" * 0x200)
        # .rdata moves after an executable export-thunk section. The x64 code
        # map crosses .text's mapped padding into that second executable image
        # section, exactly as the real LLVM-produced FEX code map does.
        data[0x600:0x800] = data[0x400:0x600]
        data[0x400:0x600] = b"\0" * 0x200
        struct.pack_into("<H", data, 128 + 6, 3)
        optional = 128 + 24
        struct.pack_into("<I", data, optional + 56, 0x4000)
        struct.pack_into("<I", data, optional + 112 + 10 * 8, 0x3100)
        section_offset = 128 + 24 + 0xF0
        struct.pack_into("<8sIIIIIIHHI", data, section_offset + 40,
                         b".hexpthk", 0x10, 0x2000, 0x200, 0x400, 0, 0, 0, 0, 0x60000020)
        struct.pack_into("<8sIIIIIIHHI", data, section_offset + 80,
                         b".rdata\0\0", 0x200, 0x3000, 0x200, 0x600, 0, 0, 0, 0, 0x40000040)
        struct.pack_into("<I", data, 0x600 + 4, 0x3080)
        struct.pack_into("<Q", data, 0x700 + 0xC8, 0x180003000)
        struct.pack_into("<II", data, 0x680 + 8, 0x1022, 0xFF0)
        self.fex.write_bytes(data)
        with self.forbid_preparation():
            identity = provider.pe_identity(self.fex)
            provider.inspect_inputs(self.args)
        self.assertTrue(identity["arm64ec"])
        self.assertEqual(identity["code_ranges"][1]["bytes"], 0xFF0)

    def test_chpe_auxiliary_tables_must_be_bounded_ordered_and_reference_code(self):
        original = pe_bytes(PE_AMD64, hybrid=True)
        for name, table_rva, count, entry in (
                ("pointer without count", 0x2090, 0, None),
                ("count without pointer", 0, 1, None),
                ("unbacked table", 0x2800, 1, None),
                ("non-code target", 0x2090, 1, (0x1000, 0x2000)),
                ("unbacked target", 0x2090, 1, (0x1000, 0x2800)),
                ("duplicate sources", 0x2090, 2, (0x1000, 0x1020)),
        ):
            with self.subTest(name=name):
                data = bytearray(original)
                struct.pack_into("<I", data, PE_RDATA_OFFSET + 4 * 4, table_rva)
                struct.pack_into("<I", data, PE_RDATA_OFFSET + 13 * 4, count)
                if entry:
                    for index in range(count):
                        struct.pack_into("<II", data, PE_RDATA_OFFSET + 0x90 + index * 8, *entry)
                self.fex.write_bytes(data)
                self.assert_inputs_rejected()

    def test_compatibility_chpe_missing_truncated_and_out_of_bounds_metadata_are_rejected(self):
        original = pe_bytes(PE_AMD64, hybrid=True)
        optional_offset = 128 + 24
        cases = {
            "zero metadata pointer": (PE_CONFIG_OFFSET + 0xC8, "Q", 0),
            "pointer below image base": (PE_CONFIG_OFFSET + 0xC8, "Q", 0x17FFFFFFF),
            "pointer outside image": (PE_CONFIG_OFFSET + 0xC8, "Q", 0x180003000),
            "load-config directory too short": (optional_offset + 112 + 10 * 8 + 4, "I", 0xCF),
            "load-config structure too short": (PE_CONFIG_OFFSET, "I", 0xCF),
            "load-config RVA unbacked": (optional_offset + 112 + 10 * 8, "I", 0x2800),
            "load-config structure too large": (PE_CONFIG_OFFSET, "I", 0x400),
            "unknown metadata version": (PE_RDATA_OFFSET, "I", 3),
            "zero metadata version": (PE_RDATA_OFFSET, "I", 0),
            "empty code map": (PE_RDATA_OFFSET + 8, "I", 0),
            "excessive code map": (PE_RDATA_OFFSET + 8, "I", provider.MAX_CHPE_RANGES + 1),
            "code-map RVA unbacked": (PE_RDATA_OFFSET + 4, "I", 0x2800),
            "excessive data directories": (optional_offset + 108, "I", 17),
            "excessive sections": (128 + 6, "H", provider.MAX_PE_SECTIONS + 1),
        }
        for name, (offset, kind, value) in cases.items():
            with self.subTest(name=name):
                data = bytearray(original)
                struct.pack_into("<" + kind, data, offset, value)
                self.fex.write_bytes(data)
                self.assert_inputs_rejected()
        self.fex.write_bytes(original[:-16])
        self.assert_inputs_rejected()
        self.fex.write_bytes(original[:100])
        self.assert_inputs_rejected()

    def test_compatibility_chpe_code_map_must_identify_ordered_executable_ec_code(self):
        for name, ranges in {
            "only x64": ((0x1002, 0x10),),
            "only plain ARM64": ((0x1000, 0x10),),
            "unknown type": ((0x1003, 0x10),),
            "zero length": ((0x1001, 0),),
            "unaligned EC length": ((0x1001, 3),),
            "overlapping ranges": ((0x1001, 0x10), (0x1009, 0x10)),
            "unsorted ranges": ((0x1021, 0x10), (0x1001, 0x10)),
            "non-code section": ((0x2001, 0x10),),
            "outside image": ((0x3001, 0x10),),
            "overflowing range": ((0xFFFFFFF1, 0x30),),
            "entry not covered": ((0x1021, 0x10),),
            "unbacked range end": ((0x1001, 0x600),),
        }.items():
            with self.subTest(name=name):
                self.fex.write_bytes(pe_bytes(PE_AMD64, hybrid=True, code_ranges=ranges))
                self.assert_inputs_rejected()

    def test_compatibility_pe_rejects_ambiguous_and_non_executable_section_maps(self):
        original = pe_bytes(PE_AMD64, hybrid=True)
        section_offset = 128 + 24 + 0xF0
        cases = {
            "overlapping raw sections": (section_offset + 40 + 20, 0x200),
            "overlapping virtual sections": (section_offset + 40 + 12, 0x1000),
            "non-executable EC section": (section_offset + 36, 0x40000040),
            "code without code flag": (section_offset + 36, 0x60000040),
            "raw section outside file": (section_offset + 20, 0x1000),
        }
        for name, (offset, value) in cases.items():
            with self.subTest(name=name):
                data = bytearray(original)
                struct.pack_into("<I", data, offset, value)
                self.fex.write_bytes(data)
                self.assert_inputs_rejected()

    def test_deployment_bound_uses_every_shipped_native_image_and_not_sdk(self):
        with self.forbid_preparation():
            baseline = provider.inspect_inputs(self.args)
        self.assertEqual(baseline["manifest"]["minOS"], "14.0")
        self.assertTrue(all(item["sdk"] == [27, 0, 0] for item in baseline["receipt"]["macho_deployment_checks"]))
        # This placeholder loader is replaced; its bound must not leak into the
        # final package's minimum. Every actual final dependency still counts.
        (self.wine / "bin/wine").write_bytes(macho_bytes(file_type=MH_EXECUTE, minimum=(99, 0, 0)))
        image = self.host / "lib/libfreetype.6.dylib"
        image.write_bytes(macho_bytes(minimum=(27, 1, 2), sdk=(27, 2, 0)))
        with self.forbid_preparation():
            plan = provider.inspect_inputs(self.args)
        self.assertEqual(plan["manifest"]["minOS"], "27.1.2")
        self.assertEqual(next(item for item in plan["receipt"]["macho_deployment_checks"]
                              if item["image"] == "host/lib/libfreetype.6.dylib")["minimum_os"], [27, 1, 2])

    def test_legacy_macos_deployment_command_is_recorded_without_sdk_inflation(self):
        self.loader.write_bytes(macho_bytes(file_type=MH_EXECUTE, deployment=LC_VERSION_MIN_MACOSX,
                                            minimum=(15, 2, 0), sdk=(27, 0, 0)))
        with self.forbid_preparation():
            plan = provider.inspect_inputs(self.args)
        self.assertEqual(plan["manifest"]["minOS"], "15.2")
        self.assertEqual(next(item for item in plan["receipt"]["macho_deployment_checks"]
                              if item["image"] == "wine/bin/wine")["source"], "LC_VERSION_MIN_MACOSX")

    def test_missing_duplicate_nonmacos_and_malformed_deployment_metadata_are_rejected(self):
        command = deployment_bytes()
        malformed_tools = bytearray(command)
        struct.pack_into("<I", malformed_tools, 20, 1)
        for name, data in {
            "missing": macho_bytes(file_type=MH_EXECUTE, deployment=None),
            "zero": macho_bytes(file_type=MH_EXECUTE, minimum=(0, 0, 0)),
            "unknown platform": macho_bytes(file_type=MH_EXECUTE, platform=99),
            "iOS platform": macho_bytes(file_type=MH_EXECUTE, platform=2),
            "duplicate": macho_bytes(file_type=MH_EXECUTE, extra_commands=(command,)),
            "mixed": macho_bytes(file_type=MH_EXECUTE, extra_commands=(deployment_bytes(command=LC_VERSION_MIN_MACOSX),)),
            "legacy iOS": macho_bytes(file_type=MH_EXECUTE, deployment=0x25),
            "legacy tvOS": macho_bytes(file_type=MH_EXECUTE, deployment=0x2F),
            "legacy watchOS": macho_bytes(file_type=MH_EXECUTE, deployment=0x30),
            "missing tool entry": macho_bytes(file_type=MH_EXECUTE, deployment=None, extra_commands=(bytes(malformed_tools),)),
            "short build command": macho_bytes(file_type=MH_EXECUTE, deployment=None,
                                                extra_commands=(struct.pack("<4I", LC_BUILD_VERSION, 16, 1, 0xE0000),)),
        }.items():
            with self.subTest(name=name):
                self.loader.write_bytes(data)
                self.assert_inputs_rejected()

    def test_unknown_required_commands_fail_while_optional_target_strings_do_not_replace_minimum(self):
        self.loader.write_bytes(macho_bytes(file_type=MH_EXECUTE,
                                            extra_commands=(struct.pack("<II", 0x8000007F, 8),)))
        self.assert_inputs_rejected()
        self.loader.write_bytes(macho_bytes(file_type=MH_EXECUTE, minimum=(15, 0, 0),
                                            extra_commands=(struct.pack("<II", 0x7F, 8),)))
        with self.forbid_preparation():
            plan = provider.inspect_inputs(self.args)
        self.assertEqual(plan["manifest"]["minOS"], "15.0")
        self.loader.write_bytes(macho_bytes(file_type=MH_EXECUTE, deployment=None,
                                            extra_commands=(command_bytes(0x39, "arm64-apple-macosx15.0"),)))
        self.assert_inputs_rejected()

    def test_non_system_absolute_load_and_rpath_locations_are_rejected(self):
        image = self.wine / "lib/wine/aarch64-unix/ntdll.so"
        for options in ({"dependencies": ("/opt/synthetic/liboutside.dylib",)},
                        {"rpaths": ("/opt/synthetic/absolute-runpath",)},
                        {"dependencies": ("/usr/lib/../../tmp/synthetic-outside.dylib",)},
                        {"rpaths": ("/System/Library/../../tmp/synthetic-runpath",)}):
            image.write_bytes(macho_bytes(**options))
            with self.subTest(options=options):
                self.assert_inputs_rejected()

    def test_loader_relative_and_rpath_dependencies_resolve_in_package(self):
        image = self.wine / "lib/wine/aarch64-unix/ntdll.so"
        for options in ({"dependencies": ("@loader_path/win32u.so",)},
                        {"dependencies": ("@rpath/win32u.so",), "rpaths": ("@loader_path",)}):
            image.write_bytes(macho_bytes(**options))
            with self.subTest(options=options), self.forbid_preparation():
                provider.inspect_inputs(self.args)
        self.assertFalse(self.output.exists())

    def test_unresolved_loader_relative_and_rpath_dependencies_are_rejected(self):
        image = self.wine / "lib/wine/aarch64-unix/ntdll.so"
        for options in ({"dependencies": ("@loader_path/missing.so",)},
                        {"dependencies": ("@rpath/missing.so",), "rpaths": ("@loader_path",)}):
            image.write_bytes(macho_bytes(**options))
            with self.subTest(options=options):
                self.assert_inputs_rejected()

    def test_executable_relative_dependency_uses_staged_loader_location(self):
        self.loader.write_bytes(macho_bytes(file_type=MH_EXECUTE,
            dependencies=("@executable_path/../lib/wine/aarch64-unix/ntdll.so",)))
        with self.forbid_preparation():
            provider.inspect_inputs(self.args)
        self.assertFalse(self.output.exists())

    def test_file_symlink_escaping_an_input_root_is_rejected(self):
        image = self.wine / "lib/wine/aarch64-unix/ntdll.so"
        external = write_fixture(self.root / "external.dylib", macho_bytes())
        image.unlink()
        image.symlink_to(external)
        self.assert_inputs_rejected()

    def test_directory_symlink_is_rejected(self):
        directory = self.wine / "share/wine"
        external = self.root / "external share"
        directory.rename(external)
        directory.symlink_to(external, target_is_directory=True)
        self.assert_inputs_rejected()

    def test_output_inside_input_and_existing_output_are_rejected(self):
        self.args.output = self.wine / "new output"
        with self.forbid_processes(), self.assertRaises((ValueError, OSError)):
            provider.inspect_inputs(self.args)
        self.assertFalse(self.args.output.exists())
        self.args.output = self.output
        self.output.mkdir()
        sentinel = write_fixture(self.output / "keep.txt", b"existing output must survive")
        before = sentinel.read_bytes()
        with self.forbid_processes(), self.assertRaises((ValueError, OSError)):
            provider.inspect_inputs(self.args)
        self.assertEqual(sentinel.read_bytes(), before)

    def test_output_in_synthetic_work_tree_or_resolved_lab_alias_is_rejected(self):
        workspace = provider.WORKSPACE
        workspace.mkdir()
        work = workspace / "work"
        work.mkdir()
        self.args.output = work / "new output"
        self.assert_inputs_rejected()
        work.rmdir()
        lab = self.root / "synthetic external lab"
        lab.mkdir()
        work.symlink_to(lab, target_is_directory=True)
        self.args.output = lab / "new output"
        self.assert_inputs_rejected()

    def test_inventory_entry_byte_and_elapsed_time_limits_reject_passively(self):
        for constant, limit in (("MAX_ENTRIES", 0), ("MAX_FILE_BYTES", 1),
                                ("MAX_TOTAL_BYTES", 1), ("INSPECTION_TIMEOUT_SECONDS", -1)):
            with self.subTest(constant=constant), patch.object(provider, constant, limit):
                self.assert_inputs_rejected()

    def test_shipping_and_export_refuse_without_preparing_or_starting_anything(self):
        before = tree_snapshot(self.root)
        for flag in ("--shipping", "--export"):
            with self.subTest(flag=flag), self.forbid_preparation():
                status, _, _ = self.invoke_main((flag,))
            self.assertNotEqual(status, 0)
            self.assertEqual(tree_snapshot(self.root), before)
            self.assertFalse(self.output.exists())

    def test_archive_requires_explicit_preparation(self):
        before = tree_snapshot(self.root)
        with self.forbid_preparation():
            status, _, _ = self.invoke_main(("--archive",))
        self.assertNotEqual(status, 0)
        self.assertEqual(tree_snapshot(self.root), before)
        self.assertFalse(self.output.exists())

    def test_explicit_dry_run_conflicts_refuse_without_preparing(self):
        before = tree_snapshot(self.root)
        for flags in (("--dry-run", "--prepare"), ("--dry-run", "--archive")):
            with self.subTest(flags=flags), self.forbid_preparation():
                status, _, _ = self.invoke_main(flags)
            self.assertNotEqual(status, 0)
            self.assertEqual(tree_snapshot(self.root), before)
            self.assertFalse(self.output.exists())

    def test_future_explicit_preparation_records_manifest_and_preserves_inputs(self):
        self.args.prepare = True
        plan = provider.inspect_inputs(self.args)
        before = tree_snapshot(self.root)
        with self.forbid_processes():
            receipt = provider.prepare_package(plan)
        self.assertTrue(receipt["prepared"])
        manifest_path = self.output / "provider.json"
        manifest_bytes = manifest_path.read_bytes()
        self.assertEqual(json.loads(manifest_bytes), plan["manifest"])
        self.assertEqual(receipt["manifest_sha256"], hashlib.sha256(manifest_bytes).hexdigest())
        self.assertTrue(json.loads(manifest_bytes)["experimental"])
        components = {component["path"]: component for component in plan["manifest"]["components"]}
        for relative, source in plan["files"].items():
            destination = self.output / relative
            self.assertFalse(destination.is_symlink())
            self.assertEqual(destination.read_bytes(), source.read_bytes())
            self.assertEqual(bool(destination.stat().st_mode & 0o111), components[relative]["executable"])
        receipt_path = self.output.with_name(self.output.name + ".package-result.json")
        self.assertEqual(json.loads(receipt_path.read_bytes()), receipt)
        after_inputs = {name: digest for name, digest in tree_snapshot(self.root).items()
                        if not name.startswith(self.output.name + "/") and name != receipt_path.name}
        self.assertEqual(after_inputs, before)

    def test_future_preparation_rechecks_output_collision(self):
        self.args.prepare = True
        plan = provider.inspect_inputs(self.args)
        self.output.mkdir()
        sentinel = write_fixture(self.output / "keep.txt", b"collision after planning")
        with self.forbid_processes(), self.assertRaises((ValueError, OSError)):
            provider.prepare_package(plan)
        self.assertEqual(sentinel.read_bytes(), b"collision after planning")
        self.assertFalse((self.output / "provider.json").exists())

    def test_future_concurrent_empty_output_is_preserved_at_exclusive_reservation(self):
        self.args.prepare = True
        plan = provider.inspect_inputs(self.args)
        original_mkdir = Path.mkdir
        competitor = {}

        def concurrent_mkdir(path, *args, **kwargs):
            if path == self.output and not competitor:
                original_mkdir(path)
                identity = path.lstat()
                competitor["identity"] = (identity.st_dev, identity.st_ino)
            return original_mkdir(path, *args, **kwargs)

        with self.forbid_processes(), patch.object(
                Path, "mkdir", autospec=True, side_effect=concurrent_mkdir), \
                self.assertRaises(FileExistsError):
            provider.prepare_package(plan)
        identity = self.output.lstat()
        self.assertEqual((identity.st_dev, identity.st_ino), competitor["identity"])
        self.assertEqual(list(self.output.iterdir()), [])
        self.assertFalse(self.output.with_name(self.output.name + ".package-result.json").exists())
        self.assertFalse(any(path.name.startswith("." + self.output.name + "-prepare-")
                             for path in self.root.iterdir()))

    def test_future_failed_manifest_publication_preserves_unrelated_concurrent_file(self):
        self.args.prepare = True
        plan = provider.inspect_inputs(self.args)
        original_link = provider.os.link
        sentinel = self.output / "unrelated.txt"

        def fail_manifest_link(source, destination, *args, **kwargs):
            if destination == self.output / "provider.json":
                write_fixture(sentinel, b"unrelated concurrent file")
                raise OSError("synthetic failure publishing the final manifest")
            return original_link(source, destination, *args, **kwargs)

        with self.forbid_processes(), patch.object(provider.os, "link", side_effect=fail_manifest_link), \
                self.assertRaises(OSError):
            provider.prepare_package(plan)
        self.assertEqual(sentinel.read_bytes(), b"unrelated concurrent file")
        self.assertEqual(list(self.output.iterdir()), [sentinel])
        self.assertFalse(self.output.with_name(self.output.name + ".package-result.json").exists())
        self.assertFalse(any(path.name.startswith("." + self.output.name + "-prepare-")
                             for path in self.root.iterdir()))

    def test_future_preparation_rejects_changed_input_and_removes_private_candidate(self):
        self.args.prepare = True
        plan = provider.inspect_inputs(self.args)
        self.loader.write_bytes(self.loader.read_bytes() + b"synthetic changed input")
        before = tree_snapshot(self.root)
        with self.forbid_processes(), self.assertRaises((ValueError, OSError)):
            provider.prepare_package(plan)
        self.assertEqual(tree_snapshot(self.root), before)
        self.assertFalse(self.output.exists())
        self.assertFalse(any(path.name.startswith("." + self.output.name + "-prepare-")
                             for path in self.root.iterdir()))

    def test_existing_archive_is_preserved_and_refused_before_preparation(self):
        self.args.archive = True
        archive = self.output.with_name(self.output.name + ".tar.gz")
        write_fixture(archive, b"existing local archive")
        self.assert_inputs_rejected()
        self.assertEqual(archive.read_bytes(), b"existing local archive")

    def test_future_local_archive_is_recorded_without_running_processes(self):
        self.args.prepare = True
        self.args.archive = True
        plan = provider.inspect_inputs(self.args)
        with self.forbid_processes():
            receipt = provider.prepare_package(plan, archive=True)
        self.assertTrue(receipt["prepared"])
        archive = Path(receipt["archive_path"])
        self.assertTrue(archive.is_file())
        self.assertEqual(receipt["archive_sha256"], hashlib.sha256(archive.read_bytes()).hexdigest())
        with tarfile.open(archive, "r:gz") as bundle:
            names = bundle.getnames()
            self.assertIn("provider.json", names)
            self.assertTrue(all(not name.startswith("/") and ".." not in Path(name).parts
                                for name in names))
            self.assertEqual(json.loads(bundle.extractfile("provider.json").read()), plan["manifest"])


if __name__ == "__main__":
    unittest.main()
