"""What lab/virtual-typing-check.py presses, expects and refuses. No virtual Mac is used."""

import importlib.machinery
import importlib.util
import random
import re
import unittest
from pathlib import Path

PATH = Path(__file__).resolve().parents[1] / "lab" / "virtual-typing-check.py"
loader = importlib.machinery.SourceFileLoader("virtual_typing_check", str(PATH))
check = importlib.util.module_from_spec(importlib.util.spec_from_loader("virtual_typing_check", loader))
loader.exec_module(check)


def arrived(text):
    lines = []
    for letter in text:
        flags = "0x20002" if letter.isupper() else "0x0"
        code = check.KEYS[letter.lower()][1]
        lines += [f"down {code} {flags} 0 1", f"up {code} 0x0 0 2"]
    return lines


class VirtualTypingCheckTests(unittest.TestCase):
    def assert_allowed(self, steps):
        """The rules `vm-lab key-sequence` enforces."""
        tokens = steps.split(",")
        self.assertLessEqual(len(tokens), 64)
        self.assertLessEqual(sum(int(token[1:]) for token in tokens if token[0] == "w"), 10000)
        self.assertNotEqual(tokens[0][0], "w")
        self.assertNotEqual(tokens[-1][0], "w")
        held = []
        for token in tokens:
            self.assertRegex(token, r"^[duw][1-9][0-9]{0,3}$")
            if token[0] == "d":
                self.assertNotIn(token[1:], held)
                held.append(token[1:])
            elif token[0] == "u":
                held.remove(token[1:])
        self.assertEqual(held, [])

    def test_every_sequence_is_one_the_virtual_keyboard_accepts(self):
        rnd = random.Random(1)
        for _ in range(300):
            letters = check.burst(rnd)
            self.assertEqual(len(letters), 31)
            self.assertFalse(re.search("[dk]|jz|zj", letters))
            self.assert_allowed(check.rolled(letters))
            steps, expected = check.timed(rnd)
            self.assertTrue(expected)
            self.assert_allowed(steps)

    def test_passes_only_for_the_same_letters_in_the_same_order(self):
        check.compare(arrived("zAbk"), "zAbk")
        for other in ("zAb", "zAbkk", "Azbk", "zabk", "jAbk", ""):
            with self.subTest(other=other), self.assertRaises(check.Failure):
                check.compare(arrived(other), "zAbk")

    def test_a_key_or_shift_left_down_fails(self):
        with self.assertRaisesRegex(check.Failure, "still down"):
            check.compare(arrived("ab")[:-1], "ab")
        with self.assertRaisesRegex(check.Failure, "Shift"):
            check.compare(arrived("ab") + ["flags 56 0x20002 0 3"], "ab")

    def test_a_stalled_tap_may_be_shift_but_may_not_vanish(self):
        def tap(hold):
            return [{"code": 40, "event": "press", "startedAt": 1.0}, {"code": 40, "event": "release", "finishedAt": 1.0 + hold}]

        shift = ["flags 56 0x20002 0 3", "flags 56 0x0 0 4"]
        stalled = check.allowing("adb", check.stretched(tap(0.63)))
        prompt = check.allowing("adb", check.stretched(tap(0.15)))
        check.compare(arrived("adb"), "adb", stalled)
        check.compare(arrived("a") + shift + arrived("b"), "adb", stalled)
        for lines, pattern in ((arrived("ab"), stalled), (arrived("a") + shift + arrived("b"), prompt), (arrived("ab"), prompt)):
            with self.assertRaises(check.Failure):
                check.compare(lines, "adb", pattern)
        # Each capital used up one held D.
        self.assertEqual(check.allowing("Ad", [True, False]), "Ad")
        self.assertEqual(check.allowing("Ad", [True, True]), "A[d^]")

    def test_repeats_are_not_letters(self):
        check.compare(["down 0 0x0 0 1", "down 0 0x0 1 2", "up 0 0x0 0 3"], "a")


if __name__ == "__main__":
    unittest.main()
