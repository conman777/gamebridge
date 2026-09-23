#!/usr/bin/env python3
"""Launch only CS2 via genuine Steam. Does not stop Steam or edit its settings.
Exit Steam normally first so that the new process inherits graphics logging limits.
Console output must be reviewed only for the user's authorized diagnostic scope.
"""
import argparse
import hashlib
import json
import os
import plistlib
from pathlib import Path
import subprocess
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('data', type=Path)
parser.add_argument('--launch', action='store_true', help='Execute; otherwise print the plan only')
parser.add_argument('--fullscreen', action='store_true', help='Test fullscreen at 1920x1080 instead of a 1280x720 window')
parser.add_argument('--large-window', action='store_true', help='Test a 1920x1080 window without exclusive fullscreen')
parser.add_argument('--saved-display', action='store_true', help='Use CS2 saved display settings without command-line overrides')
parser.add_argument('--resolution', type=int, nargs=2, metavar=('WIDTH', 'HEIGHT'), help='Explicit render resolution for fullscreen or large-window tests')
parser.add_argument('--fps-limit', type=int, choices=[60, 90, 120], help='Apply an engine FPS cap for a frame-pacing comparison')
parser.add_argument('--metal-lab', action='store_true', help='Use the separately tested experimental Wine/Metal runtime')
parser.add_argument('--scheduler-lab', action='store_true', help='Use the separately verified compiler-scheduling runtime')
parser.add_argument('--game-control-lab', action='store_true', help='Use the validated combined diagnostic runtime with a uniquely identified CS2 input host')
parser.add_argument('--network-lab', action='store_true', help='Use the independently verified, CS2-only socket timing diagnostic runtime')
parser.add_argument('--native-wake-lab', action='store_true', help='Use the separately verified renderer with explicit address wakeups')
parser.add_argument('--metal-timing-lab', action='store_true', help='Use the verified original renderer with bounded native call timing')
parser.add_argument('--bounded-compilation', action='store_true', help='Use four above-normal compiler workers and default Metal compilation concurrency')
parser.add_argument('--practice-dust2', action='store_true', help='Start a local competitive Practice session on Dust II for repeatable testing')
parser.add_argument('--practice-map', choices=['de_dust2', 'de_cache'], help='Start local Practice on an installed comparison map')
parser.add_argument('--network-telemetry', action='store_true', help='Show detailed CS2 network and frame timing for a comparison')
parser.add_argument('--net-buffer-ticks', type=int, choices=[0, 1, 2], help='Test CS2 packet buffering; each extra tick adds receive latency')
args = parser.parse_args()
if sum((args.metal_lab, args.scheduler_lab, args.network_lab, args.game_control_lab, args.native_wake_lab, args.metal_timing_lab)) > 1:
    parser.error('Choose only one Metal runtime')
if args.bounded_compilation and not args.scheduler_lab:
    parser.error('Bounded compilation requires the verified scheduler runtime')
if args.practice_dust2 and args.practice_map:
    parser.error('Choose only one Practice map option')
if sum((args.fullscreen, args.large_window, args.saved_display)) > 1:
    parser.error('Choose only one display mode option')
if args.resolution and (not (args.fullscreen or args.large_window) or any(v < 128 or v > 8192 for v in args.resolution)):
    parser.error('Resolution requires fullscreen or large-window, with dimensions between 128 and 8192')
root = args.data.resolve()
wine = root / 'runtimes/wine-staging-11.17/Wine Staging.app/Contents/Resources/wine/bin/wine'
if args.metal_lab or args.scheduler_lab or args.network_lab or args.game_control_lab or args.native_wake_lab or args.metal_timing_lab:
    lab = Path(__file__).resolve().parents[2] / 'work/gamebridge-metal-lab'
    checkpoint = lab / 'logs/dxmt-with-prefix-module.json'
    if not checkpoint.is_file() or not json.loads(checkpoint.read_text()).get('probe_pass'):
        parser.error('The isolated Metal rendering/resize test must pass first')
    wine = lab / 'runtime/Wine Metal Lab.app/Contents/Resources/wine/bin/wine'
    if args.metal_timing_lab:
        wine = lab / 'runtime/Wine Metal Timing.app/Contents/Resources/wine/bin/wine'
        install = json.loads((lab / 'builds/metal-timing/install.json').read_text())
        calibration = json.loads((lab / 'builds/metal-timing/clock-validation.json').read_text())
        if (calibration.get('pass_result') is not True or
                calibration.get('header_sha256') != install.get('header_sha256')):
            parser.error('The Metal diagnostic clock and process isolation must be validated first')
        expected = {name: hashlib.sha256((wine.parent.parent / ('lib/wine/x86_64-windows/' + name + '.dll')).read_bytes()).hexdigest()
                    for name in ('d3d11', 'dxgi', 'winemetal')}
        core = {name: hashlib.sha256((wine.parent.parent / path).read_bytes()).hexdigest()
                for name, path in (('ntdll', 'lib/wine/x86_64-unix/ntdll.so'), ('wineserver', 'bin/wineserver'))}
        bridge = hashlib.sha256((wine.parent.parent / 'lib/wine/x86_64-unix/winemetal.so').read_bytes()).hexdigest()
        if bridge != install.get('bridge_sha256') or expected != install.get('backend_sha256'):
            parser.error('Metal timing clone changed after installation')
        for label, kind, disabled in (('resize', 'resize', False), ('fullscreen', 'fullscreen', False), ('disabled', 'resize', True)):
            check = lab / ('logs/metal-timing-' + label + '.json')
            record = json.loads(check.read_text()) if check.is_file() else {}
            if (record.get('probe_pass') is not True or record.get('probe') != kind
                    or record.get('metal_timing_runtime') is not True or record.get('timing_disabled') is not disabled
                    or record.get('core_sha256') != core or record.get('backend_sha256') != expected
                    or record.get('bridge_sha256') != bridge or record.get('cleanup_errors') != []
                    or record.get('timed_out') is not False or record.get('exit_code') != 0
                    or record.get('metal_timing_ready') is not (not disabled)
                    or (disabled and record.get('metal_timing_rows') != 0)):
                parser.error('The exact Metal timing build must pass graphics and disabled-output checks first')
        baseline = json.loads((lab / 'rollback/steam-before-native-wake/receipt.json').read_text())
        for name, info in baseline['modules'].items():
            module = root / ('prefixes/steam/drive_c/windows/system32/' + name + '.dll')
            if hashlib.sha256(module.read_bytes()).hexdigest() != info['before_sha256']:
                parser.error('Restore the previous owned-prefix backend before the Metal timing trial')
    if args.native_wake_lab:
        wine = lab / 'runtime/Wine Native Wake.app/Contents/Resources/wine/bin/wine'
        manifest = json.loads((lab / 'builds/pe-build/artifacts/native-wake/manifest.json').read_text())
        if manifest.get('runtime_version') != 'v0.80-gamebridge-native-wake':
            parser.error('Native-wake build identity does not match the tested candidate')
        expected = {name: info['sha256'] for name, info in manifest['dlls'].items()}
        if set(expected) != {'d3d11', 'dxgi', 'winemetal'}:
            parser.error('Incomplete native-wake artifact manifest')
        core = {name: hashlib.sha256((wine.parent.parent / path).read_bytes()).hexdigest()
                for name, path in (('ntdll', 'lib/wine/x86_64-unix/ntdll.so'), ('wineserver', 'bin/wineserver'))}
        bridge = hashlib.sha256((wine.parent.parent / 'lib/wine/x86_64-unix/winemetal.so').read_bytes()).hexdigest()
        for kind in ('resize', 'fullscreen'):
            check = lab / ('logs/native-wake-' + kind + '.json')
            record = json.loads(check.read_text()) if check.is_file() else {}
            if (record.get('probe_pass') is not True or record.get('probe') != kind
                    or record.get('native_wake_runtime') is not True or record.get('core_sha256') != core
                    or record.get('backend_sha256') != expected or record.get('bridge_sha256') != bridge
                    or record.get('cleanup_errors') != [] or record.get('timed_out') is not False
                    or record.get('exit_code') != 0):
                parser.error('The exact native-wake renderer must pass isolated graphics checks first')
        for name, digest in expected.items():
            for module in (wine.parent.parent / ('lib/wine/x86_64-windows/' + name + '.dll'),
                           root / ('prefixes/steam/drive_c/windows/system32/' + name + '.dll')):
                if not module.is_file() or hashlib.sha256(module.read_bytes()).hexdigest() != digest:
                    parser.error('Native-wake runtime or owned prefix changed after verification: ' + name)
    if args.network_lab or args.game_control_lab:
        runtime_name = 'Wine Game Control.app' if args.game_control_lab else 'Wine Network Timing.app'
        wine = lab / ('runtime/' + runtime_name + '/Contents/Resources/wine/bin/wine')
        expected = {name: hashlib.sha256((wine.parent.parent / ('lib/wine/x86_64-windows/' + name + '.dll')).read_bytes()).hexdigest()
                    for name in ('d3d11', 'dxgi', 'winemetal')}
        core = {name: hashlib.sha256((wine.parent.parent / path).read_bytes()).hexdigest()
                for name, path in (('ntdll', 'lib/wine/x86_64-unix/ntdll.so'), ('wineserver', 'bin/wineserver'))}
        bridge = hashlib.sha256((wine.parent.parent / 'lib/wine/x86_64-unix/winemetal.so').read_bytes()).hexdigest()
        for kind in ('resize', 'fullscreen'):
            check = lab / ('logs/udp-core-' + kind + '.json')
            record = json.loads(check.read_text()) if check.is_file() else {}
            if (record.get('probe_pass') is not True or record.get('probe') != kind
                    or record.get('network_runtime') is not True or record.get('core_sha256') != core
                    or record.get('metal_timing_ready') is not True
                    or record.get('backend_sha256') != expected or record.get('bridge_sha256') != bridge
                    or record.get('cleanup_errors') != [] or record.get('timed_out') is not False):
                parser.error('The exact network diagnostic core must pass isolated graphics checks first')
        for label, required in (('udp-arrival-control-info', {'packet_info': True, 'disabled': False, 'wrong_name': False, 'delay_ms': 0}),
                                ('udp-arrival-delayed', {'disabled': False, 'wrong_name': False, 'delay_ms': 80}),
                                ('udp-arrival-disabled', {'disabled': True, 'wrong_name': False, 'delay_ms': 0}),
                                ('udp-arrival-unrelated', {'disabled': False, 'wrong_name': True, 'delay_ms': 0})):
            check = lab / ('logs/' + label + '.json')
            record = json.loads(check.read_text()) if check.is_file() else {}
            if (record.get('pass_result') is not True or record.get('core_sha256') != core
                    or any(record.get(k) != value for k, value in required.items())
                    or record.get('cleanup_errors') != [] or record.get('timed_out') is not False):
                parser.error('The exact network core must pass diagnostic timing and isolation checks first')
        baseline = json.loads((lab / 'rollback/steam-before-scheduling/receipt.json').read_text())
        for name, info in baseline['modules'].items():
            module = root / ('prefixes/steam/drive_c/windows/system32/' + name + '.dll')
            if hashlib.sha256(module.read_bytes()).hexdigest() != info['before_sha256']:
                parser.error('Restore the previous owned-prefix backend modules before the network trial')
    if args.game_control_lab:
        build = json.loads((lab / 'logs/input-control/build.json').read_text())
        validation = json.loads((lab / 'logs/input-control/validation.json').read_text())
        unix = wine.parent.parent / 'lib/wine/x86_64-unix'
        host_app = wine.parents[2] / 'GameBridge CS2 Host.app'
        host = host_app / 'Contents/MacOS/wine'
        actual = {name: hashlib.sha256((unix / path).read_bytes()).hexdigest()
                  for name, path in (('wine', 'wine-original'), ('ntdll.so', 'ntdll.so'), ('winemetal.so', 'winemetal.so'))}
        dispatcher = hashlib.sha256((unix / 'wine').read_bytes()).hexdigest()
        info = plistlib.loads((host_app / 'Contents/Info.plist').read_bytes())
        if (any(validation.get(key) is not True for key in
                ('pass_result', 'target_route_verified', 'ordinary_route_verified', 'cua_input_verified'))
                or validation.get('cleanup_errors') != []
                or actual != build.get('source_sha256') or actual != validation.get('source_sha256')
                or dispatcher != build.get('dispatcher_sha256') or dispatcher != validation.get('dispatcher_sha256')
                or hashlib.sha256(host.read_bytes()).hexdigest() != actual['wine']
                or (host.parent / 'ntdll.so').resolve() != (unix / 'ntdll.so').resolve()
                or info.get('CFBundleIdentifier') != 'local.gamebridge.cs2-host'
                or info.get('CFBundleExecutable') != 'wine' or 'LSEnvironment' in info):
            parser.error('The exact CS2 app host must pass isolated child routing and computer-use input checks first')
    if args.scheduler_lab:
        wine = lab / 'runtime/Wine Scheduler Test.app/Contents/Resources/wine/bin/wine'
        manifest = json.loads((lab / 'builds/pe-build/artifacts/scheduling/manifest.json').read_text())
        expected = {name: info['sha256'] for name, info in manifest['dlls'].items()}
        bridge = wine.parent.parent / 'lib/wine/x86_64-unix/winemetal.so'
        bridge_hash = hashlib.sha256(bridge.read_bytes()).hexdigest()
        for label, kind in (('scheduler-bounded-resize', 'resize'), ('scheduler-bounded-fullscreen', 'fullscreen')):
            checkpoint = lab / ('logs/' + label + '.json')
            result = json.loads(checkpoint.read_text()) if checkpoint.is_file() else {}
            if (not result.get('probe_pass') or result.get('backend_sha256') != expected
                    or result.get('bridge_sha256') != bridge_hash or result.get('probe') != kind
                    or result.get('scheduler_runtime') is not True or result.get('bounded_compilation') is not True
                    or result.get('timed_out') is not False or result.get('exit_code') != 0
                    or result.get('cleanup_errors') != []):
                parser.error('The exact scheduler runtime must pass isolated resize and fullscreen checks first')
        for name, digest in expected.items():
            locations = (wine.parent.parent / ('lib/wine/x86_64-windows/' + name + '.dll'),
                         root / ('prefixes/steam/drive_c/windows/system32/' + name + '.dll'))
            for module in locations:
                if not module.is_file() or hashlib.sha256(module.read_bytes()).hexdigest() != digest:
                    parser.error('Scheduler runtime or owned prefix changed after verification: ' + name)
prefix = root / 'prefixes/steam'
steam = prefix / 'drive_c/Program Files (x86)/Steam/steam.exe'
display = ['-fullscreen', '-w', '1920', '-h', '1080'] if args.fullscreen else ['-windowed', '-w', '1280', '-h', '720']
if args.large_window:
    display = ['-windowed', '-w', '1920', '-h', '1080']
if args.saved_display:
    display = []
if args.resolution:
    display[2] = str(args.resolution[0])
    display[4] = str(args.resolution[1])
command = [str(wine), str(steam), '-applaunch', '730', *display, '-condebug', '+cl_showfps', '1']
if args.fps_limit:
    command += ['+fps_max', str(args.fps_limit)]
if args.network_telemetry:
    command += ['+cl_hud_telemetry_net_detailed', '1',
                '+cl_hud_telemetry_net_quality_graph_show', '2',
                '+cl_hud_telemetry_net_misdelivery_show', '2',
                '+cl_hud_telemetry_frametime_show', '2']
if args.net_buffer_ticks is not None:
    command += ['+cl_net_buffer_ticks', str(args.net_buffer_ticks)]
practice_map = args.practice_map or ('de_dust2' if args.practice_dust2 else None)
if practice_map:
    map_file = steam.parent / ('steamapps/common/Counter-Strike Global Offensive/game/csgo/maps/' + practice_map + '.vpk')
    if not map_file.is_file():
        parser.error('The selected installed Practice map was not found')
    command += ['+game_type', '0', '+game_mode', '1', '+map', practice_map]
env = {k: os.environ[k] for k in ('HOME', 'USER', 'LOGNAME', 'TMPDIR', 'LANG', 'LC_ALL', 'DISPLAY') if k in os.environ}
env.update(PATH=str(wine.parent)+':/usr/bin:/bin:/usr/sbin:/sbin', WINEPREFIX=str(prefix), WINEDEBUG='-all,err+all', MVK_CONFIG_LOG_LEVEL='1')
if args.metal_lab or args.scheduler_lab or args.network_lab or args.game_control_lab or args.native_wake_lab or args.metal_timing_lab:
    env.update(DXMT_LOG_LEVEL='info', DXMT_LOG_PATH=str(lab / 'steam-single-process'),
               DXMT_SHADER_CACHE_PATH=str(lab / 'cs2-shader-cache'))
if args.bounded_compilation:
    env['DXMT_CONFIG'] = 'dxmt.shaderCompilerThreads=4;dxmt.shaderCompilerPriority=aboveNormal;dxmt.maximizeConcurrentCompilation=False;'
if args.network_lab or args.game_control_lab:
    env.update(GAMEBRIDGE_UDP_DIAG='1', GAMEBRIDGE_METAL_TIMING='1',
               WINEDEBUG='-all,err+all,cs2.exe:warn+gamebridge_udp')
if args.metal_timing_lab:
    env['GAMEBRIDGE_METAL_TIMING'] = '1'
if not args.launch:
    print(json.dumps({'command': command, 'display_arguments': display, 'graphics_logging': 'errors only', 'requires': 'Steam must already use this runtime; restart it when changing runtime or environment', 'changes': 'Requested display mode, FPS display and game console log for this test', 'compiler_config': env.get('DXMT_CONFIG'), 'network_telemetry': args.network_telemetry, 'network_buffer_ticks': args.net_buffer_ticks, 'buffer_note': 'Extra buffering adds receive latency; it does not remove underlying packet jitter.' if args.net_buffer_ticks else None}, indent=2))
else:
    if not wine.is_file() or not steam.is_file():
        parser.error('Existing GameBridge Wine and Steam installation required')
    logs = root / 'logs'
    logs.mkdir(exist_ok=True)
    log = logs / f'{time.time_ns()}-cs2-diagnostic.log'
    with log.open('xb') as output:
        process = subprocess.Popen(command, env=env, stdin=subprocess.DEVNULL, stdout=output, stderr=output, start_new_session=True)
    print(json.dumps({'launch_request_pid': process.pid, 'log': str(log), 'note': 'A launch request is not proof that CS2 started.'}))
