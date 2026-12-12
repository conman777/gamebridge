#!/usr/bin/env python3
"""Passively inspect or explicitly assemble an experimental native provider.

Default invocation and --dry-run never copy files, create outputs, invoke
tools, or start a runtime. All five artifact inputs must already exist; this
recipe neither installs Wine nor repairs/relinks a development build.
--prepare creates a new local package only. --archive additionally creates a
local tar.gz. Shipping/export is refused while the graphics bridge, compiled
loader child paths, Steam CEF, and gameplay acceptance remain unvalidated.
Installed Wine bin shortcuts that point to its tools wrapper are omitted;
invoke Windows builtins through the packaged loader, e.g. wine/bin/wine winecfg.exe.
"""

import sys

sys.dont_write_bytecode = True

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import posixpath
import shutil
import stat
import struct
import tarfile
import tempfile
import time

WORKSPACE = Path(__file__).resolve().parents[3]
MAX_ENTRIES = 20000
MAX_FILE_BYTES = 512 * 1024 * 1024
MAX_TOTAL_BYTES = 4 * 1024 * 1024 * 1024
MAX_MACHO_COMMAND_BYTES = 16 * 1024 * 1024
MAX_JSON_BYTES = 16 * 1024 * 1024
INSPECTION_TIMEOUT_SECONDS = 120
PREPARATION_TIMEOUT_SECONDS = 300
ARM64 = 0x0100000C
NATIVE_PE_MACHINES = {0xAA64, 0xA641, 0xA64E}
FEX_PE_MACHINES = {0xA641, 0xA64E}
WINDOWS_MODULE_SUFFIXES = {".dll", ".exe", ".drv", ".cpl", ".acm", ".ocx", ".ax", ".sys", ".com"}
WINDOWS_DLL_MODULE_SUFFIXES = {".dll", ".drv", ".cpl", ".acm", ".ocx", ".ax"}
MAX_PE_SECTIONS = 96
MAX_CHPE_RANGES = 65536
APP_MINIMUM_OS = (14, 0, 0)
DXMT_DLLS = ("d3d11.dll", "dxgi.dll", "d3d10core.dll", "winemetal.dll")
VKD3D_DLLS = ("d3d12.dll", "d3d12core.dll")
VKD3D_STAGE_DLLS = ("d3d12.dll", "d3d12core.dll", "dxgi.dll")
LEGACY_DXVK = ("d3d8.dll", "d3d9.dll")
HOST_DYLIBS = ("libgnutls.30.dylib", "libfreetype.6.dylib", "libgmp.10.dylib", "libhogweed.7.dylib")
VULKAN_LOADERS = ("libvulkan.1.dylib", "libvulkan.dylib")
VULKAN_UNIXLIB = "wine/lib/wine/aarch64-unix/winevulkan.so"
WIN32U_UNIXLIB = "wine/lib/wine/aarch64-unix/win32u.so"
VULKAN_HOST_RPATH = "@loader_path/../../../../host/lib"
KOSMICKRISP_ICD = "host/share/vulkan/icd.d/libkosmickrisp_icd.json"
KOSMICKRISP_LIBRARY = "host/lib/libvulkan_kosmickrisp.dylib"
REQUIRED_WINE_FILES = (
    "bin/wine", "bin/wineserver", "share/wine/wine.inf",
    "lib/wine/aarch64-unix/ntdll.so", "lib/wine/aarch64-unix/win32u.so",
    "lib/wine/aarch64-unix/winemac.so", "lib/wine/aarch64-windows/ntdll.dll",
    "lib/wine/aarch64-windows/kernel32.dll", "lib/wine/aarch64-windows/win32u.dll",
    "lib/wine/aarch64-windows/winemac.drv",
)
INPUT_FLAGS = ("wine_stage", "portable_loader", "fex_dll", "dxmt_stage", "host_stage", "output")
PENDING_EVIDENCE = {
    "native_runtime": "PENDING",
    "cross_process_graphics_api": "PENDING",
    "displayed_pixels": "PENDING",
    "steam_cef": "PENDING",
    "gameplay": "PENDING",
    "coherent_graphics_provider": "PENDING",
    "portable_loader_child_paths": "PENDING",
    "distribution_signing_licenses": "PENDING",
}
LOADER_ASSUMPTIONS = [
    "The copied wine-16k-standard must honor WINE_GAMEBRIDGE_PORTABLE=1 and WINELOADERNOEXEC=1.",
    "Its compiled child-process loader search must use packaged wine/bin/wine instead of build-tree wine64.",
    "Its compiled wineserver search must honor WINESERVER pointing to packaged wine/bin/wineserver.",
    "Wine's dynamically loaded drivers/data must resolve the installed lib/wine and share/wine layout.",
    "No unresolved dependency analysis can verify these compiled lookup behaviors without runtime acceptance.",
]


class Budget:
    def __init__(self, seconds):
        self.deadline = time.monotonic() + seconds
        self.entries = 0
        self.bytes = 0

    def check(self):
        if time.monotonic() > self.deadline:
            raise ValueError("artifact operation exceeded its time limit")

    def entry(self):
        self.check()
        self.entries += 1
        if self.entries > MAX_ENTRIES:
            raise ValueError("artifact inventory exceeds the entry limit")

    def file(self, size):
        self.check()
        if size < 0 or size > MAX_FILE_BYTES:
            raise ValueError("artifact exceeds the per-file byte limit")
        self.bytes += size
        if self.bytes > MAX_TOTAL_BYTES:
            raise ValueError("artifact inventory exceeds the total byte limit")


def safe_relative(value):
    if not value or len(value.encode("utf-8")) > 4096 or "\\" in value or ":" in value:
        raise ValueError("unsafe package-relative path")
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in value):
        raise ValueError("control characters are not permitted in artifact paths")
    if any(part in ("", ".", "..") for part in value.split("/")):
        raise ValueError("unsafe package-relative path")
    return value


def system_path(value):
    normalized = posixpath.normpath(value)
    if normalized != value.rstrip("/"):
        return False
    return normalized.startswith(("/usr/lib/", "/System/Library/")) or (
        value.endswith("/") and normalized in ("/usr/lib", "/System/Library"))


def read_exact(stream, count):
    data = stream.read(count)
    if len(data) != count:
        raise ValueError("truncated Mach-O header or load command")
    return data


def load_string(command, endian, minimum):
    if len(command) < minimum:
        raise ValueError("short Mach-O string load command")
    offset = struct.unpack_from(endian + "I", command, 8)[0]
    if offset < minimum or offset >= len(command):
        raise ValueError("invalid Mach-O string offset")
    end = command.find(b"\0", offset)
    if end < 0:
        raise ValueError("unterminated Mach-O load-command string")
    try:
        value = command[offset:end].decode("utf-8")
    except UnicodeDecodeError as error:
        raise ValueError("non-UTF-8 Mach-O dependency path") from error
    if not value or any(ord(ch) < 32 or ord(ch) == 127 for ch in value):
        raise ValueError("empty or unsafe Mach-O dependency path")
    if len(value.encode("utf-8")) > 4096:
        raise ValueError("Mach-O dependency path exceeds its byte limit")
    return value


def packed_version(value):
    return value >> 16, (value >> 8) & 0xFF, value & 0xFF


def version_text(value):
    return ".".join(str(part) for part in (value if value[2] else value[:2]))


def parse_macho_slice(stream, offset, length):
    stream.seek(offset)
    magic = read_exact(stream, 4)
    formats = {b"\xcf\xfa\xed\xfe": ("<", 32), b"\xfe\xed\xfa\xcf": (">", 32),
               b"\xce\xfa\xed\xfe": ("<", 28), b"\xfe\xed\xfa\xce": (">", 28)}
    if magic not in formats:
        raise ValueError("fat Mach-O slice has an invalid thin header")
    endian, header_size = formats[magic]
    if length < header_size:
        raise ValueError("truncated Mach-O header")
    header = magic + read_exact(stream, header_size - 4)
    fields = struct.unpack(endian + ("8I" if header_size == 32 else "7I"), header)
    cpu_type, cpu_subtype, file_type, count, command_bytes = fields[1:6]
    if count > 65536 or command_bytes > MAX_MACHO_COMMAND_BYTES or header_size + command_bytes > length:
        raise ValueError("Mach-O load-command table exceeds its bounded slice")
    commands = read_exact(stream, command_bytes)
    result = {"cpu_type": cpu_type, "cpu_subtype": cpu_subtype, "file_type": file_type,
              "header_bits": 64 if header_size == 32 else 32,
              "dependencies": [], "rpaths": [], "install_id": None, "dyld_environment": [],
              "deployment": None}
    cursor = 0
    dependency_commands = {0xC, 0x80000018, 0x8000001F, 0x20, 0x80000023}
    for _ in range(count):
        if cursor + 8 > len(commands):
            raise ValueError("truncated Mach-O load command")
        command_id, size = struct.unpack_from(endian + "II", commands, cursor)
        alignment = 8 if header_size == 32 else 4
        if size < 8 or size % alignment != 0 or cursor + size > len(commands):
            raise ValueError("invalid Mach-O load-command size")
        command = commands[cursor:cursor + size]
        if command_id in dependency_commands:
            result["dependencies"].append(load_string(command, endian, 24))
        elif command_id == 0xD:
            if result["install_id"] is not None:
                raise ValueError("duplicate Mach-O install identity")
            result["install_id"] = load_string(command, endian, 24)
        elif command_id == 0x8000001C:
            result["rpaths"].append(load_string(command, endian, 12))
        elif command_id == 0xE:
            result["dependencies"].append(load_string(command, endian, 12))
        elif command_id == 0x27:
            result["dyld_environment"].append(load_string(command, endian, 12))
        elif command_id in (0x32, 0x24, 0x25, 0x2F, 0x30):
            if result["deployment"] is not None:
                raise ValueError("duplicate or mixed Mach-O deployment declarations")
            if command_id == 0x32:
                if size < 24:
                    raise ValueError("short Mach-O LC_BUILD_VERSION command")
                platform, minimum, sdk, tools = struct.unpack_from(endian + "4I", command, 8)
                if size != 24 + tools * 8:
                    raise ValueError("invalid Mach-O LC_BUILD_VERSION tool table")
                source = "LC_BUILD_VERSION"
            else:
                if command_id != 0x24:
                    raise ValueError("native provider contains a non-macOS deployment declaration")
                if size != 16:
                    raise ValueError("invalid Mach-O LC_VERSION_MIN_MACOSX command")
                platform = 1
                minimum, sdk = struct.unpack_from(endian + "2I", command, 8)
                source = "LC_VERSION_MIN_MACOSX"
            if platform != 1 or not minimum or packed_version(minimum)[0] == 0:
                raise ValueError("native provider requires a nonzero macOS deployment target")
            result["deployment"] = {"platform": platform, "minimum_os": list(packed_version(minimum)),
                                    "sdk": list(packed_version(sdk)), "source": source}
        elif command_id in (0x80000022, 0x80000028, 0x80000033, 0x80000034):
            expected = 48 if command_id == 0x80000022 else 24 if command_id == 0x80000028 else 16
            if size != expected:
                raise ValueError("invalid required Mach-O load-command layout")
            if command_id == 0x80000028:
                if struct.unpack_from(endian + "Q", command, 8)[0] >= length:
                    raise ValueError("Mach-O entry point exceeds its slice")
            else:
                pairs = 5 if command_id == 0x80000022 else 1
                for index in range(pairs):
                    data_offset, data_bytes = struct.unpack_from(endian + "II", command, 8 + index * 8)
                    if data_bytes and (data_offset < header_size + command_bytes or data_offset + data_bytes > length):
                        raise ValueError("required Mach-O link-edit data exceeds its slice")
        elif command_id & 0x80000000:
            # dyld must refuse an unknown LC_REQ_DYLD command. A package recipe
            # cannot silently accept one when claiming a bounded native image.
            raise ValueError("unsupported required Mach-O load command")
        cursor += size
    if cursor != len(commands):
        raise ValueError("Mach-O command count does not cover its command table")
    return result


def parse_macho(path):
    """Read bounded Mach-O header/load commands without invoking otool or dyld."""
    size = path.stat().st_size
    if size > MAX_FILE_BYTES:
        raise ValueError("Mach-O artifact exceeds the per-file byte limit")
    with path.open("rb") as stream:
        magic = stream.read(4)
        thin = {b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf",
                b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xce"}
        if magic in thin:
            return {"slices": [parse_macho_slice(stream, 0, size)]}
        fat = {b"\xca\xfe\xba\xbe": (">", False), b"\xbe\xba\xfe\xca": ("<", False),
               b"\xca\xfe\xba\xbf": (">", True), b"\xbf\xba\xfe\xca": ("<", True)}
        if magic not in fat:
            return None
        endian, wide = fat[magic]
        count = struct.unpack(endian + "I", read_exact(stream, 4))[0]
        if not 1 <= count <= 32:
            raise ValueError("Mach-O fat architecture table is invalid or too large")
        entry_size = 32 if wide else 20
        table = read_exact(stream, count * entry_size)
        slices, regions = [], []
        for index in range(count):
            fields = struct.unpack_from(endian + ("IIQQII" if wide else "5I"), table, index * entry_size)
            cpu_type, cpu_subtype, offset, length, alignment = fields[:5]
            if alignment > 30 or offset < 8 + count * entry_size or length < 28 or offset + length > size:
                raise ValueError("Mach-O fat slice exceeds its file")
            if offset % (1 << alignment) != 0:
                raise ValueError("Mach-O fat slice has invalid alignment")
            if any(offset < end and offset + length > start for start, end in regions):
                raise ValueError("overlapping Mach-O fat slices")
            regions.append((offset, offset + length))
            image = parse_macho_slice(stream, offset, length)
            if image["cpu_type"] != cpu_type or image["cpu_subtype"] != cpu_subtype:
                raise ValueError("Mach-O fat table disagrees with its slice architecture")
            slices.append(image)
        return {"slices": slices}


def pe_identity(path, *, require_dll=True):
    """Validate PE/CHPE structure without loading code or invoking readobj.

    LLVM normalizes the compatibility AMD64 header to ARM64EC only when CHPE
    exists. This recipe additionally requires well-formed, executable EC ranges.
    Primary layouts: llvm/include/llvm/Object/COFF.h (chpe_metadata/range_entry)
    and llvm/lib/Object/COFFObjectFile.cpp (initLoadConfigPtr/getRvaPtr).
    https://github.com/llvm/llvm-project/blob/main/llvm/include/llvm/Object/COFF.h
    """
    attributes = path.stat()
    size = attributes.st_size
    if not stat.S_ISREG(attributes.st_mode) or not 0 <= size <= MAX_FILE_BYTES:
        raise ValueError("Windows image must be a bounded regular file")
    with path.open("rb") as stream:
        def read_at(offset, count):
            if offset < 0 or count < 0 or offset + count > size:
                raise ValueError("Windows DLL structure exceeds its file")
            stream.seek(offset)
            data = stream.read(count)
            if len(data) != count:
                raise ValueError("truncated Windows DLL structure")
            return data

        header = stream.read(64)
        if len(header) < 64 or header[:2] != b"MZ":
            raise ValueError("required Windows DLL is not a PE image")
        offset = int.from_bytes(header[0x3C:0x40], "little")
        if offset < 64 or offset + 26 > size:
            raise ValueError("Windows DLL has an invalid PE header offset")
        header = read_at(offset, 24)
        if header[:4] != b"PE\0\0":
            raise ValueError("Windows DLL has an invalid PE signature")
        machine, section_count = struct.unpack_from("<HH", header, 4)
        optional_size, characteristics = struct.unpack_from("<HH", header, 20)
        optional = read_at(offset + 24, optional_size)
        pe32 = machine == 0x14C and optional[:2] == b"\x0b\x01"
        directory_offset = 96 if pe32 else 112
        if (optional_size < directory_offset or (machine == 0x14C and not pe32)
                or (not pe32 and optional[:2] != b"\x0b\x02")):
            raise ValueError("required native Windows DLL is not PE32+")
        required_flags = 0x2002 if require_dll else 0x2
        if not 1 <= section_count <= MAX_PE_SECTIONS or characteristics & required_flags != required_flags:
            raise ValueError("required Windows artifact is not a bounded executable PE image with the required module flags")
        image_base = struct.unpack_from("<I" if pe32 else "<Q", optional, 28 if pe32 else 24)[0]
        section_alignment, file_alignment = struct.unpack_from("<II", optional, 32)
        image_size, header_size = struct.unpack_from("<II", optional, 56)
        directory_count = struct.unpack_from("<I", optional, directory_offset - 4)[0]
        table_offset = offset + 24 + optional_size
        if (not image_base or not image_size or not header_size or header_size > size
                or directory_count > (optional_size - directory_offset) // 8
                or table_offset + section_count * 40 > header_size
                or not section_alignment or section_alignment & (section_alignment - 1)
                or not file_alignment or file_alignment & (file_alignment - 1)
                or file_alignment > section_alignment or file_alignment > 65536):
            raise ValueError("Windows DLL has invalid optional-header or section-table bounds")
        sections, raw_regions, virtual_regions = [], [], []
        table = read_at(table_offset, section_count * 40)
        for index in range(section_count):
            fields = struct.unpack_from("<8sIIIIIIHHI", table, index * 40)
            name, virtual_size, address, raw_size, raw_offset = fields[:5]
            span = max(virtual_size, raw_size)
            mapped_end = address + ((span + section_alignment - 1) // section_alignment) * section_alignment
            if (not span or address < header_size or address % section_alignment
                    or mapped_end > image_size or image_size > 0xFFFFFFFF
                    or any(address < end and mapped_end > start for start, end in virtual_regions)):
                raise ValueError("Windows DLL has overlapping or invalid mapped sections")
            virtual_regions.append((address, mapped_end))
            if raw_size:
                if (raw_offset < header_size or raw_offset % file_alignment or raw_offset + raw_size > size
                        or any(raw_offset < end and raw_offset + raw_size > start for start, end in raw_regions)):
                    raise ValueError("Windows DLL has overlapping or invalid section file regions")
                raw_regions.append((raw_offset, raw_offset + raw_size))
            sections.append({"address": address, "span": span, "mapped_end": mapped_end,
                             "raw_size": raw_size, "raw_offset": raw_offset, "flags": fields[-1]})

        def rva_region(rva, count, *, executable=False):
            if rva <= 0 or count <= 0 or rva + count > image_size:
                raise ValueError("Windows DLL RVA exceeds its image")
            matches = [section for section in sections if section["address"] <= rva
                       and rva + count <= section["address"] + section["raw_size"]]
            if len(matches) != 1:
                raise ValueError("Windows DLL RVA is not unambiguously backed by section bytes")
            section = matches[0]
            if executable and section["flags"] & 0x20000020 != 0x20000020:
                raise ValueError("CHPE code range does not reference executable code")
            return section["raw_offset"] + rva - section["address"]

        def read_rva(rva, count):
            return read_at(rva_region(rva, count), count)

        def executable_range(start, length):
            if start <= 0 or length <= 0 or start + length > image_size:
                raise ValueError("CHPE code range exceeds its image")
            rva_region(start, 1, executable=True)
            rva_region(start + length - 1, 1, executable=True)
            cursor = start
            # Code maps may span adjacent executable sections and the mapped
            # alignment padding between their file-backed bytes (LLVM does so).
            for section in sorted(sections, key=lambda item: item["address"]):
                if section["address"] <= cursor < section["mapped_end"]:
                    if section["flags"] & 0x20000020 != 0x20000020:
                        raise ValueError("CHPE code range crosses a non-executable section")
                    cursor = min(start + length, section["mapped_end"])
                    if cursor == start + length:
                        return
            raise ValueError("CHPE code range crosses an unmapped image gap")

        config_rva = config_bytes = metadata_pointer = 0
        if not pe32 and directory_count > 10:
            config_rva, config_bytes = struct.unpack_from("<II", optional, 112 + 10 * 8)
            if bool(config_rva) != bool(config_bytes):
                raise ValueError("Windows DLL load-config directory is incomplete")
            if config_rva:
                config_size = struct.unpack("<I", read_rva(config_rva, 4))[0]
                if config_size < 4 or config_size > config_bytes:
                    raise ValueError("Windows DLL load-config size disagrees with its directory")
                rva_region(config_rva, config_bytes)
                if config_size >= 0xD0:
                    metadata_pointer = struct.unpack("<Q", read_rva(config_rva + 0xC8, 8))[0]
        identity = {"raw_machine": machine, "machine": machine, "arm64ec": False,
                    "format": "PE32" if pe32 else "PE32+", "characteristics": characteristics, "dll": bool(characteristics & 0x2000),
                    "resource_only": not any(section["flags"] & 0x20000000 for section in sections)}
        if not metadata_pointer:
            if machine in FEX_PE_MACHINES:
                raise ValueError("ARM64EC/ARM64X DLL is missing required CHPE metadata")
            return identity
        if machine not in (0x8664, *NATIVE_PE_MACHINES) or metadata_pointer <= image_base:
            raise ValueError("Windows DLL CHPE pointer or machine is invalid")
        metadata_rva = metadata_pointer - image_base
        version = struct.unpack("<I", read_rva(metadata_rva, 4))[0]
        if version not in (1, 2):
            raise ValueError("unsupported ARM64EC CHPE metadata version")
        metadata = struct.unpack("<" + "I" * (20 if version == 1 else 23),
                                 read_rva(metadata_rva, 80 if version == 1 else 92))
        code_map, code_count = metadata[1:3]
        if not 1 <= code_count <= MAX_CHPE_RANGES:
            raise ValueError("ARM64EC CHPE code map is empty or exceeds its bound")
        table = read_rva(code_map, code_count * 8)
        ranges, previous_end, ec_bytes = [], 0, 0
        for index in range(code_count):
            tagged_start, length = struct.unpack_from("<II", table, index * 8)
            kind, start = tagged_start & 3, tagged_start & ~3
            if kind not in (0, 1, 2) or start < previous_end or (kind != 2 and length % 4):
                raise ValueError("ARM64EC CHPE code map has invalid types, alignment, or overlapping ranges")
            executable_range(start, length)
            previous_end = start + length
            if kind == 1:
                ec_bytes += length
            ranges.append({"rva": start, "bytes": length, "type": ("ARM64", "ARM64EC", "AMD64")[kind]})
        if not ec_bytes:
            raise ValueError("CHPE metadata does not identify executable ARM64EC code")
        for table_rva, count, entry_size in ((metadata[3], metadata[12], 12),
                                              (metadata[4], metadata[13], 8)):
            if bool(table_rva) != bool(count) or count > MAX_CHPE_RANGES:
                raise ValueError("ARM64EC CHPE entry/redirection table is incomplete or excessive")
            if count:
                auxiliary = read_rva(table_rva, count * entry_size)
                previous = -1
                for index in range(count):
                    entry = struct.unpack_from("<" + "I" * (entry_size // 4), auxiliary, index * entry_size)
                    if entry[0] <= previous:
                        raise ValueError("ARM64EC CHPE entry/redirection table is not strictly ordered")
                    previous = entry[0]
                    if entry_size == 12:
                        executable_range(entry[0], entry[1] - entry[0])
                        rva_region(entry[2], 1, executable=True)
                    else:
                        rva_region(entry[0], 1, executable=True)
                        rva_region(entry[1], 1, executable=True)
        entry_point = struct.unpack_from("<I", optional, 16)[0]
        if entry_point and not any(item["rva"] <= entry_point < item["rva"] + item["bytes"] for item in ranges):
            raise ValueError("Windows DLL entry point is not covered by its CHPE code map")
        identity.update(machine=0xA641 if machine == 0x8664 else 0xA64E if machine == 0xAA64 else machine,
                        arm64ec=True, chpe_version=version, chpe_rva=metadata_rva,
                        load_config_rva=config_rva, code_ranges=ranges, arm64ec_bytes=ec_bytes)
        return identity


def pe_machine(path):
    return pe_identity(path)["machine"]


def stage_inventory(root, prefix, files, budget, *, omitted_wine_shortcuts=None):
    if not root.is_dir():
        raise ValueError("an input stage is not a directory")
    root = root.resolve(strict=True)
    staged_wine = root / "bin/wine"
    wine_wrapper = staged_wine.resolve(strict=True) if prefix == "wine" and staged_wine.exists() else None
    def walk_error(error):
        raise error

    for current, directories, names in os.walk(root, followlinks=False, onerror=walk_error):
        budget.check()
        for name in sorted(directories):
            budget.entry()
            directory = Path(current) / name
            safe_relative(directory.relative_to(root).as_posix())
            if directory.is_symlink():
                raise ValueError("directory symlinks are not permitted inside an input stage")
        directories.sort()
        for name in sorted(names):
            budget.entry()
            path = Path(current) / name
            relative = safe_relative(path.relative_to(root).as_posix())
            resolved = path.resolve(strict=True)
            if not resolved.is_relative_to(root):
                raise ValueError("input-stage symlink escapes its stage")
            if not resolved.is_file():
                raise ValueError("input stages may contain only regular files and safe file symlinks")
            destination = safe_relative(prefix + "/" + relative)
            # The installed shortcuts dispatch by argv[0] through the original
            # tools wrapper. Copying that wrapper preserves compiled BINDIR/
            # LIBDIR; replacing shortcuts with the portable loader would lose
            # their builtin dispatch. Omit only optional bin file links after
            # both their resolved confinement and regular-file checks succeed.
            if (omitted_wine_shortcuts is not None and prefix == "wine" and path.is_symlink()
                    and PurePosixPath(relative).parent == PurePosixPath("bin")
                    and relative not in ("bin/wine", "bin/wineserver") and resolved == wine_wrapper):
                omitted_wine_shortcuts.append(destination)
                continue
            if destination in files:
                raise ValueError("duplicate package file path")
            files[destination] = resolved
    return root


def file_identity(path, budget):
    before = path.stat()
    if not stat.S_ISREG(before.st_mode):
        raise ValueError("artifact is not a regular file")
    budget.file(before.st_size)
    digest = hashlib.sha256()
    count = 0
    with path.open("rb") as stream:
        opened = os.fstat(stream.fileno())
        if (opened.st_dev, opened.st_ino) != (before.st_dev, before.st_ino):
            raise ValueError("artifact changed before hashing")
        while chunk := stream.read(1024 * 1024):
            budget.check()
            count += len(chunk)
            if count > before.st_size:
                raise ValueError("artifact grew while hashing")
            digest.update(chunk)
        after = os.fstat(stream.fileno())
    snapshot = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns)
    if count != before.st_size or snapshot != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise ValueError("artifact changed while hashing")
    return {"sha256": digest.hexdigest(), "bytes": count,
            "executable": bool(before.st_mode & 0o111), "snapshot": snapshot}


def native_image(path, *, executable=False):
    parsed = parse_macho(path)
    if (parsed is None or len(parsed["slices"]) != 1 or parsed["slices"][0]["cpu_type"] != ARM64
            or parsed["slices"][0]["header_bits"] != 64):
        raise ValueError("native core must have one unambiguous arm64 Mach-O image")
    image = parsed["slices"][0]
    if executable and (image["file_type"] != 2 or not path.stat().st_mode & 0o111):
        raise ValueError("native Wine loader/server must be executable Mach-O programs")
    if not executable and image["file_type"] not in (2, 6, 8):
        raise ValueError("native runtime artifact has an unsupported Mach-O file type")
    if image["deployment"] is None:
        raise ValueError("native runtime artifact is missing its macOS deployment declaration")
    return image


def normalized_path(base, suffix):
    value = posixpath.normpath(posixpath.join(base, suffix))
    if value in ("", ".") or value == ".." or value.startswith("../") or value.startswith("/"):
        raise ValueError("Mach-O relative dependency escapes the provider")
    return safe_relative(value)


def expand_loader_path(value, image_path):
    if value == "@loader_path":
        return str(PurePosixPath(image_path).parent)
    if value.startswith("@loader_path/"):
        return normalized_path(str(PurePosixPath(image_path).parent), value[len("@loader_path/"):])
    if value == "@executable_path":
        return "wine/bin"
    if value.startswith("@executable_path/"):
        return normalized_path("wine/bin", value[len("@executable_path/"):])
    raise ValueError("unsupported or relative Mach-O search path")


def check_dependencies(images, files, budget=None):
    checks = []
    encoded_bytes = 0

    def append_check(item):
        nonlocal encoded_bytes
        encoded_bytes += len(json.dumps(item, indent=2).encode("utf-8")) + 8
        if encoded_bytes > MAX_JSON_BYTES:
            raise ValueError("Mach-O dependency receipt exceeds its byte limit")
        checks.append(item)

    for image_path, image in sorted(images.items()):
        if budget is not None:
            budget.check()
        if image.get("dyld_environment"):
            raise ValueError("embedded DYLD environment commands are not permitted in a provider")
        install_id = image["install_id"]
        if install_id and install_id.startswith("/") and not system_path(install_id):
            raise ValueError("non-system absolute Mach-O install identity is not relocatable")
        rpaths = []
        for rpath in image["rpaths"]:
            if rpath.startswith("/"):
                if not system_path(rpath.rstrip("/") + "/"):
                    raise ValueError("non-system absolute Mach-O rpath is not relocatable")
                # Shared-cache membership cannot prove an arbitrary @rpath target exists.
                continue
            rpaths.append(expand_loader_path(rpath, image_path))
        for dependency in image["dependencies"]:
            if budget is not None:
                budget.check()
            if dependency.startswith("/"):
                if not system_path(dependency):
                    raise ValueError("unresolved non-system absolute Mach-O load dependency")
                append_check({"image": image_path, "dependency": dependency, "resolution": "macOS-system"})
                continue
            if dependency.startswith("@rpath/"):
                suffix = dependency[len("@rpath/"):]
                candidates = [normalized_path(rpath, suffix) for rpath in rpaths]
            elif dependency.startswith(("@loader_path/", "@executable_path/")):
                candidates = [expand_loader_path(dependency, image_path)]
            else:
                raise ValueError("unresolved or unsupported relative Mach-O load dependency")
            resolved = next((candidate for candidate in candidates if candidate in images), None)
            if resolved is None:
                raise ValueError("unresolved @rpath or loader-relative Mach-O dependency")
            if resolved not in files:
                raise ValueError("resolved Mach-O dependency is not inventoried")
            append_check({"image": image_path, "dependency": dependency, "resolution": resolved})
    return checks


def output_paths(output):
    return output.with_name(output.name + ".package-result.json"), output.with_name(output.name + ".tar.gz")


def validate_output(args, roots):
    supplied = Path(os.path.abspath(args.output.expanduser()))
    output = supplied.resolve()
    work = WORKSPACE / "work"
    lab = (work / "gamebridge-wine-fex").resolve()
    if supplied.is_relative_to(work) or output.is_relative_to(work.resolve()) or output.is_relative_to(lab):
        raise ValueError("output must be outside the work tree and development lab")
    if output.exists() or supplied.is_symlink():
        raise ValueError("output must be an absent directory")
    if not output.name or not output.parent.is_dir():
        raise ValueError("output must have an existing parent directory")
    if any(output.is_relative_to(root) or root.is_relative_to(output) for root in roots):
        raise ValueError("output may not overlap an input stage or artifact")
    receipt, archive = output_paths(output)
    if receipt.exists() or receipt.is_symlink():
        raise ValueError("the output receipt already exists")
    if args.archive and (archive.exists() or archive.is_symlink()):
        raise ValueError("the local archive output already exists")
    return output


def has_kosmickrisp(files, components):
    if KOSMICKRISP_ICD not in files:
        return False
    with files[KOSMICKRISP_ICD].open("rb") as stream:
        data = stream.read(MAX_JSON_BYTES + 1)
    if len(data) > MAX_JSON_BYTES:
        raise ValueError("KosmicKrisp ICD manifest exceeds its byte limit")
    digest = next(component["sha256"] for component in components if component["path"] == KOSMICKRISP_ICD)
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("KosmicKrisp ICD manifest changed during inspection")

    def unique_keys(pairs):
        result = dict(pairs)
        if len(result) != len(pairs):
            raise ValueError("Duplicate keys in KosmicKrisp ICD manifest")
        return result

    try:
        library_path = json.loads(data.decode("utf-8"), object_pairs_hook=unique_keys)["ICD"]["library_path"]
    except (ValueError, KeyError, TypeError, RecursionError) as error:
        raise ValueError("Invalid KosmicKrisp ICD manifest") from error
    expected = posixpath.relpath(KOSMICKRISP_LIBRARY, posixpath.dirname(KOSMICKRISP_ICD))
    if library_path != expected or KOSMICKRISP_LIBRARY not in files:
        raise ValueError("KosmicKrisp ICD library_path must point to the bundled KosmicKrisp library")
    return VULKAN_UNIXLIB in files and any("host/lib/" + name in files for name in VULKAN_LOADERS)


def inspect_inputs(args):
    """Validate and hash inputs without copying, relinking, or invoking tools."""
    if getattr(args, "shipping", False) or getattr(args, "export", False):
        raise ValueError("shipping/export refused: native graphics bridge and runtime acceptance are unvalidated")
    if any(getattr(args, name, None) is None for name in INPUT_FLAGS):
        raise ValueError("all artifact inputs and an explicit output are required")
    version = args.version.strip()
    if not version or len(version.encode("utf-8")) > 100 or any(ord(ch) < 32 for ch in version):
        raise ValueError("package version must be a bounded nonempty value")
    budget = Budget(INSPECTION_TIMEOUT_SECONDS)
    files = {}
    omitted_shortcuts = []
    wine_root = stage_inventory(args.wine_stage.expanduser(), "wine", files, budget,
                                omitted_wine_shortcuts=omitted_shortcuts)
    dxmt_root = stage_inventory(args.dxmt_stage.expanduser(), "dxmt", files, budget)
    vkd3d_input = getattr(args, "vkd3d_stage", None)
    vkd3d_root = stage_inventory(vkd3d_input.expanduser(), "vkd3d", files, budget) if vkd3d_input else None
    host_root = stage_inventory(args.host_stage.expanduser(), "host", files, budget)
    loader = args.portable_loader.expanduser().resolve(strict=True)
    fex = args.fex_dll.expanduser().resolve(strict=True)
    if loader.name != "wine-16k-standard" or not loader.is_file():
        raise ValueError("--portable-loader must name the known wine-16k-standard program")
    if fex.name != "libarm64ecfex.dll" or not fex.is_file():
        raise ValueError("--fex-dll must name libarm64ecfex.dll")
    wow64_input = getattr(args, "wow64_fex_dll", None)
    wow64 = wow64_input.expanduser().resolve(strict=True) if wow64_input else None
    i386_directory = "wine/lib/wine/i386-windows/"
    if wow64:
        if wow64.name != "libwow64fex.dll" or not wow64.is_file():
            raise ValueError("--wow64-fex-dll must name libwow64fex.dll")
        for name in ("ntdll.dll", "kernel32.dll", "kernelbase.dll", "user32.dll"):
            if i386_directory + name not in files:
                raise ValueError("WoW64 translator requires the installed i386 Wine stage: " + name)
        files["fex/libwow64fex.dll"] = wow64
    output = validate_output(args, (wine_root, dxmt_root, host_root, loader, fex)
                             + ((wow64,) if wow64 else ())
                             + ((vkd3d_root,) if vkd3d_root else ()))
    for relative in REQUIRED_WINE_FILES:
        if "wine/" + relative not in files:
            raise ValueError("complete installed Wine stage is missing " + relative)
    for relative in ("aarch64-unix/winemetal.so", *("aarch64-windows/" + name for name in DXMT_DLLS)):
        if "dxmt/" + relative not in files:
            raise ValueError("complete DXMT stage is missing " + relative)
    if vkd3d_root:
        for name in VKD3D_STAGE_DLLS:
            if "vkd3d/aarch64-windows/" + name not in files:
                raise ValueError("complete vkd3d stage is missing aarch64-windows/" + name)
    dxmt32 = any(name.startswith("dxmt/i386-windows/") for name in files)
    if dxmt32:
        if not wow64:
            raise ValueError("32-bit DXMT requires a WoW64 translator")
        for name in DXMT_DLLS:
            if "dxmt/i386-windows/" + name not in files:
                raise ValueError("32-bit DXMT stage is missing i386-windows/" + name)
    # Wine searches its installed DLL directory before WINEDLLPATH. Leave
    # these names to the verified DXMT stage so builtin lookup reaches DXMT.
    omitted_graphics = []
    for arch in (("aarch64", "i386") if dxmt32 else ("aarch64",)):
        for name in DXMT_DLLS:
            relative = "wine/lib/wine/" + arch + "-windows/" + name
            if files.pop(relative, None) is not None:
                omitted_graphics.append(relative)
    for name in HOST_DYLIBS:
        if "host/lib/" + name not in files:
            raise ValueError("host stage is missing " + name)
    # Validate the staged core too, even though its loader is replaced by the
    # specific portable build. A host-only build tree is not an installed Wine.
    native_image(files["wine/bin/wine"], executable=True)
    native_image(files["wine/bin/wineserver"], executable=True)
    native_image(loader, executable=True)
    files["wine/bin/wine"] = loader
    files["fex/libarm64ecfex.dll"] = fex
    budget.entry()
    images, components, snapshots, pe_checks, windows_data_checks = {}, [], {}, [], []
    metadata_bytes = 0
    for relative, path in sorted(files.items()):
        budget.check()
        identity = file_identity(path, budget)
        snapshots[relative] = identity.pop("snapshot")
        components.append({"path": relative, **identity})
        parsed = parse_macho(path)
        native_required = (relative.startswith("wine/lib/wine/aarch64-unix/") and relative.endswith(".so")) or (
            relative.startswith("host/lib/") and relative.endswith(".dylib")) or relative == "dxmt/aarch64-unix/winemetal.so"
        if parsed is not None or native_required or relative in ("wine/bin/wine", "wine/bin/wineserver"):
            image = native_image(path, executable=relative in ("wine/bin/wine", "wine/bin/wineserver"))
            metadata_bytes += len(json.dumps(image).encode("utf-8"))
            if metadata_bytes > MAX_JSON_BYTES:
                raise ValueError("Mach-O metadata exceeds its byte limit")
            images[relative] = image
        windows_directory = relative.startswith(("wine/lib/wine/aarch64-windows/", "dxmt/aarch64-windows/", "vkd3d/aarch64-windows/", "vkd3d/i386-windows/", "dxmt/i386-windows/", i386_directory))
        suffix = PurePosixPath(relative).suffix.lower()
        pe_required = relative.startswith("fex/") or windows_directory and suffix in WINDOWS_MODULE_SUFFIXES
        signature = b""
        if windows_directory:
            with path.open("rb") as stream:
                signature = stream.read(4)
        # A type library or theme may be a PE resource carrier rather than raw
        # data. Inspect actual bytes, including PE images with unusual suffixes;
        # known executable/module names must never escape the PE audit either.
        if pe_required or windows_directory and (signature.startswith(b"MZ") or signature == b"PE\0\0"):
            try:
                pe = pe_identity(path, require_dll=suffix in WINDOWS_DLL_MODULE_SUFFIXES)
            except (ValueError, OSError) as error:
                raise ValueError("invalid native Windows image " + relative + ": " + str(error)) from error
            machine = pe["machine"]
            if relative.startswith((i386_directory, "vkd3d/i386-windows/", "dxmt/i386-windows/")):
                accepted = {0x14C}
            elif relative == "fex/libwow64fex.dll":
                accepted = {0xAA64}
            elif relative == "fex/libarm64ecfex.dll" or relative.startswith(("dxmt/aarch64-windows/", "vkd3d/aarch64-windows/")):
                accepted = FEX_PE_MACHINES
            else:
                accepted = NATIVE_PE_MACHINES
            if machine not in accepted:
                raise ValueError("native Windows image has an incompatible or ambiguous architecture")
            pe_checks.append({"image": relative, **pe})
        elif windows_directory:
            windows_data_checks.append({"image": relative, "format": "non-PE-data", "magic": signature.hex(),
                                        "native_architecture_asserted": False})
    dependencies = check_dependencies(images, files, budget)
    minimum_os = max(APP_MINIMUM_OS, *(tuple(image["deployment"]["minimum_os"]) for image in images.values()))
    manifest = {
        "schemaVersion": 1,
        "id": "native-wine-fex-dxmt",
        "name": "Experimental Wine/FEX/DXMT",
        "version": version,
        "architecture": "arm64",
        "minOS": version_text(minimum_os),
        "rosettaRequired": False,
        "wineRelativePath": "wine/bin/wine",
        "wineserverRelativePath": "wine/bin/wineserver",
        "components": components,
        "experimental": True,
        "licenseRelativePaths": [],
        "environment": {
            "WINELOADERNOEXEC": "1", "WINE_GAMEBRIDGE_PORTABLE": "1",
            "DXMT_GAMEBRIDGE_CROSS_PROCESS_TOPLEVEL": "1",
            # Default to logical macOS display resolution (WINE_MAC_RETINA_MODE=0) so
            # games honor the user's macOS "Looks like" display scale (e.g. 2048x1152)
            # instead of doubling it to 4096x2304 in borderless fullscreen. Users can
            # opt into 2x Retina backing pixels with WINE_MAC_RETINA_MODE=1.
            "WINE_MAC_RETINA_MODE": "0",
            # 1) VK_KHR_maintenance7: avoid Wine 11.18 winevulkan thunk corruption on
            #    VkPhysicalDeviceLayeredApiPropertiesListKHR.
            # 2) VK_EXT_custom_border_color & VK_EXT_image_view_min_lod: avoid
            #    KosmicKrisp per-sample shader lowering (cloned texture-sample branch
            #    + extra descriptor loads) that adds ~21% GPU overhead and register
            #    spills on Apple M5; Metal handles D3D12 standard border colors and
            #    baseMipLevel clamping natively in hardware.
            "VKD3D_DISABLE_EXTENSIONS": "VK_KHR_maintenance7,VK_EXT_custom_border_color,VK_EXT_image_view_min_lod",
            # Exact per-executable AppDefaults for DX12 take priority over the wildcard.
            "WINEDLLOVERRIDES": "d3d11=b,n;d3d10core=b;*dxgi=b,n",
        },
        "relativeEnvironment": {
            "WINELOADER": ["wine/bin/wine"], "WINESERVER": ["wine/bin/wineserver"],
            "WINEDLLPATH": ["dxmt", "wine/lib/wine"],
            "DYLD_FALLBACK_LIBRARY_PATH": ["host/lib"],
        },
        "prefixComponents": [
            {"sourcePath": "fex/libarm64ecfex.dll", "targetPath": "drive_c/windows/system32/libarm64ecfex.dll"},
            *({"sourcePath": "dxmt/aarch64-windows/" + name, "targetPath": "drive_c/windows/system32/" + name}
              for name in DXMT_DLLS),
        ],
        "registryEntries": [{"key": r"HKLM\Software\Microsoft\Wow64\amd64", "valueName": None,
                             "value": "libarm64ecfex.dll", "type": "REG_SZ"}],
        "graphicsCapabilities": ["dxmt-d3d11-metal", "dxmt-d3d10-metal"],
    }
    if wow64:
        manifest["prefixComponents"].append({
            "sourcePath": "fex/libwow64fex.dll", "targetPath": "drive_c/windows/system32/libwow64fex.dll"})
        manifest["registryEntries"].append({
            "key": r"HKLM\Software\Microsoft\Wow64\x86", "valueName": None,
            "value": "libwow64fex.dll", "type": "REG_SZ"})
    if dxmt32:
        manifest["prefixComponents"].extend(
            {"sourcePath": "dxmt/i386-windows/" + name, "targetPath": "drive_c/windows/syswow64/" + name}
            for name in DXMT_DLLS)
        manifest["graphicsCapabilities"].extend(["dxmt-d3d10-metal-x86", "dxmt-d3d11-metal-x86"])
    vulkan = has_kosmickrisp(files, components)
    if vulkan:
        # A deployment target alone cannot establish Metal 4 availability.
        # https://docs.mesa3d.org/drivers/kosmickrisp.html
        manifest["minOS"] = version_text(max(minimum_os, (26, 0, 0)))
        manifest["graphicsCapabilities"].append("vulkan-metal")
        manifest["relativeEnvironment"]["VK_DRIVER_FILES"] = [KOSMICKRISP_ICD]
        manifest["environment"]["WINE_VULKAN_MAX_TIMESTAMP_QUERIES"] = "4096"
        manifest["environment"]["MESA_VK_WSI_METAL_OPAQUE"] = "1"
    if vkd3d_root:
        # DXMT stays in WINEDLLPATH as a builtin. The native DXGI belongs to DXVK.
        if vulkan:
            for entry in manifest["prefixComponents"]:
                if entry["sourcePath"] == "dxmt/aarch64-windows/dxgi.dll":
                    entry["sourcePath"] = "vkd3d/aarch64-windows/dxgi.dll"
            for arch, system in (("aarch64", "system32"), ("i386", "syswow64")):
                folder = "vkd3d/" + arch + "-windows/"
                if folder + "d3d8.dll" in files and folder + "d3d9.dll" not in files:
                    raise ValueError("DXVK D3D8 requires the matching D3D9 library")
                for name in LEGACY_DXVK:
                    if folder + name not in files:
                        continue
                    if arch == "i386" and not wow64:
                        raise ValueError("32-bit DXVK requires a WoW64 translator")
                    manifest["prefixComponents"].append({
                        "sourcePath": folder + name, "targetPath": "drive_c/windows/" + system + "/" + name})
                    api = name.split(".")[0]
                    manifest["graphicsCapabilities"].append("dxvk-" + api + "-metal" + ("-x86" if arch == "i386" else ""))
                    clause = ";" + api + "=n,b"
                    if clause not in manifest["environment"]["WINEDLLOVERRIDES"]:
                        manifest["environment"]["WINEDLLOVERRIDES"] += clause
        for name in VKD3D_DLLS:
            manifest["prefixComponents"].append({
                "sourcePath": "vkd3d/aarch64-windows/" + name,
                "targetPath": "drive_c/windows/system32/" + name,
            })
        manifest["environment"]["WINEDLLOVERRIDES"] += ";d3d12,d3d12core=n"
        manifest["environment"]["VKD3D_FEATURE_LEVEL"] = "12_0"
        if "vkd3d/aarch64-windows/libxess.dll" in files:
            manifest["prefixComponents"].append({
                "sourcePath": "vkd3d/aarch64-windows/libxess.dll",
                "targetPath": "drive_c/windows/system32/libxess.dll",
            })
        if vulkan:
            manifest["graphicsCapabilities"].append("vkd3d-d3d12-metal")
    manifest_bytes = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode("utf-8")
    if len(manifest_bytes) > MAX_JSON_BYTES:
        raise ValueError("provider manifest exceeds its byte limit")
    receipt = {
        "recipe": "prepare-native-provider",
        "prepared": False,
        "experimental": True,
        "can_launch": False,
        "shipping_eligible": False,
        "runtime_launched": False,
        "native_runtime_verified": False,
        "coherent_graphics_verified": False,
        "graphics_capabilities_are_unverified_declarations": True,
        "output": str(output),
        "files": len(components), "bytes": budget.bytes,
        "evidence": dict(PENDING_EVIDENCE),
        "compiled_loader_child_path_assumptions": list(LOADER_ASSUMPTIONS),
        "macho_dependency_checks": dependencies,
        "macho_deployment_checks": [{"image": relative, **image["deployment"]} for relative, image in sorted(images.items())],
        "windows_identity_checks": pe_checks,
        "windows_data_checks": windows_data_checks,
        "source_stages": {"wine": str(wine_root), "dxmt": str(dxmt_root), "host": str(host_root)},
        "safe_file_symlinks_materialized": True,
        "omitted_wine_bin_shortcuts": sorted(omitted_shortcuts),
        "omitted_wine_graphics_builtins": sorted(omitted_graphics),
        "wine_builtin_command_policy": "Invoke builtin.exe through wine/bin/wine; installed tools-wrapper shortcuts are omitted.",
        "system_dependency_policy": "/usr/lib and /System/Library imports are delegated to macOS; dynamic dlopen behavior remains unverified.",
    }
    if len(json.dumps(receipt, indent=2).encode("utf-8")) > MAX_JSON_BYTES:
        raise ValueError("package receipt exceeds its byte limit")
    budget.check()
    return {"output": output, "files": files, "manifest": manifest, "manifest_bytes": manifest_bytes,
            "snapshots": snapshots, "receipt": receipt}


def copy_verified(source, destination, component, snapshot, budget):
    budget.file(component["bytes"])
    if source.resolve(strict=True) != source:
        raise ValueError("input artifact became a symlink after inspection")
    current = source.stat()
    if snapshot != (current.st_dev, current.st_ino, current.st_size, current.st_mtime_ns):
        raise ValueError("input artifact changed after inspection")
    destination.parent.mkdir(parents=True, exist_ok=True)
    digest, count = hashlib.sha256(), 0
    descriptor = os.open(source, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    with os.fdopen(descriptor, "rb") as reader, destination.open("xb") as writer:
        opened = os.fstat(reader.fileno())
        if snapshot != (opened.st_dev, opened.st_ino, opened.st_size, opened.st_mtime_ns):
            raise ValueError("input artifact changed before copying")
        while chunk := reader.read(1024 * 1024):
            budget.check()
            count += len(chunk)
            if count > component["bytes"]:
                raise ValueError("input artifact grew during preparation")
            digest.update(chunk)
            writer.write(chunk)
        after = os.fstat(reader.fileno())
    if count != component["bytes"] or digest.hexdigest() != component["sha256"] or snapshot != (
            after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise ValueError("input artifact changed during preparation")
    destination.chmod(0o755 if component["executable"] else 0o644)


def prepare_package(plan, archive=False):
    """Future opt-in copying; reserve output exclusively and publish manifest last."""
    output = plan["output"]
    receipt_path, archive_path = output_paths(output)
    for path in (output, receipt_path, *((archive_path,) if archive else ())):
        if path.exists() or path.is_symlink():
            raise ValueError("package output, receipt, or archive already exists")
    budget = Budget(PREPARATION_TIMEOUT_SECONDS)
    candidate = Path(tempfile.mkdtemp(prefix="." + output.name + "-prepare-", dir=output.parent))
    archive_pending = candidate.with_name(candidate.name + ".tar.gz")
    published = False
    archive_pending_owned = False
    owned_files, owned_directories = [], []
    receipt = dict(plan["receipt"])

    def identity(path):
        value = path.lstat()
        return value.st_dev, value.st_ino

    def publish_file(source, destination):
        # Hard-link creation is exclusive: it never replaces an existing name.
        expected = identity(source)
        os.link(source, destination)
        owned_files.append((destination, expected))

    try:
        components = {item["path"]: item for item in plan["manifest"]["components"]}
        for relative, source in sorted(plan["files"].items()):
            budget.entry()
            copy_verified(source, candidate / relative, components[relative], plan["snapshots"][relative], budget)
        with (candidate / "provider.json").open("xb") as manifest:
            manifest.write(plan["manifest_bytes"])
        if archive:
            # No account data, shell tool, upload, or release publication is involved.
            with archive_pending.open("xb") as archive_stream:
                archive_pending_owned = True
                with tarfile.open(fileobj=archive_stream, mode="w:gz", format=tarfile.PAX_FORMAT) as bundle:
                    for path in sorted(candidate.rglob("*")):
                        budget.check()
                        if path.is_file():
                            info = bundle.gettarinfo(str(path), arcname=path.relative_to(candidate).as_posix())
                            info.uid = info.gid = 0; info.uname = info.gname = ""; info.mtime = 0
                            with path.open("rb") as stream:
                                bundle.addfile(info, stream)
            # Bound and hash the archive separately rather than rereading source files.
            archive_budget = Budget(PREPARATION_TIMEOUT_SECONDS)
            archive_identity = file_identity(archive_pending, archive_budget)
            archive_identity.pop("snapshot")
            receipt.update(archive_path=str(archive_path), archive_sha256=archive_identity["sha256"],
                           archive_bytes=archive_identity["bytes"])
        budget.check()
        # A check followed by plain directory rename could replace a concurrent
        # empty directory. Exclusive mkdir and links protect every output name.
        output.mkdir()
        owned_directories.append((output, identity(output)))
        directories = {str(parent) for relative in plan["files"]
                       for parent in PurePosixPath(relative).parents if str(parent) != "."}
        for relative in sorted(directories, key=lambda value: (len(PurePosixPath(value).parts), value)):
            budget.check()
            directory = output / relative
            directory.mkdir()
            owned_directories.append((directory, identity(directory)))
        for relative in sorted(plan["files"]):
            budget.check()
            publish_file(candidate / relative, output / relative)
        if archive:
            publish_file(archive_pending, archive_path)
        receipt.update(prepared=True, manifest_sha256=hashlib.sha256(plan["manifest_bytes"]).hexdigest(),
                       receipt=str(receipt_path))
        receipt_bytes = (json.dumps(receipt, indent=2, sort_keys=True) + "\n").encode("utf-8")
        if len(receipt_bytes) > MAX_JSON_BYTES:
            raise ValueError("package receipt exceeds its byte limit")
        with receipt_path.open("xb") as stream:
            opened = os.fstat(stream.fileno())
            owned_files.append((receipt_path, (opened.st_dev, opened.st_ino)))
            stream.write(receipt_bytes)
        budget.check()
        publish_file(candidate / "provider.json", output / "provider.json")
        published = True
        return receipt
    finally:
        if not published:
            # Only remove names still referencing files/directories we created.
            # Unrelated files added concurrently cause rmdir to fail and survive.
            for path, expected in reversed(owned_files):
                try:
                    if identity(path) == expected:
                        path.unlink()
                except OSError:
                    pass
            for path, expected in reversed(owned_directories):
                try:
                    if identity(path) == expected:
                        path.rmdir()
                except OSError:
                    pass
        shutil.rmtree(candidate, ignore_errors=True)
        if archive_pending_owned:
            archive_pending.unlink(missing_ok=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="passive inspection (default)")
    mode.add_argument("--prepare", action="store_true", help="explicitly assemble an experimental local package")
    parser.add_argument("--archive", action="store_true", help="also create a local tar.gz; requires --prepare")
    parser.add_argument("--shipping", action="store_true", help="refused until native bridge/runtime acceptance is validated")
    parser.add_argument("--export", action="store_true", help="refused until native bridge/runtime acceptance is validated")
    for name in INPUT_FLAGS:
        parser.add_argument("--" + name.replace("_", "-"), type=Path)
    parser.add_argument("--wow64-fex-dll", type=Path)
    parser.add_argument("--vkd3d-stage", type=Path)
    parser.add_argument("--version", default="experimental-source")
    args = parser.parse_args(argv)
    if args.shipping or args.export:
        parser.error("shipping/export refused: native graphics bridge and runtime acceptance are unvalidated")
    if args.archive and not args.prepare:
        parser.error("--archive requires explicit --prepare")
    missing = ["--" + name.replace("_", "-") for name in INPUT_FLAGS if getattr(args, name) is None]
    if missing:
        if args.prepare:
            parser.error("explicit preparation requires " + ", ".join(missing))
        print(json.dumps({"mode": "dry-run", "prepared": False, "package_available": False,
                          "experimental": True, "can_launch": False, "runtime_launched": False,
                          "missing_inputs": missing, "evidence": PENDING_EVIDENCE,
                          "compiled_loader_child_path_assumptions": LOADER_ASSUMPTIONS}, indent=2))
        return 0
    try:
        plan = inspect_inputs(args)
        if args.prepare:
            result = prepare_package(plan, archive=args.archive)
        else:
            result = {"mode": "dry-run", **plan["receipt"], "manifest": plan["manifest"]}
        print(json.dumps(result, indent=2))
        return 0
    except (OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    sys.exit(main())
