"""Execute bounded guest probes and retain exact commands/results."""
import hashlib
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import time

workspace = Path(__file__).resolve().parents[3]
parser = argparse.ArgumentParser()
parser.add_argument('--profile', choices=['debug', 'release'], default='release')
parser.add_argument('--suite', choices=['core', 'graphics'], default='core')
args = parser.parse_args()
lab = workspace / 'work/gamebridge-pe-lab'
run_id = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S.%fZ')
logs = lab / 'results' / run_id
inputs = logs / 'inputs'
inputs.mkdir(parents=True)
hashes = {}
for path in [lab / 'target' / args.profile / 'wie',
             lab / 'metal-shaders/results/libgamebridge_metal.dylib',
             *sorted((lab / 'fixtures').glob('*.exe')),
             *sorted((lab / 'fixtures').glob('*.dll'))]:
    data = path.read_bytes()
    target = inputs / path.name
    target.write_bytes(data)
    target.chmod(path.stat().st_mode & 0o777)
    hashes[path.name] = hashlib.sha256(data).hexdigest()
engine = inputs / 'wie'
(logs / 'sha256.json').write_text(json.dumps(hashes, indent=2) + '\n')
(logs / 'engine.patch').write_bytes(subprocess.check_output(['git', 'diff'], cwd=lab / 'wie'))
# git diff omits new source files; retain those separately with the patch.
untracked = subprocess.check_output(['git', 'ls-files', '--others', '--exclude-standard', '-z'], cwd=lab / 'wie')
for entry in untracked.decode().split('\0'):
    if entry:
        destination = logs / 'new-source' / entry
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes((lab / 'wie' / entry).read_bytes())
document = {'run_id': run_id, 'suite': args.suite, 'profile': args.profile, 'complete': False, 'results': [], 'input_sha256': hashes}
def save():
    (logs / 'probes.json').write_text(json.dumps(document, indent=2) + '\n')
save()
markers = {
    'hello': 'GAMEBRIDGE_PE64_API_OK',
    'slist': 'GAMEBRIDGE_SLIST_INITIALIZE_OK',
    'directories': 'GAMEBRIDGE_DIRECTORY_BUFFER_ABI_OK',
    'wsprintf': 'GAMEBRIDGE_WSPRINTF_ARGUMENTS_UNICODE_OK',
    'format_message': 'GAMEBRIDGE_FORMAT_MESSAGE_SYSTEM_ALLOCATION_OK',
    'rpc_uuid': 'GAMEBRIDGE_RPC_UUID_ROUNDTRIP_OWNERSHIP_OK',
    'mutex': 'GAMEBRIDGE_MUTEX_OWNERSHIP_ABANDONMENT_OK',
    'mutex_shutdown': 'GAMEBRIDGE_MUTEX_SHUTDOWN_EXIT_REQUESTED',
    'sleep_threads': 'GAMEBRIDGE_SLEEP_THREADS_EXIT_REQUESTED',
    'dll_lifecycle': 'GAMEBRIDGE_DLL_LIFECYCLE_OK',
    'invalid_handle': 'GAMEBRIDGE_INVALID_HANDLE_REJECTED_OK',
    'memory': 'GAMEBRIDGE_MEMORY_QUERY_ADJACENT_4K_OK',
    'file_mapping': 'mapping readonly file contents and close-before-unmap passed',
    'simd': 'GAMEBRIDGE_SSE2_ARITHMETIC_OK',
    'sse42': 'GAMEBRIDGE_SSE42_OK',
    'cpu_features': 'GAMEBRIDGE_CPU_FEATURES_OK',
    'thread_tls': 'GAMEBRIDGE_THREAD_TLS_EVENT_OK',
    'seh': 'GAMEBRIDGE_4K_FAULT_SEH_RECOVERY_OK',
    'seh_details': 'GAMEBRIDGE_SEH_RECORD_CONTEXT_SEARCH_OK',
    'seh_order': 'GAMEBRIDGE_SEH_FILTER_ORDER_OK',
}
if args.suite == 'graphics':
    markers = {'d3d11_clear': 'GAMEBRIDGE_D3D11_CLEAR_READBACK_OK',
               'd3d11_triangle': 'GAMEBRIDGE_D3D11_TRIANGLE_INTERPOLATION_OK',
               'd3d11_validation': 'GAMEBRIDGE_D3D11_VALIDATION_OK'}
cases = [(name, marker, args.suite == 'graphics', 0, '') for name, marker in markers.items()]
if args.suite == 'core':
    cases.append(('wsprintf_unmappable', 'GAMEBRIDGE_WSPRINTF_BEFORE_UNMAPPABLE', False, 1, ''))
if args.suite == 'graphics':
    cases.extend([
        ('d3d11_exports', 'GAMEBRIDGE_D3D11_EXPORT_ISOLATION_OK', False, 0, '-off'),
        ('d3d11_exports', 'GAMEBRIDGE_D3D11_EXPORT_ISOLATION_OK', True, 0, '-on'),
        ('d3d11_disabled', 'GAMEBRIDGE_D3D11_DISABLED_OK', False, 0, ''),
        ('d3d11_unsupported', 'GAMEBRIDGE_D3D11_BEFORE_UNSUPPORTED_DRAW', True, 1, ''),
    ])
results = document['results']
for cpu in ['jit', 'iced']:
    for name, marker, experimental, expected_code, suffix in cases:
        label = cpu + '-' + name + suffix
        env = {key: value for key, value in os.environ.items() if not key.startswith('WIE_')}
        settings = {'WIE_CPU': cpu, 'WIE_MPROTECT': '0', 'WIE_RUNTIME_PROFILE': '1',
                    'WIE_ROOT': str(logs / 'bottles' / label), 'RUST_LOG': 'warn'}
        if experimental:
            settings['WIE_D3D11_EXPERIMENTAL'] = '1'
        env.update(settings)
        guest_exe = inputs / (name + '.exe')
        companions = {}
        if name in ['d3d11_exports', 'dll_lifecycle']:
            install = Path(settings['WIE_ROOT']) / 'drive_c/Program Files' / name
            install.mkdir(parents=True)
            companion_names = ['gamebridge_export_stub.dll'] if name == 'd3d11_exports' else [
                'dll_lifecycle_dep.dll', 'dll_lifecycle_parent.dll', 'dll_lifecycle_fail.dll', 'dll_lifecycle_tls.dll',
                'dll_lifecycle_missing.dll', 'dll_lifecycle_missing_export.dll',
                'dll_lifecycle_lowbase.dll', 'dll_lifecycle_noexports.dll']
            for filename in [name + '.exe', *companion_names]:
                data = (inputs / filename).read_bytes()
                (install / filename).write_bytes(data)
                assert hashlib.sha256((install / filename).read_bytes()).hexdigest() == hashes[filename]
            guest_exe = install / (name + '.exe')
            companions = {filename: hashes[filename] for filename in companion_names}
        command = [str(engine), 'run', '--max-api', '10000', '--root', settings['WIE_ROOT'],
                   str(guest_exe)]
        started = time.monotonic()
        try:
            result = subprocess.run(command, env=env, cwd=lab, text=True,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=5 if name in ['mutex_shutdown', 'sleep_threads'] else 30)
            output, code = result.stdout, result.returncode
        except subprocess.TimeoutExpired as exc:
            output = (exc.stdout or b'').decode(errors='replace') if isinstance(exc.stdout, bytes) else (exc.stdout or '')
            code = 'timeout'
        (logs / (label + '.log')).write_text(output)
        passed = code == expected_code and marker in output
        if name in ['mutex_shutdown', 'sleep_threads']:
            passed = passed and 'GAMEBRIDGE_MUTEX_SHUTDOWN_WORKER_RETURNED' not in output and 'GAMEBRIDGE_SLEEP_WORKER_RETURNED' not in output
        if name == 'wsprintf_unmappable':
            passed = passed and 'cannot represent the supplied Unicode text' in output and 'GAMEBRIDGE_WSPRINTF_FALSE_CONVERSION_SUCCESS' not in output
        if name == 'd3d11_unsupported':
            passed = passed and 'D3D11 Draw supports only triangle-list topology' in output and 'GAMEBRIDGE_D3D11_FALSE_DRAW_SUCCESS' not in output
        results.append({'name': name, 'cpu': cpu, 'pass': passed, 'returncode': code,
                        'marker': marker, 'expected_returncode': expected_code, 'experimental': experimental, 'seconds': round(time.monotonic() - started, 3),
                        'environment': settings, 'command': command,
                        'companions_sha256': companions, 'engine_sha256': hashes['wie'], 'fixture_sha256': hashes[name + '.exe'],
                        'log': str(logs / (label + '.log'))})
        print(label + ': ' + ('PASS' if passed else 'FAIL') + ' exit=' + str(code), flush=True)
        save()
document['complete'] = True
document['all_pass'] = all(item['pass'] for item in results)
save()
latest_name = 'latest-run.json' if args.suite == 'core' else 'latest-graphics-run.json'
(lab / 'results' / latest_name).write_text(json.dumps({'path': str(logs / 'probes.json')}, indent=2) + '\n')
print('Results: ' + str(logs / 'probes.json'), flush=True)
raise SystemExit(0 if all(item['pass'] for item in results) else 1)
