"""Confined, content-bound snapshots and exclusive ownership for native builds.

These helpers inspect local files only. They never execute compiler/runtime
commands, modify an input tree, replace a lock, or delete a build snapshot.
"""
from contextlib import AbstractContextManager
import fcntl
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import stat

EXCLUDED = frozenset((".git", "__pycache__"))
MAX_ENTRIES = 500_000
MAX_FILE_BYTES = 2 * 1024 * 1024 * 1024
MAX_TOTAL_BYTES = 32 * 1024 * 1024 * 1024
SEAL_VERSION = 1


def _identity(value):
    return value.st_dev, value.st_ino


def _plain_output(path):
    path = Path(os.path.abspath(os.path.expanduser(path)))
    for entry in (path, *path.parents):
        try:
            attributes = entry.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(attributes.st_mode):
            raise ValueError("Build ownership path may not traverse a symlink: " + str(entry))
        if not stat.S_ISDIR(attributes.st_mode):
            raise ValueError("Build ownership path must contain only directories: " + str(entry))
    if path == path.parent:
        raise ValueError("Build ownership requires a dedicated output directory")
    return path


def _parent_directory(path):
    """Open/create absolute directory components without following redirects."""
    descriptor = os.open(path.anchor, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        for component in path.parts[1:]:
            try:
                child = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=descriptor)
            except FileNotFoundError:
                try:
                    os.mkdir(component, dir_fd=descriptor)
                except FileExistsError:
                    pass
                child = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=descriptor)
            os.close(descriptor)
            descriptor = child
        return descriptor
    except BaseException:
        os.close(descriptor)
        raise


class OutputLock(AbstractContextManager):
    """Lock a dedicated sibling file without replacing existing filesystem nodes.

    Acquire before snapshot/resume. Call check() before each phase/write. An
    initially absent root is bound when check() first observes its creation;
    later root, parent or lock replacement is rejected. Release never removes
    the lock or any output/input files.
    """
    def __init__(self, root):
        self.root = _plain_output(root)
        self.path = self.root.with_name("." + self.root.name + ".native-build.lock")
        self._descriptor = None
        self._parent_descriptor = None
        self._parent_identity = None
        self._root_identity = None
        self._lock_identity = None

    def acquire(self):
        if self._descriptor is not None:
            raise ValueError("Build ownership lock is already held by this instance")
        _plain_output(self.root)
        parent = _parent_directory(self.root.parent)
        descriptor = None
        try:
            _plain_output(self.root)
            self._parent_identity = _identity(self.root.parent.lstat())
            if _identity(os.fstat(parent)) != self._parent_identity:
                raise ValueError("Build output parent changed while acquiring ownership")
            flags = os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK
            descriptor = os.open(self.path.name, flags, 0o600, dir_fd=parent)
            attributes = os.fstat(descriptor)
            if not stat.S_ISREG(attributes.st_mode):
                raise ValueError("Build ownership lock must be a regular file")
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as error:
                raise ValueError("Another native build already owns this output") from error
            self._descriptor = descriptor
            self._parent_descriptor = parent
            self._lock_identity = _identity(attributes)
            self.check()
        except BaseException:
            self._descriptor = None
            self._parent_descriptor = None
            if descriptor is not None:
                os.close(descriptor)
            os.close(parent)
            raise
        return self

    def check(self):
        if self._descriptor is None:
            raise ValueError("Build output is not locked")
        _plain_output(self.root)
        if (_identity(self.root.parent.lstat()) != self._parent_identity
                or _identity(os.fstat(self._parent_descriptor)) != self._parent_identity):
            raise ValueError("Build output parent was replaced after ownership was acquired")
        lock_attributes = self.path.lstat()
        if not stat.S_ISREG(lock_attributes.st_mode) or _identity(lock_attributes) != self._lock_identity:
            raise ValueError("Build ownership lock was replaced")
        try:
            root_attributes = self.root.lstat()
        except FileNotFoundError:
            if self._root_identity is not None:
                raise ValueError("Owned build output was removed")
            return False
        current = _identity(root_attributes)
        if self._root_identity is None:
            self._root_identity = current
        elif current != self._root_identity:
            raise ValueError("Owned build output was replaced")
        return True

    def release(self):
        for name in ("_descriptor", "_parent_descriptor"):
            descriptor = getattr(self, name)
            if descriptor is not None:
                setattr(self, name, None)
                os.close(descriptor)

    def __enter__(self):
        return self.acquire()

    def __exit__(self, *error):
        self.release()
        return False


class _Budget:
    def __init__(self):
        self.entries = 0
        self.bytes = 0

    def entry(self):
        self.entries += 1
        if self.entries > MAX_ENTRIES:
            raise ValueError("Build snapshot inventory exceeds its entry limit")

    def file(self, size):
        if size < 0 or size > MAX_FILE_BYTES:
            raise ValueError("Build snapshot file exceeds its byte limit")
        self.bytes += size
        if self.bytes > MAX_TOTAL_BYTES:
            raise ValueError("Build snapshot inventory exceeds its total byte limit")


def _record(digest, value):
    encoded = json.dumps(value, ensure_ascii=True, separators=(",", ":")).encode("ascii")
    digest.update(len(encoded).to_bytes(8, "big"))
    digest.update(encoded)


def _signature(value):
    return _identity(value), value.st_size, value.st_mode, value.st_mtime_ns, value.st_ctime_ns


def _file_digest(path, attributes, budget):
    budget.file(attributes.st_size)
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        opened = os.fstat(descriptor)
        if not stat.S_ISREG(opened.st_mode) or _identity(opened) != _identity(attributes):
            raise ValueError("Build snapshot file changed while opening: " + str(path))
        signature = _signature
        digest = hashlib.sha256()
        count = 0
        while True:
            chunk = os.read(descriptor, 1024 * 1024)
            if not chunk:
                break
            count += len(chunk)
            if count > attributes.st_size:
                raise ValueError("Build snapshot file grew while hashing: " + str(path))
            digest.update(chunk)
        if count != attributes.st_size or signature(os.fstat(descriptor)) != signature(attributes):
            raise ValueError("Build snapshot file changed while hashing: " + str(path))
        if signature(path.lstat()) != signature(attributes):
            raise ValueError("Build snapshot file was replaced while hashing: " + str(path))
        return digest.hexdigest()
    finally:
        os.close(descriptor)


def _resolved_link(path, boundary):
    try:
        target = path.resolve(strict=True)
    except (OSError, RuntimeError) as error:
        raise ValueError("Build snapshot contains a missing or cyclic link: " + str(path)) from error
    if not target.is_relative_to(boundary):
        raise ValueError("Build snapshot link escapes its selected tree: " + str(path))
    if any(part in EXCLUDED for part in target.relative_to(boundary).parts):
        raise ValueError("Build snapshot link targets excluded metadata: " + str(path))
    return target


def tree_digest(root, *, boundary=None):
    """Digest relative paths, types, modes, file bytes and literal link targets.

    Directory links must resolve inside that selected tree and are never walked.
    Their targets are inventoried at their real relative paths. `.git` and
    `__pycache__` entries are excluded at every depth. Single-file links require
    an explicit boundary and bind the target's content as well as the link.
    """
    root = Path(root)
    attributes = root.lstat()
    digest, budget = hashlib.sha256(), _Budget()
    _record(digest, ["gamebridge-build-tree", SEAL_VERSION])
    if stat.S_ISLNK(attributes.st_mode):
        if boundary is None:
            raise ValueError("An explicitly selected snapshot root must not be a symlink")
        confined = Path(boundary).resolve(strict=True)
        target = _resolved_link(root, confined)
        _record(digest, ["link-root", os.readlink(root), tree_digest(target)])
        if _identity(root.lstat()) != _identity(attributes):
            raise ValueError("Build snapshot root link changed while hashing")
        return digest.hexdigest()
    if stat.S_ISREG(attributes.st_mode):
        _record(digest, ["file", ".", stat.S_IMODE(attributes.st_mode), attributes.st_size,
                         _file_digest(root, attributes, budget)])
        return digest.hexdigest()
    if not stat.S_ISDIR(attributes.st_mode):
        raise ValueError("Build snapshot contains a non-file/non-directory artifact")
    selected = root.resolve(strict=True)
    root_identity = _identity(attributes)
    observed = []

    def visit(directory):
        before = directory.lstat()
        if not stat.S_ISDIR(before.st_mode):
            raise ValueError("Build snapshot directory changed while hashing")
        relative = directory.relative_to(selected).as_posix()
        budget.entry()
        _record(digest, ["directory", relative, stat.S_IMODE(before.st_mode)])
        with os.scandir(directory) as iterator:
            names = sorted(entry.name for entry in iterator if entry.name not in EXCLUDED)
        observed.append(("directory", directory, _identity(before), stat.S_IMODE(before.st_mode), names))
        for name in names:
            budget.entry()
            path = directory / name
            item = path.lstat()
            relative = path.relative_to(selected).as_posix()
            mode = stat.S_IMODE(item.st_mode)
            if stat.S_ISLNK(item.st_mode):
                literal = os.readlink(path)
                _resolved_link(path, selected)
                _record(digest, ["symlink", relative, mode, literal])
                observed.append(("link", path, _signature(item), literal))
                if _identity(path.lstat()) != _identity(item) or os.readlink(path) != literal:
                    raise ValueError("Build snapshot link changed while hashing")
            elif stat.S_ISDIR(item.st_mode):
                visit(path)
            elif stat.S_ISREG(item.st_mode):
                _record(digest, ["file", relative, mode, item.st_size, _file_digest(path, item, budget)])
                observed.append(("file", path, _signature(item)))
            else:
                raise ValueError("Build snapshot contains a special file: " + str(path))
        after = directory.lstat()
        if (not stat.S_ISDIR(after.st_mode) or _identity(after) != _identity(before)
                or stat.S_IMODE(after.st_mode) != stat.S_IMODE(before.st_mode)):
            raise ValueError("Build snapshot directory changed while hashing")
        with os.scandir(directory) as iterator:
            after_names = sorted(entry.name for entry in iterator if entry.name not in EXCLUDED)
        if after_names != names:
            raise ValueError("Build snapshot directory changed while hashing")

    visit(selected)
    # A source changed after its own hash must not hide behind later traversal.
    for item in observed:
        kind, path = item[:2]
        current = path.lstat()
        if kind == "directory":
            if (not stat.S_ISDIR(current.st_mode) or _identity(current) != item[2]
                    or stat.S_IMODE(current.st_mode) != item[3]):
                raise ValueError("Build snapshot directory changed before hashing completed")
            with os.scandir(path) as iterator:
                names = sorted(entry.name for entry in iterator if entry.name not in EXCLUDED)
            if names != item[4]:
                raise ValueError("Build snapshot directory changed before hashing completed")
        elif _signature(current) != item[2] or (kind == "link" and os.readlink(path) != item[3]):
            raise ValueError("Build snapshot artifact changed before hashing completed")
    if _identity(root.lstat()) != root_identity or root.resolve(strict=True) != selected:
        raise ValueError("Build snapshot root changed while hashing")
    return digest.hexdigest()


def _relative_path(value):
    value = str(value)
    path = PurePosixPath(value)
    if (not value or path.is_absolute() or "\\" in value
            or any(part in ("", ".", "..") for part in value.split("/"))
            or any(ord(character) < 32 or ord(character) == 127 for character in value)
            or any(part in EXCLUDED for part in path.parts)):
        raise ValueError("Build phase artifact must be a confined relative path")
    return value


def seal_paths(scope, paths):
    """Seal specific artifacts under the owned output root before phase skipping."""
    scope = _plain_output(scope).resolve(strict=True)
    names = [_relative_path(path) for path in paths]
    if not names or len(names) > 256 or len(set(names)) != len(names):
        raise ValueError("Build phase seals require 1 to 256 unique artifact paths")
    artifacts = {}
    for name in sorted(names):
        path = scope / name
        if not path.resolve(strict=True).is_relative_to(scope):
            raise ValueError("Build phase artifact escapes its output scope")
        artifacts[name] = tree_digest(path, boundary=scope)
    return {"schemaVersion": SEAL_VERSION, "artifacts": artifacts}


def verify_seals(scope, sealed):
    if (not isinstance(sealed, dict) or set(sealed) != {"schemaVersion", "artifacts"}
            or type(sealed["schemaVersion"]) is not int or sealed["schemaVersion"] != SEAL_VERSION
            or not isinstance(sealed["artifacts"], dict)):
        raise ValueError("Build phase has no supported artifact seal; rebuild it")
    for digest in sealed["artifacts"].values():
        if not isinstance(digest, str) or len(digest) != 64 or any(character not in "0123456789abcdef" for character in digest):
            raise ValueError("Build phase artifact seal has an invalid digest")
    current = seal_paths(scope, sealed["artifacts"])
    if current != sealed:
        raise ValueError("Build phase artifact changed after its passing receipt; rebuild it")
