#!/usr/bin/env python3
"""Plan or explicitly build isolated ARM64/macOS 14 host dependencies.

The default is read-only JSON planning. --build uses only four existing pinned
release archives, writes a fresh workspace snapshot, and compiles/installs into
its private stage. It never downloads, launches Wine/Steam/games, runs runtime
probes, or changes the original laboratory. Configure's normal native compiler
feature checks are part of the build, not runtime acceptance.
"""
import sys
sys.dont_write_bytecode = True

import argparse
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
from pathlib import Path, PurePosixPath
import re
import shlex
import shutil
import signal
import subprocess
import tarfile
import tempfile
import time

from native_support import signal_handlers
from process_group import run_bounded

WORKSPACE = Path(__file__).resolve().parents[3]
LIBRARIES = [
    {"name": "gmp-6.3.0", "archive": "gmp-6.3.0.tar.xz",
     "sha256": "a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898",
     "configure": ["--disable-cxx"], "product": "libgmp.10.dylib"},
    {"name": "nettle-4.0", "archive": "nettle-4.0.tar.gz",
     "sha256": "3addbc00da01846b232fb3bc453538ea5468da43033f21bb345cb1e9073f5094",
     "configure": ["--disable-documentation", "--disable-openssl",
                   "--with-lib-path={stage}/lib", "--with-include-path={stage}/include"],
     "product": "libhogweed.7.dylib"},
    {"name": "gnutls-3.8.13", "archive": "gnutls-3.8.13.tar.xz",
     "sha256": "ffed8ec1bf09c2426d4f14aae377de4753b53e537d685e604e99a8b16ca9c97e",
     "configure": ["--disable-doc", "--disable-manpages", "--disable-tests", "--disable-tools",
                   "--disable-cxx", "--without-p11-kit", "--with-included-libtasn1",
                   "--with-included-unistring", "--without-idn", "--without-brotli",
                   "--without-zstd", "--without-tpm", "--without-tpm2", "--disable-nls"],
     "env": {"NETTLE_CFLAGS": "-I{stage}/include", "NETTLE_LIBS": "-L{stage}/lib -lnettle",
             "HOGWEED_CFLAGS": "-I{stage}/include", "HOGWEED_LIBS": "-L{stage}/lib -lhogweed",
             "GMP_CFLAGS": "-I{stage}/include", "GMP_LIBS": "-L{stage}/lib -lgmp"},
     "product": "libgnutls.30.dylib"},
    {"name": "freetype-2.14.3", "archive": "freetype-2.14.3.tar.xz",
     "sha256": "36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f",
     "configure": ["--with-zlib=yes", "--with-bzip2=yes", "--without-png", "--without-harfbuzz",
                   "--without-brotli"], "product": "libfreetype.6.dylib"},
]


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def save(path, value):
    descriptor, name = tempfile.mkstemp(prefix="." + path.name + "-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(json.dumps(value, indent=2) + "\n")
        Path(name).replace(path)
    finally:
        Path(name).unlink(missing_ok=True)


def native_inspector():
    # This module's bounded parser only reads image headers and load commands.
    path = Path(__file__).resolve().with_name("prepare-native-provider.py")
    specification = importlib.util.spec_from_file_location("gamebridge_host_image_inspector", path)
    module = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(module)
    return module


def output_path(requested):
    path = Path(os.path.abspath(requested.expanduser()))
    allowed = WORKSPACE / "GameBridge/.build-artifacts"
    if not path.is_relative_to(allowed) or path == allowed:
        raise ValueError("Host build output must be a dedicated workspace .build-artifacts directory")
    if any(ancestor.is_symlink() for ancestor in (path, *path.parents)):
        raise ValueError("Host build output may not traverse symlinks")
    if any(character.isspace() for character in str(path)):
        raise ValueError("Host build output must not contain whitespace; libtool requires a space-free path")
    return path


def plan(args):
    output = output_path(args.output_dir)
    return {"recipe": "build-native-host", "output": str(output),
            "inputLab": str(args.input_lab.expanduser()), "stage": str(output / "stage/host"),
            "executed": args.build, "workers": args.workers, "architecture": "arm64",
            "minimumMacOS": "14.0", "launchesRuntime": False, "launchesSteamOrGames": False,
            "runtimeAccepted": False, "sourceClosureVerified": False, "downloads": False,
            "publishes": False, "libraries": LIBRARIES,
            "phases": ["snapshot/checksum pinned local archives", "extract confined sources",
                       "configure/build/install dependencies", "inspect every staged Mach-O dylib"]}


def extract_archive(archive, destination, expected_root):
    """The pinned release archives contain only directories and ordinary files."""
    with tarfile.open(archive) as bundle:
        members = bundle.getmembers()
        if len(members) > 20000 or sum(member.size for member in members) > 1024 ** 3:
            raise ValueError("Host source archive exceeds the extraction limit")
        names = set()
        for member in members:
            path = PurePosixPath(member.name)
            if (path.is_absolute() or ".." in path.parts or not path.parts
                    or path.parts[0] != expected_root or not (member.isfile() or member.isdir())
                    or member.issparse() or member.size < 0 or path in names):
                raise ValueError("Unsafe or duplicate host source archive member: " + member.name)
            names.add(path)
        for member in members:
            target = destination / member.name
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with bundle.extractfile(member) as source, target.open("xb") as output:
                    shutil.copyfileobj(source, output)
                target.chmod(member.mode & 0o755)
                # Keep the release's Autotools input/output ordering.
                os.utime(target, (member.mtime, member.mtime))


class HostBuild:
    def __init__(self, args):
        self.args = args
        self.specification = plan(args)
        self.root = Path(self.specification["output"])
        self.stage = self.root / "stage/host"
        self.owns_output = False
        self.state = dict(self.specification, state="running", complete=False,
                          activePhase=None, steps=[], startedAtUTC=datetime.now(timezone.utc).isoformat())
        self.controlled_environment = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C",
            "CONFIG_SITE": "/dev/null", "GAMEBRIDGE_SAFE_MODE": "1", "PYTHONDONTWRITEBYTECODE": "1",
            "TMPDIR": str(self.root / "tmp"), "CLANG_MODULE_CACHE_PATH": str(self.root / "modules"),
            "CCACHE_DISABLE": "1", "XCRUN_CACHE_DISABLED": "1"}

    def record(self):
        save(self.root / "build-state.json", self.state)

    def run(self, name, command, *, cwd=None, environment=None, timeout=600, capture=False):
        log = self.root / "logs" / (name + ".log")
        step = {"name": name, "argv": list(map(str, command)), "cwd": str(cwd or self.root),
                "log": str(log), "state": "running"}
        self.state["activePhase"] = name
        self.state["steps"].append(step)
        self.record()
        print(f"[native host] {name}: {log}", flush=True)
        started = time.monotonic()
        try:
            with log.open("w") as stream:
                options = {"capture_output": True, "text": True} if capture else {
                    "stdout": stream, "stderr": subprocess.STDOUT}
                completed = run_bounded(step["argv"], cwd=cwd or self.root,
                    env=environment or self.controlled_environment, stdin=subprocess.DEVNULL,
                    timeout=timeout, termination_grace=3, check=True, **options)
                if capture:
                    stream.write(completed.stdout)
                    stream.write(completed.stderr)
            step.update(state="passed", exitCode=0)
            return completed
        except BaseException as error:
            if capture:
                with log.open("a") as stream:
                    for output in (getattr(error, "output", None), getattr(error, "stderr", None)):
                        if output:
                            stream.write(output.decode(errors="replace") if isinstance(output, bytes) else output)
            exit_code = 130 if isinstance(error, KeyboardInterrupt) else (
                error.code if isinstance(error, SystemExit) and isinstance(error.code, int)
                else getattr(error, "returncode", 1))
            step.update(state="cancelled" if isinstance(error, (SystemExit, KeyboardInterrupt)) else "failed",
                        error=str(error), exitCode=exit_code)
            raise
        finally:
            step["seconds"] = round(time.monotonic() - started, 3)
            self.record()

    def snapshot(self):
        if self.root.exists():
            raise ValueError("Choose a new host build output; existing snapshots are preserved")
        lab = self.args.input_lab.expanduser().resolve()
        if self.root.is_relative_to(lab) or lab.is_relative_to(self.root):
            raise ValueError("Host output may not overlap its read-only input laboratory")
        self.root.parent.mkdir(parents=True, exist_ok=True)
        self.root.mkdir()
        self.owns_output = True
        for name in ("sources", "build", "stage/host", "logs", "archives", "tmp", "modules", "tools"):
            (self.root / name).mkdir(parents=True, exist_ok=True)
        self.record()
        self.state["archives"] = []
        for library in LIBRARIES:
            source = lab / "downloads/host" / library["archive"]
            destination = self.root / "archives" / library["archive"]
            if not source.is_file() or source.stat().st_size > 64 * 1024 ** 2:
                raise ValueError("Missing or oversized pinned host archive: " + str(source))
            shutil.copyfile(source, destination)
            actual = sha256(destination)
            if actual != library["sha256"]:
                raise ValueError(library["archive"] + " does not match its pinned checksum")
            self.state["archives"].append({"name": library["archive"], "sha256": actual})
            self.record()
        for library in LIBRARIES:
            extract_archive(self.root / "archives" / library["archive"], self.root / "sources", library["name"])

    def environment(self, sdk):
        target = ["-arch", "arm64", "-isysroot", str(sdk), "-mmacosx-version-min=14.0"]
        flags = shlex.join(target)
        tools = self.root / "tools"
        # Even libtool's compiler-specific link commands receive the target flags.
        for name, compiler in (("clang", "/usr/bin/clang"), ("clang++", "/usr/bin/clang++")):
            wrapper = tools / name
            wrapper.write_text("#!/bin/sh\nexec " + shlex.join([compiler, *target]) + ' "$@"\n')
            wrapper.chmod(0o755)
        stub = tools / "pkg-config"
        stub.write_text('#!/bin/sh\ncase "$1" in --version) echo 0.29.2 ;; --atleast-pkgconfig-version*) exit 0 ;; *) exit 1 ;; esac\n')
        stub.chmod(0o755)
        environment = dict(self.controlled_environment,
            CC=str(tools / "clang"), CXX=str(tools / "clang++"), CCAS=shlex.join([str(tools / "clang"), "-c"]),
            CFLAGS="-O2 " + flags, CXXFLAGS="-O2 " + flags, CCASFLAGS=flags,
            CPPFLAGS=flags + " " + shlex.join(["-I" + str(self.stage / "include")]),
            LDFLAGS=flags + " " + shlex.join(["-L" + str(self.stage / "lib")]),
            MACOSX_DEPLOYMENT_TARGET="14.0", SDKROOT=str(sdk), PKG_CONFIG=str(stub),
            # Upstream libtool's conservative BSD fallback. Its sysctl query
            # can be denied in a sandbox and otherwise leaves an empty limit.
            lt_cv_sys_max_cmd_len="65536",
            MAKEFLAGS=f"-j{self.args.workers}")
        self.state["sdk"] = str(sdk)
        self.state["buildEnvironment"] = environment
        self.record()
        return environment

    def compile(self):
        sdk = Path(self.run("sdk", ["/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", "--show-sdk-path"],
                            timeout=30, capture=True).stdout.strip())
        if not sdk.is_dir():
            raise ValueError("xcrun did not return an existing macOS SDK")
        environment = self.environment(sdk)
        common = [f"--prefix={self.stage}", "--host=aarch64-apple-darwin", "--enable-shared", "--disable-static"]
        for library in LIBRARIES:
            name = library["name"]
            build = self.root / "build" / name
            build.mkdir()
            step_environment = dict(environment, **{
                key: value.format(stage=self.stage) for key, value in library.get("env", {}).items()})
            configure = [argument.format(stage=self.stage) for argument in library["configure"]]
            self.run(name + "-configure", [self.root / "sources" / name / "configure", *common, *configure],
                     cwd=build, environment=step_environment, timeout=1200)
            self.run(name + "-build", ["/usr/bin/make", f"-j{self.args.workers}"],
                     cwd=build, environment=step_environment, timeout=3600)
            self.run(name + "-install", ["/usr/bin/make", "install"],
                     cwd=build, environment=step_environment, timeout=600)

    def inspect_products(self):
        directory = self.stage / "lib"
        for library in LIBRARIES:
            if not (directory / library["product"]).is_file():
                raise ValueError("Missing new host product: " + library["product"])
        images = set()
        for alias in directory.glob("*.dylib"):
            image = alias.resolve(strict=True)
            if not image.is_relative_to(directory) or not image.is_file():
                raise ValueError("Host dylib alias escapes its stage: " + str(alias))
            images.add(image)
        if not any(image.name.startswith("libnettle.") for image in images):
            raise ValueError("The new Nettle stage is missing libnettle")
        inspector = native_inspector()
        self.state["images"] = []
        for index, image in enumerate(sorted(images)):
            label = f"image-{index}-{image.name}"
            parsed = inspector.parse_macho(image)
            if not parsed or len(parsed["slices"]) != 1:
                raise ValueError("Host product is not a single-slice native dylib")
            native = parsed["slices"][0]
            if (native["header_bits"] != 64 or native["cpu_type"] != inspector.ARM64
                    or native["file_type"] != 6 or not native["deployment"]
                    or native["deployment"]["minimum_os"] != [14, 0, 0]
                    or native["deployment"]["platform"] != 1 or native["dyld_environment"]):
                raise ValueError("Host product is not a verified ARM64/macOS 14.0 dylib")
            architecture = self.run(label + "-architecture", ["/usr/bin/lipo", "-archs", image],
                                    timeout=30, capture=True).stdout.strip()
            if architecture != "arm64":
                raise ValueError("Host dylib must contain only ARM64: " + str(image))
            commands = self.run(label + "-load-commands", ["/usr/bin/otool", "-l", image],
                                timeout=30, capture=True).stdout
            minimums = re.findall(r"^\s*minos\s+([0-9.]+)\s*$", commands, re.MULTILINE)
            if not minimums:
                minimums = re.findall(r"^\s*version\s+([0-9.]+)\s*$", commands, re.MULTILINE)
            if len(minimums) != 1 or tuple(map(int, minimums[0].split("."))) not in ((14, 0), (14, 0, 0)):
                raise ValueError("Host dylib lacks a verified macOS 14.0 deployment target: " + str(image))
            if "LC_DYLD_ENVIRONMENT" in commands:
                raise ValueError("Host dylib embeds a dynamic-loader environment")
            identity = self.run(label + "-install-name", ["/usr/bin/otool", "-D", image],
                                timeout=30, capture=True).stdout.splitlines()[1:]
            if (len(identity) != 1 or identity[0].strip() != native["install_id"]
                    or not Path(identity[0].strip()).is_absolute()
                    or not Path(identity[0].strip()).is_relative_to(directory)
                    or Path(identity[0].strip()).resolve(strict=True) != image):
                raise ValueError("Host dylib install identity does not resolve to its new stage")
            links = self.run(label + "-dependencies", ["/usr/bin/otool", "-L", image],
                             timeout=30, capture=True).stdout.splitlines()[1:]
            dependencies = [line.strip().split(" (", 1)[0] for line in links]
            if dependencies != [native["install_id"], *native["dependencies"]]:
                raise ValueError("otool dependencies disagree with bounded Mach-O inspection")
            for dependency in dependencies:
                if inspector.system_path(dependency):
                    continue
                path = Path(dependency)
                if not path.is_absolute() or not path.is_relative_to(directory) or path.resolve(strict=True) not in images:
                    raise ValueError("Host dylib dependency escapes its new stage: " + dependency)
            self.state["images"].append({"path": str(image), "sha256": sha256(image), "architecture": architecture,
                "minimumMacOS": minimums[0], "installID": identity[0].strip(), "dependencies": dependencies})
            self.record()
        self.state["deploymentVerified"] = True

    def execute(self):
        def stop(signum, frame):
            if signum == signal.SIGINT:
                raise KeyboardInterrupt
            raise SystemExit(128 + signum)
        with signal_handlers(stop):
            try:
                self.snapshot()
                self.compile()
                self.inspect_products()
                self.state.update(state="built", complete=True)
            except BaseException as error:
                self.state.update(state="cancelled" if isinstance(error, (SystemExit, KeyboardInterrupt)) else "failed",
                                  complete=False, error=str(error))
                raise
            finally:
                if self.owns_output:
                    self.state.update(activePhase=None, finishedAtUTC=datetime.now(timezone.utc).isoformat())
                    self.record()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", action="store_true", help="Explicitly compile/install only in a fresh private stage")
    parser.add_argument("--input-lab", type=Path, default=WORKSPACE / "work/gamebridge-wine-fex")
    parser.add_argument("--output-dir", type=Path, default=WORKSPACE / "GameBridge/.build-artifacts/native-host-build")
    parser.add_argument("--workers", type=int, choices=range(1, 9), default=4)
    args = parser.parse_args(argv)
    if not args.build:
        print(json.dumps(plan(args), indent=2))
        return 0
    build = HostBuild(args)
    build.execute()
    print(json.dumps({"complete": True, "stage": str(build.stage), "receipt": str(build.root / "build-state.json")}, indent=2))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("Host compilation cancelled; owned compiler groups cleaned up.", file=sys.stderr)
        sys.exit(130)
    except (ValueError, OSError, subprocess.SubprocessError, tarfile.TarError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
