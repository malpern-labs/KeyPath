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

        # Never run the install portion, even if a test unexpectedly succeeds.
        source, marker, _ = (SCRIPTS / 'quick-deploy.sh').read_text().partition('# Copy binary to app bundle')
        self.assertTrue(marker)
        source = source.replace('/Applications/${APP_NAME}.app', '$PROJECT_DIR/KeyPath.app')
        (scripts / 'quick-deploy.sh').write_text(source + 'exit 91\n')
        for name in ('launchctl', 'pgrep', 'pkill', 'open'):
            self.stub(name, 'echo "$0 $*" >> touched-app\nexit 1')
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

    def invoke(self, fail='swift', status=1):
        result = subprocess.run(
            ['/bin/bash', 'Scripts/quick-deploy.sh'], cwd=self.root, timeout=10,
            env=dict(PATH=f'{self.root}:/usr/bin:/bin', HOME=str(self.root),
                     KEYPATH_DEPLOY_LOCK_DIR=str(self.shared), FAIL=fail,
                     KEYPATH_QUICK_DEPLOY_BUILD_SCOPE='full'),
            capture_output=True, text=True)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        self.assertFalse((self.root / 'touched-app').exists())
        return (self.root / '.build/build-stats.log').read_text()

    def test_swift_failure_leaves_app_running(self):
        self.assertIn('BUILD_FAILED', self.invoke())
        self.assertFalse(self.lock.exists())
        self.assertFalse(self.shared.exists())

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
                         ['bridge', 'launchctl', 'stop'])
        self.assertFalse(self.lock.exists())
        self.assertFalse(self.shared.exists())

    def test_skipped_build_preserves_live_owner(self):
        owner = str(os.getpid())
        self.lock.write_text(owner)
        self.assertIn('SKIPPED_CONCURRENT', self.invoke(status=0))
        self.assertEqual(self.lock.read_text(), owner)
        self.assertFalse(self.shared.exists())
        self.assertFalse((self.root / 'prepared').exists())

    def test_skipped_deploy_preserves_both_locks(self):
        owner = str(os.getpid())
        self.lock.write_text(owner)
        self.shared.mkdir()
        marker = self.shared / 'owner'
        marker.write_text(f'pid={owner}\n')
        self.assertIn('SKIPPED_DEPLOY_LOCK', self.invoke(status=0))
        self.assertEqual(self.lock.read_text(), owner)
        self.assertEqual(marker.read_text(), f'pid={owner}\n')
        self.assertFalse((self.root / 'prepared').exists())
