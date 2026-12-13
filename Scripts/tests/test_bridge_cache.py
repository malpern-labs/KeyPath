"""Drive the CI entry point with a private checkout, runner cache and toolchain."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
LIB = 'libkeypath_kanata_host_bridge.dylib'


class BridgeCacheTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name)
        self.root = base / 'checkout'
        self.cache = base / 'runner cache'
        self.env = dict(PATH=f'{base}:/usr/bin:/bin', HOME=str(base), GITHUB_ACTIONS='true',
                        RUNNER_ENVIRONMENT='self-hosted', KEYPATH_CI_BRIDGE_CACHE=str(self.cache))
        (base / 'python3').symlink_to(sys.executable)
        for name in ('rustc', 'cargo', 'xcrun', 'git'):
            tool = base / name
            tool.write_text("""#!/bin/bash
if [[ "$3" == ls-files ]]; then
    printf '%s\\0' fixture
else
    echo "$@ ${TOOL_VERSION:-1}"
fi
""")
            tool.chmod(0o755)
        for file in ('Scripts/lib/test-bridge.sh', 'Scripts/ci/test-bridge-cache.py'):
            (self.root / file).parent.mkdir(parents=True)
            shutil.copyfile(ROOT / file, self.root / file)
        for file in ('Scripts/lib/submodules.sh', 'Scripts/lib/xcode.sh',
                     'Scripts/test-fixtures/configs/host-bridge-passthru.kbd',
                     'Rust/KeyPathKanataHostBridge/fixture', 'External/kanata/fixture'):
            (self.root / file).parent.mkdir(parents=True, exist_ok=True)
            (self.root / file).touch()
        builder = self.root / 'Scripts/build-kanata-host-bridge.sh'
        builder.write_text(f"""#!/bin/bash
echo build >> calls
[[ -z "$FAIL_BUILD" ]] || exit 17
mkdir -p build/kanata-host-bridge
echo verified > build/kanata-host-bridge/{LIB}
""")
        builder.chmod(0o755)
        (self.root / 'Scripts/verify-kanata-host-bridge.py').write_text("""
from pathlib import Path
import sys, os
with open('calls', 'a') as f:
    print('verify', file=f)
assert Path(sys.argv[1]).read_text().strip() == 'verified'
assert Path(sys.argv[2]).is_file() and sys.argv[3] == '--passthru'
sys.exit(int(os.environ.get('FAIL_VERIFY', '0')))
""")

    def invoke(self, success=True, **options):
        result = subprocess.run(['bash', '-c', 'source Scripts/lib/test-bridge.sh && '
                                 'keypath_prepare_test_bridge "$PWD" && test -f "$KEYPATH_SESSION_TEST_BRIDGE_PATH"'],
                                env={**self.env, **options}, cwd=self.root, capture_output=True,
                                text=True, timeout=8)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        return (self.root / 'calls').read_text().splitlines()

    def test_hit_rechecks_local_copy_and_corruption_rebuilds_before_loading(self):
        self.invoke()
        shutil.rmtree(self.root / 'build')  # Simulate actions/checkout cleaning the workspace.
        self.assertEqual(self.invoke(), ['build', 'verify'])
        self.assertEqual((self.root / 'build/ci-test-bridge' / LIB).read_text(), 'verified\n')
        (self.cache / LIB).write_text('corrupt')
        self.assertEqual(self.invoke(), ['build', 'verify', 'build'])
        (self.cache / 'manifest').unlink()
        self.assertEqual(self.invoke()[-1], 'build')

    def test_failed_verification_rebuilds_and_builder_failure_propagates(self):
        self.invoke()
        self.assertEqual(self.invoke(FAIL_VERIFY='1'), ['build', 'verify', 'build'])
        self.invoke(success=False, FAIL_VERIFY='1', FAIL_BUILD='1')

    def test_invalidate_inputs(self):
        self.invoke()
        for file in ('Rust/KeyPathKanataHostBridge/fixture', 'External/kanata/fixture',
                     'Scripts/lib/xcode.sh'):
            (self.root / file).write_text('changed')
            self.assertEqual(self.invoke()[-1], 'build')
        self.assertEqual(self.invoke(TOOL_VERSION='2')[-1], 'build')
        self.assertEqual(self.invoke(TOOL_VERSION='2', RUSTFLAGS='-Copt-level=2')[-1], 'build')

    def test_hosted_local_and_explicit_paths_do_not_use_cache(self):
        self.invoke(GITHUB_ACTIONS='false')
        self.invoke(RUNNER_ENVIRONMENT='github-hosted')
        self.assertEqual(self.invoke(KEYPATH_SESSION_TEST_BRIDGE_PATH='Scripts/lib/xcode.sh'),
                         ['build', 'build'])
        self.assertFalse(self.cache.exists())

    def test_unwritable_cache_is_optional(self):
        self.cache.touch()
        self.assertEqual(self.invoke(), ['build'])
