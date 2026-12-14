"""Reuse a verified test dylib locally or per runner. Cargo products stay runner-only."""
from contextlib import ExitStack
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time

BRIDGE = Path("Rust/KeyPathKanataHostBridge")
ENGINE = Path("External/kanata")
LIB = "libkeypath_kanata_host_bridge.dylib"
BUILDER = Path("Scripts/build-kanata-host-bridge.sh")
VERIFY = Path("Scripts/verify-kanata-host-bridge.py")
FIXTURE = Path("Scripts/test-fixtures/configs/host-bridge-passthru.kbd")
LOCAL = Path("build/ci-test-bridge") / LIB


def record_metrics(**fields):
    # Keep stdout reserved for the Cargo target path. Only report fixed labels
    # and measured durations, never error text, paths or fingerprint inputs.
    output = os.environ.get("GITHUB_ENV")
    if output and os.environ.get("GITHUB_ACTIONS") == "true":
        try:
            with open(output, "a", encoding="utf-8") as stream:
                for name, value in fields.items():
                    print(f"{name}={value}", file=stream)
        except OSError as error:
            print(f"CI metrics unavailable: {error}", file=sys.stderr)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def tool_identity(command):
    # ld prints its version on stderr. Ignore timestamped SDK diagnostics otherwise.
    stderr = subprocess.STDOUT if command == "xcrun ld -v" else subprocess.PIPE
    return subprocess.check_output(command.split(), stderr=stderr, timeout=15).decode()


SCRIPTS = (BUILDER, VERIFY, FIXTURE, Path("Scripts/ci/test-bridge-cache.py"),
           Path("Scripts/lib/test-bridge.sh"), Path("Scripts/lib/submodules.sh"),
           Path("Scripts/lib/xcode.sh"))


def fingerprint():
    inputs = list(SCRIPTS)
    for directory in (BRIDGE, ENGINE, Path("Rust/.cargo"), Path(".cargo")):
        if directory.is_dir():
            files = subprocess.check_output(
                ["git", "-C", directory, "ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", "."]
            )
            inputs.extend(directory / os.fsdecode(name) for name in files.split(b"\0") if name)
    commands = ("git rev-parse HEAD:External/kanata", "git -C External/kanata rev-parse HEAD",
                "rustc -vV", "cargo -Vv", "xcrun ld -v", "xcrun clang --version",
                "xcrun --show-sdk-path", "xcrun --show-sdk-build-version")
    identity = {
        "files": {str(path): sha(path) for path in inputs},
        "tools": {cmd: tool_identity(cmd) for cmd in commands},
        "env": {k: v for k, v in os.environ.items() if k.startswith(
            ("RUST", "CARGO_", "CC", "CXX", "AR_", "CFLAGS", "LDFLAGS", "SDKROOT", "KEYPATH_SDKROOT",
             "DEVELOPER_DIR", "MACOSX_DEPLOYMENT_TARGET", "KEYPATH_KANATA_HOST_BRIDGE_FEATURES"))},
    }
    return hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()


def restore(cache, key):
    # Verify and load the exact job-local copy that Swift tests will use.
    shutil.copyfile(cache / LIB, LOCAL)
    if (cache / "manifest").read_bytes() != f"{key} {sha(LOCAL)}".encode():
        return False
    subprocess.run([sys.executable, VERIFY, LOCAL, FIXTURE, "--passthru"], check=True, timeout=15)
    return True


def save(cache, key):
    cache.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache) as directory:
        stage = Path(directory)
        shutil.copyfile(LOCAL, stage / LIB)
        (stage / "manifest").write_text(f"{key} {sha(LOCAL)}")
        # Publish the manifest last. Interrupted updates fail the digest check.
        (stage / LIB).replace(cache / LIB)
        (stage / "manifest").replace(cache / "manifest")


def local_key():
    # Cargo config can redirect the target or patch dependencies outside the checkout.
    root = Path.cwd()
    configs = [Path.home() / ".cargo", BRIDGE / ".cargo", BRIDGE.parent / ".cargo",
               *(p / ".cargo" for p in (root, *root.parents))]
    if any(k.startswith(("CARGO_", "RUSTC", "RUSTFLAGS")) for k in os.environ):
        raise OSError("Cargo or Rust environment override")
    if any((d / name).exists() for d in configs for name in ("config", "config.toml")):
        raise OSError("Cargo configuration")
    if not (ENGINE / "Cargo.toml").is_file() or not (ENGINE / ".git").exists():
        raise OSError("missing Kanata checkout")
    if tool_identity("git rev-parse HEAD:External/kanata") != tool_identity("git -C External/kanata rev-parse HEAD"):
        raise OSError("Kanata pin mismatch")
    # Swift-only edits are safe. Include staged, untracked and ignored Rust inputs.
    for cwd, paths in ((root, [*SCRIPTS, BRIDGE, f":(exclude){BRIDGE}/target"]),
                       (ENGINE, [".", ":(exclude)target"])):
        if subprocess.check_output(["git", "status", "--porcelain", "--ignored",
                                    "--untracked-files=normal", "--", *paths], cwd=cwd, timeout=15):
            raise OSError("modified build inputs")
    return fingerprint()


def lock_cache(fd, timeout=180):
    # The Swift runner deadline starts later. A wedged builder must not tie
    # up every build-slot indefinitely.
    deadline = time.monotonic() + timeout
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return
        except BlockingIOError:
            if time.monotonic() >= deadline:
                raise TimeoutError("timed out waiting for local test bridge")
            time.sleep(0.25)


def prepare_local():
    # One private slot per account. Serialize cold misses across sibling worktrees.
    LOCAL.parent.mkdir(parents=True, exist_ok=True)
    cache = Path.home() / ".cache" / "keypath-test-bridge-v1"
    with ExitStack() as stack:
        try:
            key = local_key()
            cache.mkdir(mode=0o700, parents=True, exist_ok=True)
            info = cache.lstat()
            if cache.is_symlink() or info.st_uid != os.getuid() or info.st_mode & 0o077:
                raise OSError("unsafe cache directory")
            fd = os.open(cache / "lock", os.O_CREAT | os.O_WRONLY | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
            stack.callback(os.close, fd)
            lock_cache(fd)
            for name in (LIB, "manifest"):
                entry = cache / name
                if os.path.lexists(entry) and not stat.S_ISREG(entry.lstat().st_mode):
                    raise OSError("unexpected file in cache")
            if key != local_key():
                key = None
        except (OSError, subprocess.SubprocessError, UnicodeError) as error:
            print(f"Local test bridge cache unavailable: {error}", file=sys.stderr)
            key = None
        if key:
            return prepare(cache, key)
    print("Local test bridge cache bypassed", flush=True)
    subprocess.run([BUILDER], check=True)
    shutil.copyfile(Path("build/kanata-host-bridge") / LIB, LOCAL)
    return "bypassed"


def prepare(cache, local_key_at_start=None):
    LOCAL.parent.mkdir(parents=True, exist_ok=True)
    key = local_key_at_start
    try:
        key = key or fingerprint()
        if restore(cache, key):
            print("Test bridge cache hit (verified)")
            return "verified hit"
    except (OSError, subprocess.SubprocessError, UnicodeError) as error:
        print(f"Test bridge cache unavailable: {error}", file=sys.stderr)

    print("Test bridge cache miss, rebuilding", flush=True)
    built = Path("build/kanata-host-bridge")
    # Force the normal builder's compile and passthrough check even on a reused checkout.
    (built / "host-bridge-cache.info").unlink(missing_ok=True)
    subprocess.run([BUILDER], check=True)
    shutil.copyfile(built / LIB, LOCAL)
    if key:
        try:
            if not local_key_at_start or key == local_key():
                save(cache, key)
        except (OSError, subprocess.SubprocessError, UnicodeError) as error:
            print(f"Test bridge cache write skipped: {error}", file=sys.stderr)
    return "rebuilt"


def rust_test_target(workspace):
    # The runner executes one job at a time. Only manage this dedicated sibling
    # of the checkout, never a caller's Cargo target or the Swift bridge cache.
    cache = workspace / "keypath-rust-tests"
    target = cache / "products"
    stamp = cache / ".keypath-inputs"
    if os.environ.get("RUNNER_ENVIRONMENT") != "self-hosted" or not workspace.is_absolute():
        return "disabled"
    try:
        if cache.is_symlink() or target.is_symlink() or stamp.is_symlink():
            raise OSError("unexpected symlink")
        key = fingerprint()
        state = "cold"
        cache.mkdir(exist_ok=True)
        if not stamp.is_file() and any(cache.iterdir()):
            raise OSError("unmarked directory")
        if target.is_dir():
            if stamp.read_text() != key:
                state = "inputs changed"
            elif int(subprocess.check_output(["du", "-sk", target], timeout=15).split()[0]) > 4 * 1024**2:
                state = "over 4 GiB"
            else:
                state = "warm"
            if state != "warm":
                # A cancellation during removal must leave a stale marker,
                # even if the next build switches back to the previous inputs.
                stamp.write_text("")
                shutil.rmtree(target)
        if state != "warm":
            stamp.write_text(key)
        target.mkdir(exist_ok=True)
    except (OSError, subprocess.SubprocessError, ValueError, IndexError) as error:
        print(f"Rust test cache unavailable, using checkout: {error}", file=sys.stderr)
        return "fallback"
    print(f"Rust test target: {state}", file=sys.stderr)
    print(target)
    return state


if __name__ == "__main__":
    if sys.argv[1] == "--rust-tests":
        record_metrics(KEYPATH_RUST_TEST_TARGET=rust_test_target(Path(sys.argv[2])))
    else:
        started = time.monotonic()
        result = "failed"
        try:
            if sys.argv[1] == "--local":
                result = prepare_local()
                print(f"Local test bridge: {result} in {time.monotonic() - started:.2f}s")
            else:
                result = prepare(Path(sys.argv[1]))
        finally:
            record_metrics(KEYPATH_TEST_BRIDGE_RESULT=result,
                           KEYPATH_TEST_BRIDGE_TIME=f"{time.monotonic() - started:.2f}s")
