#!/usr/bin/env python3
"""Private pseudo-terminal per case. No board, user config, network or key events."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import hmac
import json
import os
from pathlib import Path
import pty
import runpy
import secrets
import select
import termios

run = runpy.run_path(str(Path(__file__).resolve().parents[2] / "pico-hid-fixture-usb"))["run"]


def line(fd):
    result = bytearray()
    while len(result) <= 128 and select.select([fd], [], [], 4)[0]:
        byte = os.read(fd, 1)
        if byte == b"\n":
            return result.decode()
        result.extend(byte)
    raise AssertionError("missing host command")


def trial(case):
    master, slave = pty.openpty()
    # Darwin sets PENDIN on the first return to canonical mode. Normalize the fixture first.
    initial = termios.tcgetattr(slave)
    import tty
    tty.setraw(slave, termios.TCSANOW)
    termios.tcsetattr(slave, termios.TCSANOW, initial)
    original = termios.tcgetattr(slave)
    token = secrets.token_hex(24)
    verb = "reconnect" if case in ("busy", "reconnect") else "status"
    nonce = secrets.token_hex(16)
    def device():
        assert line(master) == "hello"
        os.write(master, (json.dumps({"protocol": 1, "nonce": "!" if case == "bad" else nonce}) + "\n").encode())
        if case == "bad":
            return
        message = f"KeyPath-USB-v1:{nonce}:{verb}".encode()
        assert line(master) == verb + " " + hmac.digest(token.encode(), message, hashlib.sha256).hex()
        reply = {"ok": case != "busy", "queued": True, "build": "0123456789ab"}
        os.write(master, (json.dumps(reply) + "\n").encode())
    try:
        with ThreadPoolExecutor(1) as responder:
            future = responder.submit(device)
            try:
                reply = run(os.ttyname(slave), verb, token)
                assert case in ("status", "reconnect") and reply["ok"]
            except RuntimeError:
                assert case in ("bad", "busy")
            future.result()
        assert termios.tcgetattr(slave) == original
        assert not select.select([master], [], [], 0)[0]
    finally:
        os.close(master)
        os.close(slave)


if __name__ == "__main__":
    cases = ["bad", "busy", "status", "reconnect"]
    secrets.SystemRandom().shuffle(cases)
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(trial, cases))
    print("USB host protocol passed")
