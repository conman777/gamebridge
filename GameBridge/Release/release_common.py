"""Pure file/metadata helpers. Importing this module never runs external tools."""
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import unicodedata


class ReleaseError(ValueError):
    pass


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def canonical_json(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False,
                      allow_nan=False).encode('utf-8')


def write_json(path, value):
    Path(path).write_bytes(canonical_json(value) + b'\n')


def relative_path(value):
    if (not isinstance(value, str) or not value or '\\' in value or ':' in value
            or len(value.encode('utf-8')) > 4096
            or any(unicodedata.category(character) in ('Cc', 'Cf', 'Cs') for character in value)):
        raise ReleaseError('Expected a nonempty portable relative path')
    path = PurePosixPath(value)
    if path.is_absolute() or any(part in ('', '.', '..') for part in value.split('/')):
        raise ReleaseError(f'Unsafe relative path: {value}')
    if re.match(r'^[A-Za-z]:', value):
        raise ReleaseError(f'Drive path is not relative: {value}')
    return path


def contained_file(root, relative):
    relative_path(relative)
    root = Path(root).resolve(strict=True)
    file = root / relative
    try:
        resolved = file.resolve(strict=True)
        resolved.relative_to(root)
    except (OSError, ValueError) as error:
        raise ReleaseError(f'Missing/escaping component: {relative}') from error
    if not resolved.is_file():
        raise ReleaseError(f'Component is not a regular file: {relative}')
    return file


def regular_files(root):
    root = Path(root).resolve(strict=True)
    files = []
    for path in sorted(root.rglob('*')):
        relative = path.relative_to(root).as_posix()
        relative_path(relative)
        if path.is_symlink() and path.is_dir():
            raise ReleaseError(f'Directory symlinks are not packaged: {relative}')
        if path.is_dir():
            continue
        contained_file(root, relative)
        files.append(path)
    return files


def iso_date(value):
    if not isinstance(value, str):
        raise ReleaseError('Expected an ISO 8601 timestamp')
    try:
        date = datetime.fromisoformat(value.replace('Z', '+00:00'))
    except ValueError as error:
        raise ReleaseError('Invalid ISO 8601 timestamp') from error
    if date.tzinfo is None:
        raise ReleaseError('Timestamp needs an explicit timezone')
    return date.astimezone(timezone.utc)
