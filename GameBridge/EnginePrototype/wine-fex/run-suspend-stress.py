"""Run suspend-stress.exe under a provider in an isolated cloned prefix.

Build the fixture first:
  x86_64-w64-mingw32-clang -O2 -o suspend-stress.exe suspend-stress.c -lws2_32
usage: run-suspend-stress.py PROVIDER_DIR ROOT ITERATIONS [TIMEOUT] [suspend|nosuspend] [WORKERS]
WORKERS: y/q = x64 ntdll stubs (int 0x2e path), Y/Q = kernel32 syscalls, H = ws2_32 unix call.
Regression for the dispatcher-entry suspend race: ITERATIONS=200000 suspend YYQQ (and HHHH)."""
import json, pathlib, shutil, subprocess, sys, time

here = pathlib.Path(__file__).resolve().parent
provider, root = (pathlib.Path(p).resolve() for p in sys.argv[1:3])
iterations = sys.argv[3]
extra = sys.argv[5:]
timeout = float(sys.argv[4]) if len(sys.argv) > 4 else 600
template = (here.parents[1] / ".build-artifacts/native-verification/provider-wow64-work/verified/prefix")
manifest = json.loads((provider / "provider.json").read_text())
root.mkdir(parents=True, exist_ok=True)
for sub in ("tmp", "home", "cache"):
    (root / sub).mkdir(exist_ok=True)
if not (root / "prefix").exists():
    subprocess.run(["/bin/cp", "-cR", str(template), str(root / "prefix")], check=True)
# The prefix carries copies of some provider files (e.g. the FEX DLLs); test those, not the template's.
for item in manifest.get("prefixComponents", []):
    shutil.copy2(provider / item["sourcePath"], root / "prefix" / item["targetPath"])
env = dict(PATH="/usr/bin:/bin", HOME=str(root / "home"), XDG_CACHE_HOME=str(root / "cache"),
           WINEPREFIX=str(root / "prefix"), WINEDEBUG="-all,err+all", TMPDIR=str(root / "tmp"))
env.update(manifest["environment"])
env.update({k: ":".join(str(provider / p) for p in v) for k, v in manifest["relativeEnvironment"].items()})
# Print crashes to the log instead of opening a crash dialog.
subprocess.run([env["WINELOADER"], "reg", "add", r"HKCU\Software\Wine\WineDbg", "/v", "ShowCrashDialog",
                "/t", "REG_DWORD", "/d", "0", "/f"], env=env, capture_output=True, timeout=120)
exe = root / "suspend-stress.exe"
shutil.copy2(here / "suspend-stress.exe", exe)
log = root / "suspend-stress.log"
start = time.monotonic()
with log.open("w") as stream:
    proc = subprocess.Popen([env["WINELOADER"], str(exe), iterations, *extra], cwd=root, env=env,
                            stdout=stream, stderr=stream, start_new_session=True)
    try:
        code = proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        proc.kill()
        code = "timeout"
    finally:
        subprocess.run([env["WINESERVER"], "-k"], env=env, timeout=20)
        subprocess.run([env["WINESERVER"], "-w"], env=env, timeout=30)
text = log.read_text(errors="replace")
print(json.dumps({"exit": code, "seconds": round(time.monotonic() - start, 1),
                  "pass": "SUSPEND_STRESS_PASS" in text,
                  "unhandled": [l for l in text.splitlines() if "Unhandled" in l][:5],
                  "progress": [l for l in text.splitlines() if l.startswith("SUSPEND_STRESS")][-3:]}))
