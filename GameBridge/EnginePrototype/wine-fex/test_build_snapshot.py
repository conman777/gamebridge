"""Native build ownership and resume seals using disposable files, never engines."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import build_snapshot
from build_snapshot import OutputLock, seal_paths, tree_digest, verify_seals


class BuildSnapshotTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="gamebridge-build-seals-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()

    def source(self, name="source"):
        root = self.root / name
        root.mkdir()
        (root / "configure").write_bytes(b"synthetic build source\n")
        (root / "configure").chmod(0o755)
        (root / "include").mkdir()
        (root / "include/header.h").write_bytes(b"#define FIXTURE 1\n")
        return root

    def test_digest_is_independent_of_creation_order_and_root_location(self):
        first = self.source("first")
        second = self.root / "second"
        second.mkdir()
        (second / "include").mkdir()
        (second / "include/header.h").write_bytes(b"#define FIXTURE 1\n")
        (second / "configure").write_bytes(b"synthetic build source\n")
        (second / "configure").chmod(0o755)
        self.assertEqual(tree_digest(first), tree_digest(second))

    def test_file_contents_and_executable_mode_change_identity(self):
        source = self.source()
        original = tree_digest(source)
        (source / "configure").write_bytes(b"different source\n")
        changed = tree_digest(source)
        self.assertNotEqual(original, changed)
        (source / "configure").chmod(0o644)
        self.assertNotEqual(changed, tree_digest(source))

    def test_git_and_python_cache_changes_are_ignored_at_every_depth(self):
        source = self.source()
        original = tree_digest(source)
        for directory in (source / ".git", source / "include/__pycache__"):
            directory.mkdir()
            (directory / "cache").write_bytes(b"ignored fixture metadata")
        self.assertEqual(tree_digest(source), original)
        (source / ".git/cache").write_bytes(b"different ignored metadata")
        self.assertEqual(tree_digest(source), original)

    def test_internal_links_bind_literal_target_and_target_content(self):
        source = self.source()
        link = source / "alias"
        link.symlink_to("configure")
        original = tree_digest(source)
        link.unlink()
        link.symlink_to("./configure")
        self.assertNotEqual(tree_digest(source), original)
        original = tree_digest(source)
        (source / "configure").write_bytes(b"changed target")
        self.assertNotEqual(tree_digest(source), original)

    def test_escaping_links_rejected_without_modifying_targets(self):
        source, external = self.source(), self.source("external")
        before = (external / "configure").read_bytes()
        for target in (external, external / "configure"):
            link = source / "escape"
            link.symlink_to(target)
            with self.assertRaisesRegex(ValueError, "escapes"):
                tree_digest(source)
            link.unlink()
        self.assertEqual((external / "configure").read_bytes(), before)

    def test_link_to_excluded_metadata_and_cycle_are_rejected(self):
        source = self.source()
        (source / ".git").mkdir()
        (source / ".git/hook").write_bytes(b"not source")
        (source / "escape").symlink_to(".git/hook")
        with self.assertRaisesRegex(ValueError, "excluded"):
            tree_digest(source)
        (source / "escape").unlink()
        (source / "first").symlink_to("second")
        (source / "second").symlink_to("first")
        with self.assertRaisesRegex(ValueError, "cyclic"):
            tree_digest(source)

    def test_special_file_rejected_without_opening_it(self):
        source = self.source()
        os.mkfifo(source / "must-not-block")
        with self.assertRaisesRegex(ValueError, "special file"):
            tree_digest(source)

    def test_late_mutation_of_previously_hashed_file_is_rejected(self):
        source = self.source()
        original = build_snapshot._file_digest
        def mutate_earlier(path, attributes, budget):
            if path.name == "header.h":
                (source / "configure").write_bytes(b"changed after its own hash")
            return original(path, attributes, budget)
        with patch.object(build_snapshot, "_file_digest", side_effect=mutate_earlier):
            with self.assertRaisesRegex(ValueError, "changed before hashing completed"):
                tree_digest(source)

    def test_replaced_directory_is_rejected_before_foreign_listing(self):
        source, external = self.source(), self.source("external")
        original_hash, original_scan = build_snapshot._file_digest, os.scandir
        outside = []
        def replace_parent(path, attributes, budget):
            result = original_hash(path, attributes, budget)
            if path.name == "header.h":
                (source / "include").rename(source / "preserved-include")
                (source / "include").symlink_to(external, target_is_directory=True)
            return result
        def observe_scan(path):
            if isinstance(path, (str, Path)) and Path(path).resolve() == external:
                outside.append(str(path))
            return original_scan(path)
        with patch.object(build_snapshot, "_file_digest", side_effect=replace_parent), \
                patch.object(build_snapshot.os, "scandir", side_effect=observe_scan):
            with self.assertRaisesRegex(ValueError, "directory changed"):
                tree_digest(source)
        self.assertEqual(outside, [])

    def test_phase_seal_roundtrip_detects_modified_and_missing_artifacts(self):
        output = self.source("output")
        sealed = json.loads(json.dumps(seal_paths(output, ["configure", "include"])))
        verify_seals(output, sealed)
        (output / "include/header.h").write_bytes(b"changed after passing phase")
        with self.assertRaisesRegex(ValueError, "changed after"):
            verify_seals(output, sealed)
        (output / "include/header.h").write_bytes(b"#define FIXTURE 1\n")
        (output / "configure").unlink()
        with self.assertRaises(FileNotFoundError):
            verify_seals(output, sealed)

    def test_phase_seals_reject_unsealed_future_or_traversing_receipts(self):
        output = self.source("output")
        receipts = ({}, {"schemaVersion": 2, "artifacts": {}}, {"schemaVersion": True, "artifacts": {}},
                    {"schemaVersion": 1, "artifacts": {}},
                    {"schemaVersion": 1, "artifacts": {"configure": "not a hash"}},
                    {"schemaVersion": 1, "artifacts": {"../external": "0" * 64}})
        for receipt in receipts:
            with self.subTest(receipt=receipt), self.assertRaises(ValueError):
                verify_seals(output, receipt)
        for paths in ([], ["configure", "configure"], ["/absolute"], ["include/../configure"]):
            with self.subTest(paths=paths), self.assertRaises(ValueError):
                seal_paths(output, paths)

    def test_scoped_file_alias_seals_target_bytes_and_rejects_escape(self):
        output = self.source("output")
        (output / "alias").symlink_to("configure")
        sealed = seal_paths(output, ["alias"])
        verify_seals(output, sealed)
        (output / "configure").write_bytes(b"changed target")
        with self.assertRaisesRegex(ValueError, "changed after"):
            verify_seals(output, sealed)
        (output / "alias").unlink()
        (output / "alias").symlink_to(self.source("external") / "configure")
        with self.assertRaisesRegex(ValueError, "escapes"):
            seal_paths(output, ["alias"])

    def test_exclusive_lock_binds_new_root_and_reacquires_after_release(self):
        output = self.root / "output"
        with OutputLock(output) as first:
            self.assertFalse(first.check())
            output.mkdir()
            self.assertTrue(first.check())
            with self.assertRaisesRegex(ValueError, "already owns"):
                OutputLock(output).acquire()
            (output / "preserved").write_bytes(b"owned output")
        with OutputLock(output) as second:
            self.assertTrue(second.check())
        self.assertEqual((output / "preserved").read_bytes(), b"owned output")

    def test_lock_rejects_root_or_parent_alias_preserving_old_inputs(self):
        old = self.source("old-inputs")
        (self.root / "output").symlink_to(old, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symlink"):
            OutputLock(self.root / "output")
        (self.root / "parent-alias").symlink_to(old, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symlink"):
            OutputLock(self.root / "parent-alias/new-output")
        self.assertEqual((old / "configure").read_bytes(), b"synthetic build source\n")
        self.assertFalse((old / "new-output").exists())

    def test_lock_file_alias_rejected_without_replacing_it(self):
        output, foreign = self.root / "output", self.root / "foreign"
        foreign.write_bytes(b"preserve this file")
        lock = OutputLock(output)
        lock.path.symlink_to(foreign)
        with self.assertRaises(OSError):
            lock.acquire()
        self.assertTrue(lock.path.is_symlink())
        self.assertEqual(foreign.read_bytes(), b"preserve this file")

    def test_parent_swap_during_lock_open_never_creates_external_lock(self):
        parent, external = self.root / "parent", self.root / "external"
        parent.mkdir(); external.mkdir()
        lock = OutputLock(parent / "output")
        original = os.open
        def redirect_parent(path, flags, *args, **kwargs):
            if flags & os.O_CREAT and Path(path).name == lock.path.name:
                parent.rename(self.root / "preserved-parent")
                parent.symlink_to(external, target_is_directory=True)
            return original(path, flags, *args, **kwargs)
        with patch.object(build_snapshot.os, "open", side_effect=redirect_parent):
            with self.assertRaisesRegex(ValueError, "symlink"):
                lock.acquire()
        self.assertFalse((external / lock.path.name).exists())

    def test_root_and_lock_replacement_detected_without_cleanup_deletion(self):
        output = self.source("output")
        with OutputLock(output) as lock:
            old = self.root / "preserved-old"
            output.rename(old)
            output.mkdir()
            with self.assertRaisesRegex(ValueError, "replaced"):
                lock.check()
            self.assertEqual((old / "configure").read_bytes(), b"synthetic build source\n")
        with OutputLock(output) as lock:
            saved_lock = self.root / "preserved-lock"
            lock.path.rename(saved_lock)
            lock.path.write_bytes(b"new lock inode")
            with self.assertRaisesRegex(ValueError, "lock was replaced"):
                lock.check()
            self.assertTrue(saved_lock.exists())
        self.assertTrue(output.exists())


if __name__ == "__main__":
    unittest.main()
