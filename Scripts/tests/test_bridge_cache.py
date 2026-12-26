"""Drive the CI entry point with a private checkout, runner cache and toolchain."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest

ROOT = Path(__file__).resolve().parents[2]
LIB = 'libkeypath_kanata_host_bridge.dylib'
HANG = 60  # Seconds. Only stops a hang: CI Macs are shared, and slow is not a failure.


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
if [[ "$1" == status ]]; then
    echo -n "$DIRTY"
    if [[ -f dirty ]]; then echo changed; fi
elif [[ "$1" == rev-parse ]]; then
    echo pin
elif [[ "$3" == rev-parse ]]; then
    echo "${ENGINE_PIN:-pin}"
elif [[ "$3" == ls-files ]]; then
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
if [[ -n "$MUTATE" ]]; then touch dirty; fi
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
                                text=True, timeout=HANG)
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

    def local_setup(self):
        for name in ("GITHUB_ACTIONS", "RUNNER_ENVIRONMENT", "KEYPATH_CI_BRIDGE_CACHE"):
            del self.env[name]
        (self.root / "Scripts/lib/submodules.sh").write_text(
            'keypath_ensure_kanata_submodule() { touch External/kanata/{.git,Cargo.toml}; }\n')
        return Path(self.env["HOME"]) / ".cache/keypath-test-bridge-v1"

    def test_local_worktrees_serialize_cold_build_and_verify_separate_copies(self):
        cache = self.local_setup()
        second = self.root.with_name("second checkout")
        shutil.copytree(self.root, second)

        def prepare(root):
            subprocess.run(["bash", "-c", 'source Scripts/lib/test-bridge.sh && '
                            'keypath_prepare_test_bridge "$PWD" && test -f "$KEYPATH_SESSION_TEST_BRIDGE_PATH"'],
                           cwd=root, env=self.env, capture_output=True, check=True, timeout=HANG)
            return (root / "calls").read_text().strip()

        with ThreadPoolExecutor(2) as pool:
            self.assertCountEqual(pool.map(prepare, (self.root, second)), ["build", "verify"])
        for root in (self.root, second):
            self.assertFalse((cache / LIB).samefile(root / "build/ci-test-bridge" / LIB))
        (cache / LIB).write_text("bad")
        self.assertEqual(self.invoke()[-1], "build")
        self.invoke(success=False, FAIL_VERIFY="1", FAIL_BUILD="1")
        self.assertEqual((self.root / "calls").read_text().splitlines()[-2:], ["verify", "build"])

    def test_local_bypass_does_not_replace_verified_default(self):
        cache = self.local_setup()
        self.invoke()
        manifest = (cache / "manifest").read_bytes()
        for options in (dict(DIRTY="yes"), dict(ENGINE_PIN="other"), dict(CARGO_TARGET_DIR="custom"),
                        dict(CARGO_BUILD_TARGET_DIR="custom"),
                        dict(KEYPATH_KANATA_HOST_BRIDGE_FEATURES="trial"), dict(CI="true"),
                        dict(KEYPATH_LOCAL_BRIDGE_CACHE="0"), dict(RUSTFLAGS="-Copt-level=1")):
            self.assertEqual(self.invoke(**options)[-1], "build")
        self.assertEqual((cache / "manifest").read_bytes(), manifest)
        self.assertEqual(self.invoke()[-1], "verify")
        config = self.root.parent / ".cargo/config.toml"
        config.parent.mkdir()
        config.touch()
        self.assertEqual(self.invoke()[-1], "build")

    def test_local_changed_during_build_does_not_publish(self):
        cache = self.local_setup()
        self.assertEqual(self.invoke(MUTATE="1"), ["build"])
        self.assertFalse((cache / "manifest").exists())

    def test_local_wait_for_stalled_builder_is_bounded(self):
        self.local_setup()
        script = """
import fcntl, runpy
lock = runpy.run_path('Scripts/ci/test-bridge-cache.py')['lock_cache']
with open('lock', 'w') as holder, open('lock', 'w') as waiter:
    fcntl.flock(holder, fcntl.LOCK_EX)
    try:
        lock(waiter.fileno(), timeout=0)
    except TimeoutError:
        pass
    else:
        raise AssertionError('contended lock should time out')
"""
        subprocess.run([sys.executable, "-B", "-c", script], cwd=self.root, env=self.env, check=True, timeout=HANG)

    def test_local_cache_refuses_symlink(self):
        cache = self.local_setup()
        cache.parent.mkdir()
        cache.symlink_to(self.root)
        self.assertEqual(self.invoke(), ["build"])
        self.assertFalse((self.root / "manifest").exists())

    def test_unwritable_cache_is_optional(self):
        self.cache.touch()
        self.assertEqual(self.invoke(), ['build'])

    def rust_target(self, **options):
        result = subprocess.run(
            [sys.executable, '-B', 'Scripts/ci/test-bridge-cache.py', '--rust-tests', self.cache],
            cwd=self.root, env={**self.env, **options}, capture_output=True, check=True,
            text=True, timeout=30)
        return result.stdout.strip()

    def test_ci_records_target_state_without_changing_cargo_path(self):
        metrics = self.root / 'step env'
        self.env['GITHUB_ENV'] = str(metrics)
        self.cache.mkdir()
        target = str(self.cache / 'keypath-rust-tests' / 'products')
        self.assertEqual(self.rust_target(), target)
        self.assertEqual(self.rust_target(), target)
        self.assertEqual(self.rust_target(TOOL_VERSION='2'), target)
        self.assertEqual(self.rust_target(RUNNER_ENVIRONMENT='github-hosted'), '')
        self.assertEqual(self.rust_target(GITHUB_ENV=str(self.root)), target)
        (self.cache / 'keypath-rust-tests' / '.keypath-inputs').unlink()
        self.assertEqual(self.rust_target(), '')
        self.assertEqual(metrics.read_text().splitlines(), [
            f'KEYPATH_RUST_TEST_TARGET={state}'
            for state in ('cold', 'warm', 'inputs changed', 'disabled', 'fallback')
        ])

    def test_ci_times_bridge_verification_rebuild_and_failure(self):
        metrics = self.root / 'step env'
        self.env['GITHUB_ENV'] = str(metrics)
        self.invoke()
        self.invoke()
        self.invoke(FAIL_VERIFY='1')
        self.invoke(success=False, FAIL_VERIFY='1', FAIL_BUILD='1')
        fields = metrics.read_text().splitlines()
        self.assertEqual(len(fields), 8)
        self.assertEqual(fields[::2], [
            f'KEYPATH_TEST_BRIDGE_RESULT={state}'
            for state in ('rebuilt', 'verified hit', 'rebuilt', 'failed')
        ])
        for field in fields[1::2]:
            self.assertRegex(field, r'^KEYPATH_TEST_BRIDGE_TIME=\d+\.\d{2}s$')

    def test_job_summary_reports_metrics_with_spaces_in_path(self):
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        step = workflow.split('    - name: Generate Test Summary\n', 1)[1]
        script = step.split('      run: |\n', 1)[1].split('\n\n  quality-full:', 1)[0]
        summary = self.root / 'runner temp summary.md'
        env = dict(self.env, GITHUB_STEP_SUMMARY=str(summary), RUNNER_NAME='runner-fixture',
                   KEYPATH_TEST_BRIDGE_TIME='0.34s', KEYPATH_TEST_BRIDGE_RESULT='verified hit',
                   KEYPATH_RUST_TEST_TARGET='warm', KEYPATH_RUST_TEST_TIME='1s')
        subprocess.run(['bash', '-eu', '-c', textwrap.dedent(script).replace('${{ matrix.lane }}', 'pr')],
                       cwd=self.root, env=env, check=True, timeout=HANG)
        body = summary.read_text()
        self.assertIn('Runner: `runner-fixture`', body)
        self.assertIn('Rust test target: `warm` · Rust step: `1s`', body)
        self.assertIn('Swift test bridge: `verified hit` · Preparation: `0.34s`', body)
        self.assertIn('SwiftPM scratch: `unknown`', body)

    def test_rust_tests_reuse_only_matching_products(self):
        self.cache.mkdir()
        target = self.cache / 'keypath-rust-tests' / 'products'
        self.assertEqual(self.rust_target(), str(target))
        marker = target / 'product'
        marker.touch()
        self.assertEqual(self.rust_target(), str(target))
        self.assertTrue(marker.exists())
        (self.root / 'External/kanata/fixture').write_text('new engine')
        self.assertEqual(self.rust_target(), str(target))
        self.assertFalse(marker.exists())
        marker.touch()
        self.assertEqual(self.rust_target(TOOL_VERSION='2'), str(target))
        self.assertFalse(marker.exists())
        marker.touch()
        du = self.cache.parent / 'du'
        du.write_text('#!/bin/bash\necho 4194305\n')
        du.chmod(0o755)
        self.assertEqual(self.rust_target(TOOL_VERSION='2'), str(target))
        self.assertFalse(marker.exists())

    def test_rust_tests_fall_back_on_hosted_or_unsafe_cache(self):
        self.assertEqual(self.rust_target(RUNNER_ENVIRONMENT='github-hosted'), '')
        self.assertFalse(self.cache.exists())
        self.cache.mkdir()
        (self.cache / 'keypath-rust-tests').symlink_to(self.root)
        self.assertEqual(self.rust_target(), '')
        self.assertTrue((self.root / 'External/kanata/fixture').exists())

    def test_rust_tests_leave_unmarked_directories_alone(self):
        product = self.cache / 'keypath-rust-tests' / 'unrelated'
        product.parent.mkdir(parents=True)
        product.touch()
        self.assertEqual(self.rust_target(), '')
        self.assertTrue(product.is_file())

    def test_rust_tests_recover_from_interrupted_preparation_and_eviction(self):
        cache = self.cache / 'keypath-rust-tests'
        cache.mkdir(parents=True)
        target = cache / 'products'
        self.assertEqual(self.rust_target(), str(target))
        (cache / '.keypath-inputs').write_text('')
        stale = target / 'stale'
        stale.touch()
        self.assertEqual(self.rust_target(), str(target))
        self.assertFalse(stale.exists())
