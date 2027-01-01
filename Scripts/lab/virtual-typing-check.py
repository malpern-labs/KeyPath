#!/usr/bin/env python3
"""Type on a build in a virtual Mac and count every letter.

For a release when the ESP32 test keyboard is out of reach. It copies the given
app into a lab lease, checks that the copy is that exact build, and types with
the virtual keyboard: fast overlapping letters, letters while a rule is saved,
Tap, Hold and multi-tap with pauses, and a restart with a key held down.

It proves nothing about a physical keyboard, unplugging one, or sleep.

Usage: virtual-typing-check.py --app dist/KeyPath.app --lease cbx_0123456789ab
The lease must be a disposable desktop lease you own (`vm-lab keypath create
--desktop --standard-desktop-base`) with KeyPath installed and allowed. Its
rules are erased.
"""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from functools import partial
import hashlib
from http.server import HTTPServer, SimpleHTTPRequestHandler
import json
import os
from pathlib import Path
import random
import re
import shlex
import subprocess
import sys
import tempfile
import threading
import time

VM_LAB = Path.home() / '.local/bin/vm-lab'
RIG = Path.home() / 'local-code/vm-lab-prepared/rig'
LEASES = Path('/Volumes/KeyPath Lab/CrabBox/KeyPathInstallerLab/leases')
# The Mac's address on the network that only its own virtual Macs can see.
HOST_ADDRESS = '10.211.55.2'
APP = '/Applications/KeyPath.app'
CLI = APP + '/Contents/MacOS/keypath-cli'
BINARIES = ('KeyPath', 'keypath-cli')

# letter: (virtual keyboard code, macOS key code)
KEYS = {
    'a': (38, 0), 's': (39, 1), 'd': (40, 2), 'f': (41, 3), 'g': (42, 5), 'h': (43, 4), 'j': (44, 38), 'k': (45, 40),
    'l': (46, 37), 'q': (24, 12), 'w': (25, 13), 'e': (26, 14), 'r': (27, 15), 't': (28, 17), 'y': (29, 16),
    'u': (30, 32), 'i': (31, 34), 'o': (32, 31), 'p': (33, 35), 'z': (52, 6), 'x': (53, 7), 'c': (54, 8),
    'v': (55, 9), 'b': (56, 11), 'n': (57, 45), 'm': (58, 46),
}
LETTER = {code: letter for letter, (_, code) in KEYS.items()}
SHIFT = 0x20000
# One sequence holds at most 64 steps and 10 s of waits.
MOST_STEPS, MOST_WAIT = 62, 9300

# The same rules as qa-installed-app.py: J types z; D is d, or Shift when held;
# K is k, y twice, or x three times.
SETUP = r'''
pkill -x KeyPath; sleep 3; rm -rf ~/.config/keypath; open -a /Applications/KeyPath.app
for i in $(seq 1 30); do sleep 1; $C service status | grep -q '"state" : "running"' && break; done
$C rule add j z --apply || exit 1
$C rule add d --tap d --hold lsft --tap-timeout 200 --apply || exit 1
$C rule add k --action '{"keystroke":{"key":"k"}}' --behavior '{"tapOrTapDance":{"tapDance":{"_0":{"windowMs":200,"steps":[{"label":"Single tap","action":{"keystroke":{"key":"k"}}},{"label":"Double tap","action":{"keystroke":{"key":"y"}}},{"label":"Triple tap","action":{"keystroke":{"key":"x"}}}]}}}}' --apply || exit 1
echo rules loaded
'''


class Failure(Exception):
    pass


def require(condition, message):
    if not condition:
        raise Failure(message)


def rolled(letters):
    """Press each letter before letting go of the one before it."""
    steps, held = [], []
    for letter in letters:
        steps.append('d%d' % KEYS[letter][0])
        held.append(letter)
        if len(held) > 1:
            steps.append('u%d' % KEYS[held.pop(0)][0])
    return ','.join(steps + ['u%d' % KEYS[letter][0] for letter in held])


def burst(rnd, count=31):
    """Random letters without D and K, whose Hold and multi-tap depend on time.
    J and Z both type z, and a z that is already down can't be typed again, so
    they never overlap."""
    letters = []
    while len(letters) < count:
        letter = rnd.choice([key for key in KEYS if key not in 'dk'])
        if letter not in letters[-2:] and {letter, *letters[-1:]} != {'j', 'z'}:
            letters.append(letter)
    return ''.join(letters)


def remapped(letters):
    return letters.replace('j', 'z')


def timed(rnd):
    """One sequence of taps, holds and multi-taps, and what it should type. Pauses
    gather around one second, when the engine starts looking less often."""
    def key(letter, hold):
        code = KEYS[letter][0]
        return ['d%d' % code, 'w%d' % hold, 'u%d' % code]

    def held_d(letter):
        code = KEYS['d'][0]
        return ['d%d' % code, 'w450'] + key(letter, 20) + ['w20', 'u%d' % code]

    choices = [(key('j', 20), 'z'), (key('a', 20), 'a'), (key('d', 5), 'd'), (held_d('a'), 'A'), (held_d('j'), 'Z'),
               (key('k', 1), 'k')]
    steps, expected, waited = [], '', 0
    while True:
        piece, text = rnd.choice(choices)
        pause = rnd.choice([320, 320, 850, 960, 1000, 1040, 1400])
        wait = pause + sum(int(step[1:]) for step in piece if step[0] == 'w')
        if waited + wait > MOST_WAIT or len(steps) + len(piece) + 1 > MOST_STEPS:
            return ','.join(steps[:-1]), expected
        steps += piece + ['w%d' % pause]
        expected += text
        waited += wait


def stretched(events):
    """Whether each D was possibly down for 200 ms or more, which makes it Shift.
    The virtual keyboard sometimes stalls for half a second in the middle of a tap."""
    result, pressed = [], None
    for event in events:
        if event['code'] == KEYS['d'][0]:
            if event['event'] == 'press':
                pressed = event['startedAt']
            else:
                result.append(event['finishedAt'] - pressed >= 0.2)
    return result


def allowing(expected, late):
    """A pattern for the expected text. A stretched D may be Shift instead, but only
    a Shift the window really saw (^ in `heard`): a D that vanished still fails."""
    late = iter(late)
    pattern = ''
    for letter in expected:
        # A capital took one D, held on purpose.
        stalled = next(late) if letter == 'd' or letter.isupper() else False
        pattern += '[d^]' if letter == 'd' and stalled else re.escape(letter)
    return pattern


def heard(lines):
    """What the capture window received: the text, and whatever was left down.
    ^ is Shift pressed and released with nothing typed in between."""
    text, down, modifiers, alone = '', [], 0, False
    for line in lines:
        kind, code, flags, repeat = line.split()[:4]
        code, modifiers = int(code), int(flags, 16)
        if kind == 'flags':
            if alone and not modifiers & SHIFT:
                text += '^'
            alone = bool(modifiers & SHIFT)
        if kind == 'down' and repeat == '0':
            letter = LETTER.get(code, '?')
            text += letter.upper() if modifiers & SHIFT else letter
            alone = False
            down.append(code)
        elif kind == 'up' and code in down:
            down.remove(code)
    return text, [LETTER.get(code, str(code)) for code in down], bool(modifiers & SHIFT)


def compare(lines, expected, pattern=None):
    text, down, shift = heard(lines)
    if not re.fullmatch(pattern or re.escape(expected), text):
        at = next((i for i, (a, b) in enumerate(zip(text, expected)) if a != b), min(len(text), len(expected)))
        raise Failure('%d letters expected, %d arrived; they differ at %d: expected %r, got %r'
                      % (len(expected), len(text), at, expected[max(0, at - 5):at + 10], text[max(0, at - 5):at + 10]))
    require(not down and not shift, 'still down at the end: %s' % (down or 'Shift'))


class VirtualMac:
    def __init__(self, lease):
        require(re.fullmatch(r'cbx_[0-9a-f]{12}', lease), 'not a lease: ' + lease)
        manifest = LEASES / lease / 'manifest.tsv'
        require(manifest.exists(), 'no such lease: ' + lease)
        facts = dict(line.split('\t')[:2] for line in manifest.read_text().splitlines() if '\t' in line)
        self.lease, self.resource, self.expires = lease, facts['provider_resource'], facts['expires_epoch']
        require(int(self.expires) > time.time() + 900, 'the lease has less than 15 minutes left')
        self.windows = 0

    def lab(self, *arguments, seconds=180):
        return subprocess.run([str(VM_LAB), '--host', 'malpern@localhost', 'keypath', *arguments],
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=seconds)

    def run(self, script, seconds=60):
        """Run a bash script in the virtual Mac. A missing answer is a failure."""
        script = 'C=%s\n%s' % (CLI, script)
        packed = base64.b64encode(script.encode()).decode()
        result = self.lab('run', self.lease, '--', '/bin/bash', '-c',
                          'echo %s | base64 -d > /tmp/typing-check.sh; echo BEGIN; '
                          "perl -e 'alarm shift; exec @ARGV' %d /bin/bash /tmp/typing-check.sh; echo END $?"
                          % (packed, seconds), seconds=seconds + 90)
        answer = re.search(r'^BEGIN\n(.*?)^END (\d+)$', result.stdout, re.S | re.M)
        require(answer, 'the virtual Mac did not answer: ' + (result.stderr or result.stdout)[-400:])
        require(answer.group(2) == '0', 'failed in the virtual Mac (%s): %s' % (answer.group(2), answer.group(1)[-600:]))
        return answer.group(1)

    def press(self, steps):
        result = self.lab('key-sequence', self.lease, self.resource, self.expires, steps)
        require(result.returncode == 0, 'the virtual keyboard failed: ' + result.stderr[-400:])
        return json.loads(result.stdout.strip().splitlines()[-1])['events']

    def install(self, app):
        """Copy the build in and refuse to go on unless it is that exact build."""
        with tempfile.TemporaryDirectory() as folder:
            archive = Path(folder) / 'KeyPath.zip'
            subprocess.run(['ditto', '-c', '-k', '--keepParent', str(app), str(archive)], check=True)
            quiet = type('Quiet', (SimpleHTTPRequestHandler,), {'log_message': lambda *_: None})
            server = HTTPServer((HOST_ADDRESS, 0), partial(quiet, directory=folder))
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                self.run('set -e; rm -rf /tmp/new; mkdir /tmp/new; curl -sSf --max-time 90 -o /tmp/new.zip http://%s:%d/KeyPath.zip\n'
                         'ditto -x -k /tmp/new.zip /tmp/new; codesign --verify --deep --strict /tmp/new/KeyPath.app\n'
                         'pkill -x KeyPath || true; sleep 3; rm -rf %s; ditto /tmp/new/KeyPath.app %s; open -a %s; sleep 10'
                         % (HOST_ADDRESS, server.server_port, APP, APP, APP), 170)
            finally:
                server.shutdown()
        sums = self.run('cd %s/Contents/MacOS; shasum -a 256 %s' % (APP, ' '.join(BINARIES))).split()[::2]
        here = [hashlib.sha256((app / 'Contents/MacOS' / name).read_bytes()).hexdigest() for name in BINARIES]
        require(sums == here, 'the virtual Mac is not running the build given')

    def wait_running(self):
        self.run('for i in $(seq 1 30); do $C service status | grep -q \'"state" : "running"\' && exit 0; sleep 1; done; '
                 '$C service status; exit 1', 60)

    def window(self):
        self.windows += 1
        path = '/tmp/typed-%d-%d.txt' % (os.getpid(), self.windows)
        self.run('pkill -f VMLabKeySequence; sleep 0.5; rm -f %s; open -n -a /private/tmp/VMLabKeySequence-%s.app --args %s; '
                 'for i in $(seq 1 20); do sleep 0.5; [ -e %s ] && exit 0; done; exit 1' % (path, self.lease, path, path))
        time.sleep(1)
        return path

    def captured(self, path):
        text = self.run('sleep 1; cat ' + shlex.quote(path))
        return [line for line in text.splitlines() if re.match(r'(down|up|flags) ', line)]


def check_letters(mac, rnd, bursts):
    window, expected = mac.window(), ''
    for _ in range(bursts):
        letters = burst(rnd)
        mac.press(rolled(letters))
        expected += remapped(letters)
    compare(mac.captured(window), expected)
    return len(expected)


def check_saving(mac, rnd, bursts):
    with ThreadPoolExecutor() as background:
        saves = background.submit(mac.run, 'rm -f /tmp/stop-saving; n=0; while [ ! -e /tmp/stop-saving ] && [ $SECONDS -lt 110 ]; do n=$((n+1)); '
                                  '$C rule add f16 f$((17 + n % 2)) --on-conflict replace --apply >/tmp/save.out 2>&1 || { cat /tmp/save.out; exit 1; }; '
                                  'sleep 1; done; echo saved $n', 130)
        try:
            count = check_letters(mac, rnd, bursts)
        finally:
            # Another file than the one the saving script runs from.
            mac.lab('run', mac.lease, '--', '/usr/bin/touch', '/tmp/stop-saving')
        saved = int(saves.result().split()[-1])
    require(saved >= 3, 'only %d saves happened while typing, so this proved nothing' % saved)
    return count


def check_timed(mac, rnd, rounds):
    window, expected, pattern = mac.window(), '', ''
    for _ in range(rounds):
        steps, text = timed(rnd)
        pattern += allowing(text, stretched(mac.press(steps)))
        expected += text
    compare(mac.captured(window), expected, pattern)
    return len(expected)


def check_restart(mac):
    """Shift (D held) and a plain letter must not stay down across a restart."""
    for letter, allowed in (('d', r'[d^]?'), ('a', r'a{1,2}')):
        window = mac.window()
        with ThreadPoolExecutor() as background:
            held = background.submit(mac.press, 'd%d,w2000,w1200,u%d' % (KEYS[letter][0], KEYS[letter][0]))
            time.sleep(0.9)
            mac.run('$C service restart >/dev/null')
            held.result()
        mac.wait_running()
        time.sleep(3)
        mac.press('d44,w20,u44,w400,d38,w20,u38,w400,d56,w20,u56')
        text, down, shift = heard(mac.captured(window))
        require(re.fullmatch(allowed + 'zab', text) and not down and not shift,
                '%s held through a restart: got %r, still down %s' % (letter.upper(), text, down or shift))


def step(name, action, *arguments):
    started = time.monotonic()
    try:
        count = action(*arguments)
    except (Failure, subprocess.SubprocessError, OSError) as failure:
        print('❌ %s: %s' % (name, failure), file=sys.stderr, flush=True)
        raise SystemExit(1)
    print('✅ %s%s (%ds)' % (name, ': %d letters' % count if count else '', time.monotonic() - started), flush=True)
    return count or 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--lease', required=True)
    parser.add_argument('--seed', type=int, default=int(time.time()))
    arguments = parser.parse_args()
    rnd = random.Random(arguments.seed)
    print('Typing in a virtual Mac, seed %d' % arguments.seed, flush=True)
    macs = []
    step('The lease is ready', lambda: macs.append(VirtualMac(arguments.lease)))
    mac = macs[0]
    step('The virtual Mac runs this exact build', mac.install, arguments.app)
    step('Remapping is running', mac.wait_running)
    step('The key recorder is in place', lambda: require(subprocess.run(
        ['bash', str(RIG / 'capture-key-sequence.sh'), arguments.lease, 'd38,w40,u38'], stdin=subprocess.DEVNULL,
        capture_output=True, timeout=120).returncode == 0, 'capture-key-sequence.sh failed'))
    step('The test rules are loaded', lambda: require('rules loaded' in mac.run(SETUP, 90), 'not loaded') or None)
    total = step('Fast typing', check_letters, mac, rnd, 25)
    total += step('Typing while rules are saved', check_saving, mac, rnd, 10)
    total += step('Tap, Hold and multi-tap with pauses', check_timed, mac, rnd, 12)
    step('A restart with a key held down', check_restart, mac)
    print('✅ Checked with virtual key presses: %d letters, none lost' % total)


if __name__ == '__main__':
    main()
