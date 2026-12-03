"""System CryptoKit on macOS; explicit OpenSSL override for other hosts."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from release_common import ReleaseError


PUBLIC_DER_PREFIX = bytes.fromhex('302a300506032b6570032100')
HELPER = Path(__file__).with_name('ed25519.swift')


def select_backend(openssl=None, backend=None):
    if backend not in (None, 'cryptokit', 'openssl'):
        raise ReleaseError('Unknown Ed25519 backend')
    if backend == 'cryptokit' and openssl is not None:
        raise ReleaseError('--openssl cannot be combined with the CryptoKit backend')
    selected = backend or ('openssl' if openssl is not None or sys.platform != 'darwin' else 'cryptokit')
    if selected == 'cryptokit' and sys.platform != 'darwin':
        raise ReleaseError('CryptoKit backend requires macOS and the installed Apple Swift toolchain')
    return selected, openssl or 'openssl'


def compiler_command(folder):
    return ['/usr/bin/xcrun', '--no-cache', 'swiftc', '-O', '-module-cache-path', str(folder / 'module-cache'),
            '-Xcc', '-fmodules-cache-path=' + str(folder / 'module-cache'),
            str(HELPER), '-o', str(folder / 'ed25519-helper')]


def signing_commands(key, public_key, selected, openssl):
    if selected == 'openssl':
        return [[openssl, 'pkey', '-in', str(key), '-pubout', '-outform', 'DER'],
                [openssl, 'pkeyutl', '-sign', '-rawin', '-inkey', str(key),
                 '-in', '<payload-file>', '-out', '<signature-file>']]
    folder = Path('<temporary-scratch>')
    return [compiler_command(folder),
            [str(folder / 'ed25519-helper'), 'sign', '--key', str(key), '--public-key', str(public_key),
             '--payload', '<payload-file>', '--signature', '<signature-file>']]


def compile_helper(folder):
    environment = dict(os.environ, CLANG_MODULE_CACHE_PATH=str(folder / 'module-cache'), TMPDIR=str(folder))
    subprocess.run(compiler_command(folder), check=True, timeout=120, env=environment,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    return str(folder / 'ed25519-helper')


def sign_message(message, key, key_bytes, selected, openssl):
    if selected == 'openssl':
        derived = subprocess.check_output([openssl, 'pkey', '-in', str(key), '-pubout', '-outform', 'DER'], timeout=30)
        if derived != PUBLIC_DER_PREFIX + key_bytes:
            raise ReleaseError('Private key does not match the trusted raw Ed25519 public key')
    with tempfile.TemporaryDirectory(prefix='gamebridge-ed25519-') as directory:
        folder = Path(directory)
        message_file, signature_file = folder / 'payload', folder / 'signature'
        message_file.write_bytes(message)
        if selected == 'cryptokit':
            helper = compile_helper(folder)
            (folder / 'public.raw').write_bytes(key_bytes)
            command = [helper, 'sign', '--key', str(key), '--public-key', str(folder / 'public.raw'),
                       '--payload', str(message_file), '--signature', str(signature_file)]
        else:
            command = [openssl, 'pkeyutl', '-sign', '-rawin', '-inkey', str(key),
                       '-in', str(message_file), '-out', str(signature_file)]
        subprocess.run(command, check=True, timeout=30, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        signature = signature_file.read_bytes()
    if len(signature) != 64: raise ReleaseError('Backend did not produce an Ed25519 signature')
    return signature


def verify_message(message, signature, key_bytes, selected, openssl):
    with tempfile.TemporaryDirectory(prefix='gamebridge-ed25519-') as directory:
        folder = Path(directory)
        (folder / 'payload').write_bytes(message)
        (folder / 'signature').write_bytes(signature)
        if selected == 'cryptokit':
            helper = compile_helper(folder)
            (folder / 'public.raw').write_bytes(key_bytes)
            command = [helper, 'verify', '--public-key', str(folder / 'public.raw'),
                       '--payload', str(folder / 'payload'), '--signature', str(folder / 'signature')]
        else:
            (folder / 'key.der').write_bytes(PUBLIC_DER_PREFIX + key_bytes)
            command = [openssl, 'pkeyutl', '-verify', '-rawin', '-pubin', '-keyform', 'DER',
                       '-inkey', str(folder / 'key.der'), '-in', str(folder / 'payload'),
                       '-sigfile', str(folder / 'signature')]
        subprocess.run(command, check=True, timeout=30, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
