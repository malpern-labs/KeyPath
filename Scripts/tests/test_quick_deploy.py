"""Exercise quick deploy through build preflight in a private fake checkout."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]


class QuickDeployTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        scripts = self.root / 'Scripts'
        lib = scripts / 'lib'
        lib.mkdir(parents=True)
        (self.root / 'KeyPath.app').mkdir()
        self.lock = self.root / '.build/quick-deploy.lock'
        self.lock.parent.mkdir()
        self.shared = self.root / 'deploy.lock'
        shutil.copyfile(SCRIPTS / 'lib/deploy-lock.sh', lib / 'deploy-lock.sh')
        (lib / 'xcode.sh').write_text('keypath_use_selected_xcode() { :; }\n')
        (lib / 'signing.sh').write_text('kp_dev_signing_identity() { echo "$1"; }\n')
        (lib / 'build-cache.sh').write_text('keypath_prepare_build_cache() { touch prepared; }\n')

        for name in ('kanata', 'kanata-simulator'):
            self.stub(f'Scripts/build-{name}.sh', f'''
echo {name} >> calls
[[ "$FAIL" != {name} ]] || exit 1
[[ "$FAIL" != missing-{name} ]] || exit 0
output=build/{name}
if [[ "$output" == build/kanata ]]; then output+=-universal; fi
echo new > "$output"
chmod +x "$output"
''')

        # Never run the install portion, even if a test unexpectedly succeeds.
        source, marker, _ = (SCRIPTS / 'quick-deploy.sh').read_text().partition('# Copy binary to app bundle')
        self.assertTrue(marker)
        source = source.replace('/Applications/${APP_NAME}.app', '$PROJECT_DIR/KeyPath.app')
        (scripts / 'quick-deploy.sh').write_text(source + 'exit 91\n')
        for name in ('launchctl', 'pgrep', 'pkill', 'open'):
            self.stub(name, 'echo "$0 $*" >> touched-app\nexit 1')
        self.stub('codesign', """
[[ "$FAIL" != signing ]] || {
    echo "${!#}: errSecInternalComponent" >&2
    exit 1
}
""")
        self.stub('pandoc', 'exit 0')
        self.stub('git', 'echo fixture')
        self.stub('swift', '''
if [[ "$*" == *--show-bin-path* ]]; then echo "$PWD"; exit 0; fi
[[ "$FAIL" != swift ]] || exit 1
touch KeyPath keypath-cli
''')
        self.stub('Scripts/build-kanata-host-bridge.sh', '''
echo bridge >> calls
[[ "$FAIL" != bridge ]] || exit 1
[[ "$FAIL" != missing ]] || exit 0
mkdir -p build/kanata-host-bridge
touch build/kanata-host-bridge/libkeypath_kanata_host_bridge.dylib
''')

    def stub(self, name, body):
        path = self.root / name
        path.write_text('#!/bin/bash\n' + body + '\n')
        path.chmod(0o755)

    def invoke(self, fail='swift', status=1, scope='full'):
        result = subprocess.run(
            ['/bin/bash', 'Scripts/quick-deploy.sh'], cwd=self.root, timeout=30,
            env=dict(PATH=f'{self.root}:/usr/bin:/bin', HOME=str(self.root),
                     KEYPATH_DEPLOY_LOCK_DIR=str(self.shared),
                     KEYPATH_QUICK_DEPLOY_LOCK_TIMEOUT_SECONDS='0', FAIL=fail,
                     KEYPATH_QUICK_DEPLOY_BUILD_SCOPE=scope,
                     KEYPATH_QUICK_DEPLOY_HOST_BRIDGE='0'),
            capture_output=True, text=True)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        self.assertFalse((self.root / 'touched-app').exists())
        return (self.root / '.build/build-stats.log').read_text()

    def test_swift_failure_leaves_app_running(self):
        self.assertIn('BUILD_FAILED', self.invoke())
        self.assertFalse(self.lock.exists())
        self.assertFalse(self.shared.exists())

    def test_locked_signing_key_leaves_app_running(self):
        self.assertIn('FAILED_SIGNING_PROBE', self.invoke(fail='signing'))
        self.assertFalse(self.shared.exists())
        self.assertFalse(self.lock.exists())
        self.assertFalse(list((self.root / '.build').glob('signing-probe.*')))

    def test_bridge_failure_leaves_app_running(self):
        self.invoke(fail='bridge')
        self.assertEqual((self.root / 'calls').read_text(), 'bridge\n')
        self.assertFalse(self.lock.exists())
        self.assertFalse(self.shared.exists())

    def test_missing_bridge_output_leaves_app_running(self):
        self.assertIn('FAILED_NO_HOST_BRIDGE', self.invoke(fail='missing'))

    def test_success_stops_app_after_bridge_before_copy(self):
        self.stub('launchctl', 'echo launchctl >> calls\nexit 1')
        self.stub('pgrep', '[[ -f running ]]')
        self.stub('pkill', 'echo stop >> calls\nrm running')
        (self.root / 'running').touch()
        self.invoke(fail='', status=91)  # Fixture stops immediately before copying.
        self.assertEqual((self.root / 'calls').read_text().splitlines(),
                         ['bridge', 'kanata', 'kanata-simulator', 'launchctl', 'stop'])
        self.assertFalse(self.lock.exists())
        self.assertFalse(self.shared.exists())

    def test_engine_failure_leaves_app_running(self):
        self.invoke(fail='kanata')

    def test_simulator_failure_leaves_app_running(self):
        self.invoke(fail='kanata-simulator')

    def test_missing_simulator_leaves_app_running(self):
        self.assertIn('FAILED_KANATA_ARTIFACT', self.invoke(fail='missing-kanata-simulator'))

    def test_app_scope_skips_all_rust_builds(self):
        self.stub('launchctl', 'exit 1')
        self.stub('pgrep', 'exit 1')
        self.invoke(fail='', status=91, scope='app')
        self.assertFalse((self.root / 'calls').exists())

    def test_only_full_replaces_existing_engine_and_simulator(self):
        source = (SCRIPTS / 'quick-deploy.sh').read_text()
        copy = source.split('# Install full-scope companions', 1)[1].split('\n', 1)[1]
        copy = copy.split('# Remove legacy symlink', 1)[0]
        engine = self.root / 'Kanata Engine.app'
        engine.mkdir()
        for scope, expected in [('app', 'old'), ('full', 'new')]:
            for name in ('new-engine', 'new-sim'):
                (self.root / name).write_text('new')
            installed = [engine / 'kanata', self.root / 'simulator']
            for path in installed:
                path.write_text('old')
            subprocess.run(['/bin/bash', '-euc', copy], check=True, cwd=self.root,
                           env=dict(PATH='/usr/bin:/bin', HOME=str(self.root), BUILD_SCOPE=scope,
                                    KANATA_UNIVERSAL='new-engine', SIMULATOR_SRC='new-sim',
                                    KANATA_ENGINE_MACOS=str(engine), SIMULATOR_DST='simulator'))
            self.assertEqual([p.read_text() for p in installed], [expected, expected])

    def test_skipped_build_preserves_live_owner(self):
        owner = str(os.getpid())
        self.lock.write_text(owner)
        self.assertIn('SKIPPED_CONCURRENT', self.invoke(status=75))
        self.assertEqual(self.lock.read_text(), owner)
        self.assertFalse(self.shared.exists())
        self.assertFalse((self.root / 'prepared').exists())

    def test_skipped_deploy_preserves_both_locks(self):
        owner = str(os.getpid())
        self.lock.write_text(owner)
        self.shared.mkdir()
        marker = self.shared / 'owner'
        marker.write_text(f'pid={owner}\n')
        self.assertIn('SKIPPED_DEPLOY_LOCK', self.invoke(status=75))
        self.assertEqual(self.lock.read_text(), owner)
        self.assertEqual(marker.read_text(), f'pid={owner}\n')
        self.assertFalse((self.root / 'prepared').exists())

    def test_full_deploy_says_when_the_installed_check_was_skipped(self):
        # Only the lines after the install run here; nothing is built or copied.
        script = (SCRIPTS / 'quick-deploy.sh').read_text()
        ending = script[script.index('# Try what was just installed'):]
        for scope, skipped in (('full', True), ('app', False)):
            result = subprocess.run(
                ['bash', '-euo', 'pipefail', '-c', 'log_build_event() { :; }\n' + ending], cwd=self.root,
                env={'PATH': '/usr/bin:/bin', 'WAS_RUNNING': '0', 'BUILD_SCOPE': scope, 'DURATION': '1'},
                capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('Done!', result.stdout)
            self.assertEqual('check SKIPPED' in result.stdout, skipped, result.stdout)
