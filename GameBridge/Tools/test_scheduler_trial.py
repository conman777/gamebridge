"""Failure-path checks for the experimental runtime gate; never launches Wine."""
import contextlib
import hashlib
import io
import json
import plistlib
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SOURCE_ROOT = Path(__file__).resolve().parents[2]


class TrialGateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.lab = self.root / 'work/gamebridge-metal-lab'
        self.data = self.root / 'work/gamebridge-data'
        self.runtime = self.lab / 'runtime/Wine Scheduler Test.app/Contents/Resources/wine'
        self.logs = self.lab / 'logs'
        self.logs.mkdir(parents=True)
        (self.runtime / 'bin').mkdir(parents=True)
        (self.runtime / 'bin/wine').write_bytes(b'not executable')
        self.hashes = {}
        for name in ('d3d11', 'dxgi', 'winemetal'):
            content = name.encode()
            self.hashes[name] = hashlib.sha256(content).hexdigest()
            for folder in (self.runtime / 'lib/wine/x86_64-windows',
                           self.data / 'prefixes/steam/drive_c/windows/system32',
                           self.lab / 'prefixes/graphics/drive_c/windows/system32'):
                folder.mkdir(parents=True, exist_ok=True)
                (folder / (name + '.dll')).write_bytes(content)
        bridge = self.runtime / 'lib/wine/x86_64-unix/winemetal.so'
        bridge.parent.mkdir(parents=True)
        bridge.write_bytes(b'bridge')
        (bridge.parent / 'ntdll.so').write_bytes(b'core')
        (self.runtime / 'bin/wineserver').write_bytes(b'server')
        self.bridge_hash = hashlib.sha256(b'bridge').hexdigest()
        manifest = self.lab / 'builds/pe-build/artifacts/scheduling/manifest.json'
        manifest.parent.mkdir(parents=True)
        manifest.write_text(json.dumps({'dlls': {n: {'sha256': h} for n, h in self.hashes.items()}}))
        (self.logs / 'dxmt-with-prefix-module.json').write_text('{"probe_pass":true}')
        for kind in ('resize', 'fullscreen'):
            (self.logs / ('scheduler-bounded-' + kind + '.json')).write_text(json.dumps(
                dict(probe_pass=True, probe=kind, scheduler_runtime=True, bounded_compilation=True,
                     exit_code=0, timed_out=False, cleanup_errors=[], backend_sha256=self.hashes,
                     bridge_sha256=self.bridge_hash)))
        self.launcher = self.root / 'GameBridge/Tools/launch-cs2-diagnostic.py'
        self.launcher.parent.mkdir(parents=True)
        shutil.copy2(SOURCE_ROOT / 'GameBridge/Tools/launch-cs2-diagnostic.py', self.launcher)

    def launch_plan(self, network=False, native_wake=False, metal_timing=False, game_control=False):
        output = io.StringIO()
        options = ['--network-lab'] if network else ['--scheduler-lab', '--bounded-compilation']
        if native_wake:
            options = ['--native-wake-lab']
        if metal_timing:
            options = ['--metal-timing-lab']
        if game_control:
            options = ['--game-control-lab']
        with patch.object(sys, 'argv', [str(self.launcher), str(self.data), *options, '--saved-display']), contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            try:
                runpy.run_path(str(self.launcher), run_name='__main__')
                return 0, output.getvalue()
            except SystemExit as error:
                return error.code, output.getvalue()

    def test_exact_fixture_can_make_dry_run_plan(self):
        code, text = self.launch_plan()
        self.assertEqual(code, 0, text)
        self.assertEqual(json.loads(text)['display_arguments'], [])

    def test_changed_prefix_module_is_rejected(self):
        (self.data / 'prefixes/steam/drive_c/windows/system32/d3d11.dll').write_bytes(b'old')
        self.assertEqual(self.launch_plan()[0], 2)

    def test_changed_native_bridge_is_rejected(self):
        (self.runtime / 'lib/wine/x86_64-unix/winemetal.so').write_bytes(b'changed')
        self.assertEqual(self.launch_plan()[0], 2)

    def test_mislabelled_fullscreen_test_is_rejected(self):
        checkpoint = self.logs / 'scheduler-bounded-fullscreen.json'
        record = json.loads(checkpoint.read_text())
        record.update(probe='resize', bounded_compilation=False)
        checkpoint.write_text(json.dumps(record))
        self.assertEqual(self.launch_plan()[0], 2)

    def setup_network(self):
        runtime = self.lab / 'runtime/Wine Network Timing.app/Contents/Resources/wine'
        shutil.copytree(self.runtime, runtime)
        core = {'ntdll': hashlib.sha256(b'core').hexdigest(), 'wineserver': hashlib.sha256(b'server').hexdigest()}
        for kind in ('resize', 'fullscreen'):
            (self.logs / ('udp-core-' + kind + '.json')).write_text(json.dumps(
                dict(probe_pass=True, probe=kind, network_runtime=True, metal_timing_ready=True, timed_out=False, cleanup_errors=[],
                     core_sha256=core, backend_sha256=self.hashes, bridge_sha256=self.bridge_hash)))
        for name, extra in [('control-info', {'packet_info': True}), ('delayed', {'delay_ms': 80}),
                            ('disabled', {'disabled': True}), ('unrelated', {'wrong_name': True})]:
            record = dict(pass_result=True, disabled=False, wrong_name=False, delay_ms=0,
                          cleanup_errors=[], timed_out=False, core_sha256=core)
            record.update(extra)
            (self.logs / ('udp-arrival-' + name + '.json')).write_text(json.dumps(record))
        receipt = self.lab / 'rollback/steam-before-scheduling/receipt.json'
        receipt.parent.mkdir(parents=True)
        receipt.write_text(json.dumps({'modules': {n: {'before_sha256': h} for n,h in self.hashes.items()}}))
        return runtime

    def test_verified_network_trial_can_make_plan(self):
        self.setup_network()
        code, text = self.launch_plan(network=True)
        self.assertEqual(code, 0, text)

    def test_network_core_change_is_rejected(self):
        runtime = self.setup_network()
        (runtime / 'lib/wine/x86_64-unix/ntdll.so').write_bytes(b'changed')
        self.assertEqual(self.launch_plan(network=True)[0], 2)

    def test_mislabelled_delay_validation_is_rejected(self):
        self.setup_network()
        check = self.logs / 'udp-arrival-delayed.json'
        record = json.loads(check.read_text())
        record['delay_ms'] = 0
        check.write_text(json.dumps(record))
        self.assertEqual(self.launch_plan(network=True)[0], 2)

    def setup_game_control(self):
        source = self.setup_network()
        runtime = self.lab / 'runtime/Wine Game Control.app/Contents/Resources/wine'
        shutil.copytree(source, runtime)
        unix = runtime / 'lib/wine/x86_64-unix'
        (unix / 'wine-original').write_bytes(b'host')
        (unix / 'wine').write_bytes(b'dispatch')
        host_app = runtime.parent / 'GameBridge CS2 Host.app'
        host = host_app / 'Contents/MacOS/wine'
        host.parent.mkdir(parents=True)
        host.write_bytes(b'host')
        (host.parent / 'ntdll.so').symlink_to(unix / 'ntdll.so')
        (host_app / 'Contents/Info.plist').write_bytes(plistlib.dumps(
            dict(CFBundleIdentifier='local.gamebridge.cs2-host', CFBundleExecutable='wine')))
        build = dict(source_sha256={n: hashlib.sha256(data).hexdigest() for n, data in
                                   (('wine', b'host'), ('ntdll.so', b'core'), ('winemetal.so', b'bridge'))},
                     dispatcher_sha256=hashlib.sha256(b'dispatch').hexdigest())
        folder = self.logs / 'input-control'
        folder.mkdir()
        (folder / 'build.json').write_text(json.dumps(build))
        (folder / 'validation.json').write_text(json.dumps(dict(build, pass_result=True,
            target_route_verified=True, ordinary_route_verified=True, cua_input_verified=True, cleanup_errors=[])))
        return runtime, host

    def test_game_control_verified_saved_display_plan(self):
        self.setup_game_control()
        code, text = self.launch_plan(game_control=True)
        self.assertEqual(code, 0, text)
        plan = json.loads(text)
        self.assertIn('Wine Game Control.app', plan['command'][0])
        self.assertEqual(plan['display_arguments'], [])

    def test_game_control_changed_host_rejected(self):
        _, host = self.setup_game_control()
        host.write_bytes(b'changed host')
        self.assertEqual(self.launch_plan(game_control=True)[0], 2)

    def test_game_control_unverified_input_rejected(self):
        self.setup_game_control()
        path = self.logs / 'input-control/validation.json'
        record = json.loads(path.read_text()); record['cua_input_verified'] = False
        path.write_text(json.dumps(record))
        self.assertEqual(self.launch_plan(game_control=True)[0], 2)

    def test_game_control_wrong_core_link_rejected(self):
        runtime, host = self.setup_game_control()
        link = host.parent / 'ntdll.so'
        link.unlink(); link.symlink_to(runtime / 'bin/wineserver')
        self.assertEqual(self.launch_plan(game_control=True)[0], 2)

    def setup_native_wake(self):
        runtime = self.lab / 'runtime/Wine Native Wake.app/Contents/Resources/wine'
        shutil.copytree(self.runtime, runtime)
        manifest = self.lab / 'builds/pe-build/artifacts/native-wake/manifest.json'
        manifest.parent.mkdir(parents=True)
        manifest.write_text(json.dumps({'runtime_version': 'v0.80-gamebridge-native-wake',
                                       'dlls': {n: {'sha256': h} for n,h in self.hashes.items()}}))
        core = {'ntdll': hashlib.sha256(b'core').hexdigest(), 'wineserver': hashlib.sha256(b'server').hexdigest()}
        for kind in ('resize', 'fullscreen'):
            (self.logs / ('native-wake-' + kind + '.json')).write_text(json.dumps(
                dict(probe_pass=True, probe=kind, native_wake_runtime=True, timed_out=False, cleanup_errors=[],
                     exit_code=0, core_sha256=core, backend_sha256=self.hashes, bridge_sha256=self.bridge_hash)))
        return runtime

    def test_native_wake_saved_quality_plan(self):
        self.setup_native_wake()
        code, text = self.launch_plan(native_wake=True)
        self.assertEqual(code, 0, text)
        plan = json.loads(text)
        self.assertEqual(plan['display_arguments'], [])
        self.assertIsNone(plan['compiler_config'])
        self.assertIn('Wine Native Wake.app', plan['command'][0])

    def test_native_wake_changed_core_rejected(self):
        runtime = self.setup_native_wake()
        (runtime / 'lib/wine/x86_64-unix/ntdll.so').write_bytes(b'changed')
        self.assertEqual(self.launch_plan(native_wake=True)[0], 2)

    def test_native_wake_stale_prefix_rejected(self):
        self.setup_native_wake()
        (self.data / 'prefixes/steam/drive_c/windows/system32/d3d11.dll').write_bytes(b'old')
        self.assertEqual(self.launch_plan(native_wake=True)[0], 2)

    def test_native_wake_failed_fullscreen_rejected(self):
        self.setup_native_wake()
        check = self.logs / 'native-wake-fullscreen.json'
        record = json.loads(check.read_text())
        record['cleanup_errors'] = [['-w', 'timeout']]
        check.write_text(json.dumps(record))
        self.assertEqual(self.launch_plan(native_wake=True)[0], 2)

    def setup_metal_timing(self):
        runtime = self.lab / 'runtime/Wine Metal Timing.app/Contents/Resources/wine'
        shutil.copytree(self.runtime, runtime)
        core = {'ntdll': hashlib.sha256(b'core').hexdigest(), 'wineserver': hashlib.sha256(b'server').hexdigest()}
        build = self.lab / 'builds/metal-timing'
        build.mkdir(parents=True)
        (build / 'install.json').write_text(json.dumps(dict(header_sha256='header', backend_sha256=self.hashes, bridge_sha256=self.bridge_hash)))
        (build / 'clock-validation.json').write_text(json.dumps(dict(pass_result=True, header_sha256='header')))
        for label, kind, disabled in [('resize', 'resize', False), ('fullscreen', 'fullscreen', False), ('disabled', 'resize', True)]:
            (self.logs / ('metal-timing-' + label + '.json')).write_text(json.dumps(dict(
                probe_pass=True, probe=kind, metal_timing_runtime=True, timing_disabled=disabled,
                core_sha256=core, backend_sha256=self.hashes, bridge_sha256=self.bridge_hash,
                cleanup_errors=[], timed_out=False, exit_code=0, metal_timing_rows=0, metal_timing_ready=not disabled)))
        receipt = self.lab / 'rollback/steam-before-native-wake/receipt.json'
        receipt.parent.mkdir(parents=True)
        receipt.write_text(json.dumps({'modules': {n: {'before_sha256': h} for n,h in self.hashes.items()}}))
        return runtime

    def test_metal_timing_saved_quality_plan(self):
        self.setup_metal_timing()
        code, text = self.launch_plan(metal_timing=True)
        self.assertEqual(code, 0, text)
        plan = json.loads(text)
        self.assertEqual(plan['display_arguments'], [])
        self.assertIsNone(plan['compiler_config'])
        self.assertIn('Wine Metal Timing.app', plan['command'][0])

    def test_metal_timing_changed_core_rejected(self):
        runtime = self.setup_metal_timing()
        (runtime / 'lib/wine/x86_64-unix/ntdll.so').write_bytes(b'changed')
        self.assertEqual(self.launch_plan(metal_timing=True)[0], 2)

    def test_metal_timing_inactive_diagnostic_rejected(self):
        self.setup_metal_timing()
        check = self.logs / 'metal-timing-fullscreen.json'
        record = json.loads(check.read_text())
        record['metal_timing_ready'] = False
        check.write_text(json.dumps(record))
        self.assertEqual(self.launch_plan(metal_timing=True)[0], 2)

    def test_metal_timing_failed_calibration_rejected(self):
        self.setup_metal_timing()
        (self.lab / 'builds/metal-timing/clock-validation.json').write_text('{"pass_result":false,"header_sha256":"header"}')
        self.assertEqual(self.launch_plan(metal_timing=True)[0], 2)

    def test_cleanup_timeout_replaces_old_success_and_attempts_wait(self):
        fixture = SOURCE_ROOT / 'work/gamebridge-metal-lab/run-probe.py'
        if not fixture.is_file():
            self.skipTest('Optional local Metal Lab run-probe.py is unavailable')
        script = self.lab / 'run-probe.py'
        shutil.copy2(fixture, script)
        checkpoint = self.logs / 'failure-test.json'
        checkpoint.write_text('{"probe_pass":true}')
        calls = []
        def fake_run(command, **kwargs):
            calls.append(command[-1])
            if command[-1] == '-k':
                raise subprocess.TimeoutExpired(command, 10)
            if command[-1] != '-w':
                kwargs['stdout'].write('resize_recreation_probe=pass\n')
            return subprocess.CompletedProcess(command, 0)
        with patch.object(sys, 'argv', [str(script), 'failure-test', '--scheduler-runtime']), patch('subprocess.run', side_effect=fake_run), contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(SystemExit) as ended:
                runpy.run_path(str(script), run_name='__main__')
        self.assertEqual(ended.exception.code, 1)
        result = json.loads(checkpoint.read_text())
        self.assertFalse(result['probe_pass'])
        self.assertEqual(result['cleanup_errors'], [['-k', 'timeout']])
        self.assertEqual(calls[-2:], ['-k', '-w'])


if __name__ == '__main__':
    unittest.main()
