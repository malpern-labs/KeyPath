#!/usr/bin/env python3
"""Try the installed KeyPath the way a person would, then put everything back.

Run it after an install. With no options it takes about 20 seconds and types
nothing: it changes a setting, a pack option and three custom rules through the
installed CLI and waits for the running engine to load them.

--typing also presses real keys on the ESP32 test keyboard and reads what
arrives in the HID capture window: Tap, Hold, Double Tap, Triple Tap, fast typing, a rule
saved while typing, a restart, and the keyboard unplugged with a key held down.

The rules folder is backed up first with the product's own `config backup`,
restored at the end, and compared byte for byte. If that ever fails, the script
exits 70 and names the backup. While someone is using this Mac it does nothing
and exits 75.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HOME = Path.home()
RULES = HOME / '.config/keypath'
PENDING = HOME / '.local/state/keypath/installed-check-backup'
EVIDENCE = HOME / 'Library/Logs/KeyPath/typing-check'
RULE_FILES = ('CustomRules.json', 'RuleCollections.json', 'installed-packs.json',
              'keypath-apps.kbd', 'keypath.kbd')
PACK = 'Caps Lock Remap'

# Temporary rules on ordinary letters, so the typing also mixes them with
# untouched keys. J types z; D is d, or Shift when held; K is k, y twice, or x three times.
RULES_UNDER_TEST = (
    ('j', ['z']),
    ('d', ['--tap', 'd', '--hold', 'lsft', '--tap-timeout', '200']),
    ('k', ['--action', json.dumps({'keystroke': {'key': 'k'}}), '--behavior', json.dumps(
        {'tapOrTapDance': {'tapDance': {'_0': {'windowMs': 200, 'steps': [
            {'label': 'Single tap', 'action': {'keystroke': {'key': 'k'}}},
            {'label': 'Double tap', 'action': {'keystroke': {'key': 'y'}}},
            {'label': 'Triple tap', 'action': {'keystroke': {'key': 'x'}}}]}}}})]),
)


class Failure(Exception):
    pass


class NotNow(Failure):
    """Nothing was tried."""


def require(condition, message):
    if not condition:
        raise Failure(message)


def wait_until(probe, seconds, message):
    """Poll `probe` until it returns something true; its last value is returned."""
    deadline = time.monotonic() + seconds
    while True:
        value = probe()
        if value:
            return value
        require(time.monotonic() < deadline, message)
        time.sleep(0.1)


ENGINE_NOT_ANSWERING = 'Could not connect to Kanata TCP server'
ENGINE_ANSWERS_WITHIN = 20  # seconds


class KeyPath:
    def __init__(self, app):
        self.cli_path = str(app / 'Contents/MacOS/keypath-cli')

    def cli(self, *arguments, fails=False):
        result = subprocess.run([self.cli_path, *arguments, '--json', '--quiet'],
                                capture_output=True, text=True, timeout=60)
        require(fails or result.returncode == 0, 'keypath-cli %s failed: %s' % (
            ' '.join(arguments[:3]), (result.stderr or result.stdout).strip()[-600:]))
        try:
            return json.loads(result.stdout or result.stderr)['data' if result.stdout else 'error']
        except json.JSONDecodeError:
            raise Failure('keypath-cli %s did not print one JSON answer:\n%s' % (
                ' '.join(arguments[:3]), result.stdout.strip()[-600:]))

    def status(self):
        return self.cli('status', fails=True)

    def wait_running(self, seconds=30):
        try:
            wait_until(lambda: self.status().get('state') == 'running', seconds, '')
        except Failure:
            status = self.status()
            raise Failure('remapping is not running: ' + (
                status.get('failure') or status.get('message') or str(status.get('state'))))

    def apply(self, *arguments):
        """Make a change and load it. The CLI fails unless the engine itself
        says that it loaded the new configuration."""
        # Just after KeyPath starts, status says running a moment before the
        # engine accepts connections. That is a wait, not a failure.
        deadline = time.monotonic() + ENGINE_ANSWERS_WITHIN
        while True:
            try:
                return self.cli(*arguments, '--apply')
            except Failure as failure:
                if ENGINE_NOT_ANSWERING not in str(failure) or time.monotonic() >= deadline:
                    raise
                time.sleep(0.5)


def digests(folder):
    return {name: hashlib.sha256((folder / name).read_bytes()).hexdigest()
            for name in RULE_FILES if (folder / name).exists()}


def idle_seconds():
    text = subprocess.check_output(['/usr/sbin/ioreg', '-c', 'IOHIDSystem'], text=True)
    return next(int(line.split()[-1]) for line in text.splitlines() if 'HIDIdleTime' in line) / 1e9


# MARK: - Without a keyboard

def check_setting(keypath):
    def hint_delay():
        settings = keypath.cli('settings', 'list')
        rows = settings if isinstance(settings, list) else settings['settings']
        return next(str(row['value']) for row in rows if row['name'] == 'hint-delay')

    original = hint_delay()
    changed = '350' if original != '350' else '500'
    try:
        keypath.cli('settings', 'set', 'hint-delay=' + changed)
        require(hint_delay() == changed, 'a changed setting did not stick')
    finally:
        keypath.cli('settings', 'set', 'hint-delay=' + original)
    require(hint_delay() == original, 'the setting did not go back to ' + original)


def check_rules_reach_engine(keypath):
    for key, arguments in RULES_UNDER_TEST[:-1]:
        keypath.cli('rule', 'add', key, *arguments, '--title', 'Installed-app check')
    key, arguments = RULES_UNDER_TEST[-1]
    keypath.apply('rule', 'add', key, *arguments, '--title', 'Installed-app check')
    config = (RULES / 'keypath.kbd').read_text()
    for alias in ('beh_base_d (tap-hold', 'beh_base_k (tap-dance'):
        require(alias in config, 'the saved configuration has no ' + alias)


def check_pack_option(keypath):
    keypath.apply('pack', 'configure', PACK, '--setting', 'tap=esc')
    require(re.search(r'beh_base_caps \(tap-hold\S* \S+ \S+\s+esc\b', (RULES / 'keypath.kbd').read_text()),
            'the saved configuration does not make a Caps Lock tap Escape')


# MARK: - With the test keyboard

USAGE = {letter: 4 + index for index, letter in enumerate('abcdefghijklmnopqrstuvwxyz')}
USAGE[' '] = 0x2C


def typed(text, every=60, hold=20, start=0):
    """Presses for `text`: (key, down ms, up ms)."""
    return [(key, start + index * every, start + index * every + hold)
            for index, key in enumerate(text)]


SENTENCE = 'a kind dad jumped and the duck did a quick dive '

SCENARIOS = (
    # name, key presses, text expected
    ('Tap', typed('jdk', every=500, hold=50), 'zdk'),
    ('Hold', [('d', 0, 700), ('a', 350, 400), ('b', 500, 550), ('c', 900, 950)], 'ABc'),
    ('Double Tap', [('k', 0, 40), ('k', 110, 150), ('k', 900, 940), ('k', 1500, 1540)], 'ykk'),
    ('Triple Tap', [('k', 0, 40), ('k', 110, 150), ('k', 220, 260), ('k', 1000, 1040),
                    ('a', 1600, 1640)], 'xka'),
    ('Fast typing', typed(SENTENCE * 3), SENTENCE.replace('j', 'z') * 3),
    ('Fast typing with keys overlapping', typed(SENTENCE * 3, every=70, hold=95),
     SENTENCE.replace('j', 'z') * 3),
)


def keyboard_script(run, presses):
    import zlib
    moments = sorted({time for _, down, up in presses for time in (down, up)})
    lines = []
    for moment in moments:
        held = [USAGE[key] for key, down, up in presses if down <= moment < up]
        require(len(held) <= 6, 'too many keys held at once')
        lines.append('%d 0 %s' % (moment * 1000, ' '.join(map(str, held + [0] * (6 - len(held))))))
    payload = '\n'.join(lines) + '\n'
    return 'KPHID1 %s %d 1 %d %08x\n%s' % (
        run, len(lines), (moments[-1] + 500) * 1000, zlib.crc32(payload.encode()) & 0xFFFFFFFF, payload)


class TestKeyboard:
    """The ESP32 fixture and the capture window, from the fixture branch's tools."""

    def __init__(self, tools):
        client = tools / 'pico-hid-fixture-client'
        self.window = tools / 'hid-capture-jig-client'
        self.window_tool = tools / 'hid-capture-jig-tool'
        require(client.exists() and self.window.exists(),
                'the test keyboard tools are not in %s (set KEYPATH_HID_TOOLS)' % tools)
        loader = importlib.machinery.SourceFileLoader('hid_fixture_client', str(client))
        module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        sys.dont_write_bytecode = True
        loader.exec_module(module)
        self.device = module.FixtureClient(os.environ.get('KEYPATH_FIXTURE_HOST', 'keypath-hid-fixture.local'),
                                           fixture_token())
        require(hasattr(self.device, 'unplug'), 'the test keyboard tools in %s are too old' % tools)
        status = self.device.status()
        require(status['state'] not in ('loaded', 'armed', 'running'), 'someone else is using the test keyboard')
        require(status['usbMounted'], 'the test keyboard is not connected by USB')
        require(status['silent'], 'the test keyboard is not silent; tap its screen once')
        self.device = module.FixtureClient(status['address'], self.device.token)
        self.opened = subprocess.run(['/usr/bin/pgrep', '-x', 'HIDCaptureJig'], capture_output=True).returncode != 0
        subprocess.run([str(self.window_tool), 'open'], check=True, capture_output=True, timeout=300)
        self.runs = 0

    def ask_window(self, *arguments):
        result = subprocess.run([str(self.window), *arguments], capture_output=True, text=True, timeout=20)
        try:
            return json.loads(result.stdout)
        except json.JSONDecodeError:
            raise Failure('the capture window did not answer: ' + result.stderr.strip()[-300:])

    def begin(self, presses, delay=400):
        self.runs += 1
        run = 'installed-%d-%d' % (os.getpid(), self.runs)
        self.device.load_script(keyboard_script(run, presses))
        self.device.arm(run)
        self.ask_window('focus')
        with tempfile.NamedTemporaryFile('w', suffix='.txt') as expected:
            expected.write('-')
            expected.flush()
            armed = self.ask_window('arm', '--run-id', run, '--expected', expected.name,
                                    '--timeout-ms', '120000', '--demo-mode')
        # Never press a key unless the capture window will be the one to get it.
        require(armed.get('ok'), 'the capture window is not in front: %s' % armed.get('message'))
        self.device.start(run, delay)
        return (delay + max(up for _, _, up in presses)) / 1000

    def watch(self, seconds):
        """Watch the window while keys are pressed. If another window comes to
        the front, stop pressing keys at once: they would land there."""
        end = time.monotonic() + seconds
        while True:
            capture = self.ask_window('status')['snapshot']
            if not capture['focused']:
                self.device.abort()
                raise Failure('another window came to the front, so typing stopped; run it again')
            if time.monotonic() >= end:
                return capture
            time.sleep(0.1)

    def close(self):
        try:
            self.device.abort()
        except Exception:  # The keyboard releases everything by itself if it lost us.
            pass
        if self.opened:
            self.ask_window('quit')


def check_typing(keypath, keyboard, presses, expected):
    check_capture(keyboard.watch(keyboard.begin(presses) + 0.8), expected)


# D held down long enough to be Shift, which must not stay down afterwards.
HELD_SHIFT = [('d', 0, 2500)]


def check_still_works(keypath, keyboard):
    wait_until(lambda: keyboard.device.status()['usbMounted'], 10, 'the test keyboard did not come back')
    keypath.wait_running()
    time.sleep(3)  # A keyboard that just arrived is mapped within about 2.5 s.
    check_typing(keypath, keyboard, typed('jab', every=500, hold=50), 'zab')


def check_unplug(keypath, keyboard):
    seconds = keyboard.begin(HELD_SHIFT)
    keyboard.watch(1.4)
    keyboard.device.unplug(2000)
    check_capture(keyboard.watch(seconds + 1.4), '')
    check_still_works(keypath, keyboard)


def check_restart(keypath, keyboard):
    seconds = keyboard.begin(HELD_SHIFT)
    keyboard.watch(1.4)
    with ThreadPoolExecutor() as background:
        restart = background.submit(keypath.cli, 'service', 'restart')
        capture = keyboard.watch(seconds + 0.4)
        restart.result()
    # While remapping is off macOS repeats the held key itself. A capital would
    # mean KeyPath left Shift down.
    require(not capture['received'].strip('d'), 'Shift stayed down: %r' % capture['received'])
    require(not capture['pressedKeyCodes'] and not capture['activeModifiers'], 'a key stayed down')
    check_still_works(keypath, keyboard)


def check_save_while_typing(keypath, keyboard):
    seconds = keyboard.begin(typed(SENTENCE * 3))
    with ThreadPoolExecutor() as background:
        save = background.submit(keypath.apply, 'rule', 'add', 'f16', 'f17')
        keyboard.watch(seconds)
        require(save.done(), 'the save took longer than the typing, so this proved nothing')
        save.result()
    check_capture(keyboard.watch(0.8), SENTENCE.replace('j', 'z') * 3)


INTERRUPTIONS = (
    ('A rule saved while typing', check_save_while_typing),
    ('Unplugged with a key held down', check_unplug),
    ('Restarted with a key held down', check_restart),
)


def fixture_token():
    if os.environ.get('KEYPATH_FIXTURE_TOKEN'):
        return os.environ['KEYPATH_FIXTURE_TOKEN']
    text = subprocess.run(['sops', '-d', str(HOME / 'dotfiles/secrets.env')],
                          capture_output=True, text=True).stdout
    for line in text.splitlines():
        if line.startswith('KEYPATH_FIXTURE_TOKEN='):
            return line.partition('=')[2]
    raise Failure('KEYPATH_FIXTURE_TOKEN is not available')


def keep_evidence(capture):
    """Every key that arrived, and KeyPath's own log of the same seconds. The log
    is rewritten within minutes of typing, and a fault that shows once in a dozen
    runs cannot be studied without both."""
    folder = EVIDENCE / time.strftime('%Y%m%d-%H%M%S')
    try:
        folder.mkdir(parents=True)
        (folder / 'capture.json').write_text(json.dumps(capture, indent=1))
        for log in (HOME / 'Library/Logs/KeyPath').glob('keypath-debug.log*'):
            shutil.copy2(log, folder)
    except OSError as error:
        return 'nothing, because %s' % error
    return str(folder)


def check_capture(capture, expected):
    require(capture['focused'], 'the capture window lost focus')
    if capture['received'] != expected:
        raise Failure('typed text is wrong\n  expected %r\n  received %r\n  kept for study: %s'
                      % (expected, capture['received'], keep_evidence(capture)))
    require(not capture['pressedKeyCodes'] and not capture['activeModifiers'], 'a key stayed down')
    require(not capture['repeatEvents'], 'a key repeated by itself')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--app', type=Path, default=Path('/Applications/KeyPath.app'))
    parser.add_argument('--typing', action='store_true', help='also press keys on the ESP32 test keyboard')
    parser.add_argument('--now', action='store_true', help='run even if someone used this Mac in the last minute')
    arguments = parser.parse_args()
    keypath = KeyPath(arguments.app)

    require(not PENDING.exists(), 'an earlier check was cut off. Restore your rules with '
            '`keypath-cli config restore %s --reload`, then delete that folder' % PENDING)
    if not arguments.now and idle_seconds() < 60:
        raise NotNow('someone is using this Mac; try later, or pass --now')
    keypath.wait_running(45)  # KeyPath may have only just been opened.
    if handled_keys() & {key for key, _ in RULES_UNDER_TEST}:
        raise NotNow('a rule or pack already uses J, D or K, and this check needs those keys')

    for name in ('SIGTERM', 'SIGHUP'):
        signal.signal(getattr(signal, name), lambda number, _: sys.exit(128 + number))
    # Kept where a restart does not clear it, and complete once it has this name.
    partial = PENDING.with_name(PENDING.name + '.partial')
    shutil.rmtree(partial, ignore_errors=True)
    partial.parent.mkdir(parents=True, exist_ok=True)
    keypath.cli('config', 'backup', '--output', str(partial))
    partial.rename(PENDING)
    before = digests(PENDING)
    keyboard = None
    try:
        step('A setting changes and goes back', check_setting, keypath)
        step('New rules reach the running engine', check_rules_reach_engine, keypath)
        if pack_is_on(keypath):
            step('A pack option reaches the running engine', check_pack_option, keypath)
        else:
            print('⏭️  A pack option: skipped, because %s is off' % PACK, flush=True)
        if arguments.typing:
            time.sleep(4)  # The app may load the saved files once more by itself.
            keyboard = TestKeyboard(Path(os.environ.get(
                'KEYPATH_HID_TOOLS', HOME / 'local-code/keypath-worktrees/hid-fixture/Scripts/lab')))
            for name, presses, expected in SCENARIOS:
                step(name, check_typing, keypath, keyboard, presses, expected)
            for name, check in INTERRUPTIONS:
                step(name, check, keypath, keyboard)
    finally:
        try:
            if keyboard:
                keyboard.close()
        except Exception as error:
            print('⚠️  The capture window may still be open: %s' % error, file=sys.stderr)
        restore(keypath, before)
        shutil.rmtree(PENDING)
        # Said even after a failure: a check must not leave KeyPath off unnoticed.
        step('Your rules are back and remapping is running', check_back_to_normal, keypath)
    if arguments.typing:
        # release-installed-checks.sh looks for this line: without it no key was pressed.
        print('✅ Checked with real key presses: %d steps' % (len(SCENARIOS) + len(INTERRUPTIONS)), flush=True)


def handled_keys():
    """Keys in the saved configuration, from your own rules and from packs."""
    _, _, rest = (RULES / 'keypath.kbd').read_text().partition('(defsrc')
    lines = rest.partition('\n)')[0].splitlines()
    return {key for line in lines for key in line.partition(';;')[0].split()}


def pack_is_on(keypath):
    listed = keypath.cli('pack', 'list')
    packs = listed if isinstance(listed, list) else listed['packs']
    return any(pack['name'] == PACK and pack['isInstalled'] for pack in packs)


def check_back_to_normal(keypath):
    keypath.wait_running()
    keypath.cli('service', 'reload')


def restore(keypath, before):
    try:
        # Files only. Loading them is a separate step, so that a stopped engine
        # is never reported as lost rules.
        keypath.cli('config', 'restore', str(PENDING))
        changed = [name for name, digest in before.items() if digests(RULES).get(name) != digest]
        require(not changed, 'these files differ from before: ' + ', '.join(changed))
    except BaseException as error:
        print('❌ YOUR RULES MAY HAVE CHANGED: %s\n   The backup is %s' % (error, PENDING), file=sys.stderr)
        os._exit(70)


def step(name, action, *arguments):
    start = time.monotonic()
    try:
        action(*arguments)
    except Exception as error:
        print('❌ %s: %s' % (name, error), flush=True)
        raise SystemExit(1)
    print('✅ %s (%.0fs)' % (name, time.monotonic() - start), flush=True)


if __name__ == '__main__':
    try:
        main()
    except Failure as error:
        not_now = isinstance(error, NotNow)
        print(('⚠️  Nothing was checked: ' if not_now else '❌ ') + str(error), file=sys.stderr)
        sys.exit(75 if not_now else 1)
