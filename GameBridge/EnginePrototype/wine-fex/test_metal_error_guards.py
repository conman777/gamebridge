import pathlib
import re
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parents[3]
WINE_FEX_DIR = pathlib.Path(__file__).resolve().parent
PASSTIME_BRIDGE = (
    REPO_ROOT
    / "GameBridge/.build-artifacts/native-verification/mesa-kosmickrisp-src-passtime/src/kosmickrisp/bridge"
)

# Apple Metal's new*WithDescriptor:error: methods (e.g. newCounterHeapWithDescriptor:error:,
# newResidencySetWithDescriptor:error:) can dereference a NULL error pointer inside Apple's
# AGX driver when object creation fails, crashing the process instead of returning nil.
NULL_METAL_ERROR_RE = re.compile(
    r"\bnew[A-Za-z0-9_]*WithDescriptor\s*:[^\n;]*?\berror\s*:\s*(?:nil|NULL|0)\b"
)


def find_null_metal_error_calls(source_text: str) -> list[tuple[int, str]]:
    """Return (1-based line number, matching line) for forbidden error:nil/NULL calls."""
    hits: list[tuple[int, str]] = []
    for idx, line in enumerate(source_text.splitlines(), start=1):
        # In unified diffs, only check added/context lines (ignore removed '-' lines).
        if line.startswith("-") and not line.startswith("---"):
            continue
        if NULL_METAL_ERROR_RE.search(line):
            hits.append((idx, line.strip()))
    return hits


class MetalErrorGuardTests(unittest.TestCase):
    def test_detector_catches_known_bad_patterns(self) -> None:
        bad = """
        id h = [device newCounterHeapWithDescriptor:d error:NULL];
        id r = [dev newResidencySetWithDescriptor:rsd error:nil];
        id a = [dev newArgumentTableWithDescriptor:desc error:0];
        """
        hits = find_null_metal_error_calls(bad)
        self.assertEqual(len(hits), 3)

    def test_detector_allows_error_pointer_and_removed_diff_lines(self) -> None:
        good = (
            "NSError *err = nil;\n"
            "id h = [device newCounterHeapWithDescriptor:d error:&err];\n"
            "-id old = [device newCounterHeapWithDescriptor:d error:NULL];\n"
        )
        self.assertEqual(find_null_metal_error_calls(good), [])

    def test_gamebridge_metal_bridge_files_never_pass_null_error(self) -> None:
        targets: list[pathlib.Path] = []
        targets.extend(sorted((WINE_FEX_DIR / "metalfx-xess").glob("*.m")))
        targets.extend(sorted((WINE_FEX_DIR / "patches").glob("mesa-kosmickrisp-*.patch")))
        if PASSTIME_BRIDGE.is_dir():
            targets.extend(sorted(PASSTIME_BRIDGE.glob("gb_*.m")))
            mfx = PASSTIME_BRIDGE / "mtl_metalfx.m"
            if mfx.is_file():
                targets.append(mfx)

        self.assertTrue(targets, "Expected at least one Metal bridge source or patch to audit")
        violations: list[str] = []
        for path in targets:
            for lineno, line in find_null_metal_error_calls(path.read_text(errors="ignore")):
                violations.append(f"{path}:{lineno}: {line}")
        self.assertEqual(
            violations,
            [],
            "Metal new*WithDescriptor:error: must pass &NSError* instead of nil/NULL:\n"
            + "\n".join(violations),
        )


if __name__ == "__main__":
    unittest.main()
