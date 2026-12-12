#!/bin/bash
# CI only. Exercise the signed app's actual diagnostics in a disposable prefix.
set -euo pipefail
: "${RUNNER_TEMP:?}" "${CHECK:?}"
[[ $1 == "$RUNNER_TEMP/"* && $2 == "$1/runtimes/"* && $CHECK == "$RUNNER_TEMP/"* ]]
report=$(mktemp "$RUNNER_TEMP/diagnostic.XXXXXX")
gpu=$(xcrun swift -e 'import Metal
    guard let device = MTLCreateSystemDefaultDevice() else { fatalError("Metal unavailable") }
    let d = MTLResidencySetDescriptor()
    d.initialCapacity = 1
    print(device.supportsFamily(.apple7) ? "apple7" : "limited", (try? device.makeResidencySet(descriptor: d)) != nil ? "residency" : "limited")')
echo "Host GPU features $gpu"
"$CHECK" check-engine "$1" --provider-root "$2" --execute --allow-experimental | tee "$report"
python3 - "$report" "$gpu" "$(basename "$2")" <<'PY'
import json, sys
from pathlib import Path
report = json.loads(Path(sys.argv[1]).read_text())
features = sys.argv[2].split()
provider = sys.argv[3]
expected = {'platform', 'vectors', 'ddraw', 'dx10', 'readback11', 'present11'}
# All engines in this hosted matrix have executed both vector calculations.
# A skipped test on a user's system remains informative but cannot certify a build.
skips = set()
if provider.startswith('wine-rosetta-'):
    expected.update(('wow64', 'ddraw-x86', 'dx10-x86', 'readback11-x86', 'present11-x86',
                     'present8-x86', 'present9-x86', 'present9',
                     'dx8', 'dx9', 'dx9-x64', 'wine-vulkan', 'wine-vulkan-x86'))
    if 'apple7' not in features:
        skips.update(('present8-x86', 'present9-x86', 'present9', 'present11', 'present11-x86'))
if provider.endswith('-mullion'):
    expected.update(('modules', 'readback12', 'present12'))
    if 'wow64' in expected:
        expected.add('modules-x86')
    needs_viewport = provider == 'native-wine-fex-mullion' and 'apple7' not in features
    if report['version'].endswith('.viewport') != needs_viewport:
        raise SystemExit('Incorrect Mullion encoder for this GPU')
    if 'residency' not in features:
        skips.update(('readback12', 'present12'))
actual = {row['id']: row['state'] for row in report['checks']}
if provider == 'native-wine-fex-compat':
    needs_binding = report['macOS'].split('.')[0] == '15' and 'apple7' not in features
    if report['version'].endswith('.rebind') != needs_binding:
        raise SystemExit('Incorrect DXMT driver for this GPU and macOS version')
if (report['provider'] != provider or not report['metalDeviceAvailable'] or report['gameplayVerified']
        or len(report['checks']) != len(expected)
        or actual != {case: 'skipped' if case in skips else 'passed' for case in expected}):
    raise SystemExit('The packaged engine did not complete all checks supported by this Mac')
PY
