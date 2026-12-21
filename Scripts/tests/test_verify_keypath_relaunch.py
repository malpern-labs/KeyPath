"""Only synthetic sessions and clocks. Never restart an installed app."""
from pathlib import Path
import runpy
import unittest
from unittest.mock import Mock

helper = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'verify-keypath-relaunch.py'))
restart = helper['restart']


class RelaunchTests(unittest.TestCase):
    def setUp(self):
        self.old = (10, 11)
        self.new = (12, 13)
        self.clock = 0
        self.ops = dict(terminate=Mock(), drained=Mock(return_value=True), launch=Mock(),
                        check=Mock(return_value=self.new), now=lambda: self.clock, pause=self.advance)

    def advance(self, seconds):
        self.clock += seconds

    def test_parent_gone_worker_still_running(self):
        probe = Mock(side_effect=[ProcessLookupError(), None])
        discover = Mock(return_value={})
        self.assertFalse(helper['stopped'](self.old, probe=probe, discover=discover))
        probe.assert_called_with(self.old[1], 0)
        discover.assert_not_called()

    def test_waits_for_worker_and_retries_only_readiness(self):
        self.ops['drained'].side_effect = [False, False, True]
        self.ops['launch'].side_effect = lambda: self.assertGreaterEqual(self.clock, 0.4)
        self.ops['check'].side_effect = [ValueError('starting'), self.new, self.new]
        self.assertEqual(restart(self.old, **self.ops), self.new)
        self.ops['terminate'].assert_called_once_with(self.old[0])
        self.ops['drained'].assert_called_with(self.old)
        self.ops['launch'].assert_called_once_with()

    def test_disappearing_process_retries_discovery_before_launch(self):
        self.ops['drained'].side_effect = [ValueError('process disappeared'), True]
        self.assertEqual(restart(self.old, **self.ops), self.new)
        self.assertEqual(self.ops['drained'].call_count, 2)
        self.ops['launch'].assert_called_once_with()

    def test_shutdown_timeout_never_launches(self):
        self.ops['drained'].return_value = False
        with self.assertRaises(TimeoutError):
            restart(self.old, **self.ops)
        self.ops['launch'].assert_not_called()

    def test_stale_session_fails_after_one_launch(self):
        self.ops['check'].return_value = self.old
        with self.assertRaisesRegex(ValueError, 'old session'):
            restart(self.old, **self.ops)
        self.ops['launch'].assert_called_once_with()

    def test_replaced_worker_fails_stability_check(self):
        self.ops['check'].side_effect = [self.new, (12, 14)]
        with self.assertRaisesRegex(ValueError, 'stability'):
            restart(self.old, **self.ops)
        self.ops['launch'].assert_called_once_with()
