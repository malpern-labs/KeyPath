import unittest

from Scripts.fleet.portable import cases, outputs, profile


class PortableTests(unittest.TestCase):
    def test_coverage(self):
        for shift, matches in [(False, 1), (True, 4)]:
            masks = list(cases(shift))[5:]
            self.assertEqual(len(set(keys for keys, _ in masks)), 256)
            self.assertEqual(sum("+b" in out for _, out in masks), matches)
            self.assertEqual("(input real lsft)" in profile(shift), not shift)

    def test_balanced(self):
        press = dict(type="output", key="a", action="press")
        release = dict(press, action="release")
        self.assertEqual(outputs(dict(events=[press, release], finalLayer="base")), "+a -a")
        for invalid in [[release], [press], [press, press, release], [press, release, release]]:
            with self.assertRaises(ValueError):
                outputs(dict(events=invalid, finalLayer="base"))


if __name__ == "__main__":
    unittest.main()
