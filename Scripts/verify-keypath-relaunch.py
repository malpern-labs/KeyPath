#!/usr/bin/env python3
"""Restart installed KeyPath once and verify the local session and saved rules."""

import argparse
import json
import os
from pathlib import Path
import runpy
import signal
import subprocess
import sys
import time

APP = Path('/Applications/KeyPath.app')
EXE = str(APP.resolve() / 'Contents/MacOS/KeyPath')
RUNTIME = runpy.run_path(str(Path(__file__).with_name('verify-session-runtime.py')))


def rules():
    directory = Path(RUNTIME['canonical_config'](os.getuid())).parent
    result = {}
    for name in ('keypath.kbd', 'CustomRules.json', 'RuleCollections.json'):
        try:
            result[name] = (directory / name).read_bytes()
        except FileNotFoundError:
            if name == 'keypath.kbd':
                raise
            result[name] = None
    return result


def session():
    result = subprocess.check_output(
        [APP / 'Contents/MacOS/keypath-cli', 'doctor', '--json'], timeout=5, stderr=subprocess.PIPE)
    data = json.loads(result)['data']
    if data['ready'] is not True or data['state'] != 'running' or data['issues'] or not data['ok']:
        raise ValueError('KeyPath doctor did not report a healthy session')
    parent, worker, _ = RUNTIME['verify'](EXE, os.getuid())
    if (parent, worker) != (data['appPID'], data['workerPID']):
        raise ValueError('doctor and installed session disagree')
    return parent, worker


def stopped(old, *, probe=os.kill, discover=RUNTIME['discover']):
    # Both processes use the same bundle. LaunchServices can deliver open
    # to a worker still cleaning up after its parent exited.
    for pid in old:
        try:
            probe(pid, 0)
        except ProcessLookupError:
            continue
        return False
    return not discover(EXE, os.getuid())


def restart(old, *, terminate, drained, launch, check, now=time.monotonic, pause=time.sleep):
    terminate(old[0])
    deadline = now() + 30
    while True:
        try:
            if drained(old):
                break
        except (ValueError, OSError, subprocess.SubprocessError):
            # A process can exit between enumeration and identity checks.
            if now() >= deadline:
                raise
        if now() >= deadline:
            raise TimeoutError('shutdown timed out, no launch attempted')
        pause(0.2)
    print('Shutdown complete. Requesting one background launch.', flush=True)
    launch()
    deadline = now() + 40
    while True:
        try:
            new = check()
            if not set(old).isdisjoint(new):
                raise ValueError('old session PID still present')
            break
        except (ValueError, KeyError, OSError, subprocess.SubprocessError):
            if now() >= deadline:
                raise
            pause(1)
    pause(5)
    if check() != new:
        raise ValueError('session changed during stability check')
    return new


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--restart', required=True, action='store_true',
                        help='briefly interrupt remapping on this Mac')
    parser.parse_args()
    if sys.platform != 'darwin' or os.getuid() != os.stat('/dev/console').st_uid or os.getuid() == 0:
        parser.error('run as the logged-in macOS console user')
    subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', APP], check=True)
    before = rules()
    old = session()
    print(f'Verified parent and worker {old}', flush=True)
    new = restart(old, terminate=lambda pid: os.kill(pid, signal.SIGTERM),
                  drained=stopped, launch=lambda: subprocess.run(
                      ['/usr/bin/open', '-g', APP], check=True, timeout=10), check=session)
    if rules() != before:
        raise ValueError('saved configuration changed during restart')
    print(f'First launch healthy. Parent and worker {new}. Saved rules unchanged.')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f'Relaunch verification failed: {error}')
