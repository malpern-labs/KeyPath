from contextlib import contextmanager
import unittest
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace

from . import evaluate, fleet, reservation, worker


class SchedulingTests(unittest.TestCase):
    def test_real_failure_precedes_unavailable(self):
        for codes, expected in [([1, 75], 1), ([75, 0], 75), ([0, 0], 0)]:
            self.assertEqual(fleet.combined(codes), expected)

    def test_worker_evidence_and_queue(self):
        status = "build-slot: 2 slots on this machine\n  slot 1: pid 1\n  slot 2: free"
        processes = "/usr/bin/python3 /bin/build-slot swift build\n/bin/build-slot make"
        self.assertEqual(worker.occupancy(status, processes), (2, 1, 1))
        with self.assertRaises(ValueError):
            worker.occupancy(status.splitlines()[0], processes)
        self.assertTrue(worker.passed("✅ Swift test succeeded (4861 parallel XCTest cases listed)"))
        self.assertFalse(worker.passed("✅ All tests passed (0 passed)"))
        self.assertFalse(worker.passed("no matching tests"))

    def test_dispatch_records_signals_and_unavailability(self):
        @contextmanager
        def launch(*args, **kwargs):
            yield SimpleNamespace(stdout=["slot_wait_seconds=2"], wait=lambda: -9)
        with TemporaryDirectory() as directory:
            ledger = Path(directory) / "events"
            args = SimpleNamespace(wait=0, implemented=1, filter="", controller="air",
                                   allow_battery=False)
            from contextlib import redirect_stderr
            from io import StringIO
            for sample, expected in [({"unavailable": True}, 75),
                                     (dict(pressure=1, memoryFree=80, load=.1), 137)]:
                diagnostics = StringIO()
                with redirect_stderr(diagnostics):
                    self.assertEqual(fleet.dispatch("portable", args, "a"*40, "branch", ledger,
                                                    "batch", lambda _: sample, launch), expected)
                self.assertEqual(json.loads(diagnostics.getvalue().splitlines()[-1])["issueGrade"], "D")
            report, = evaluate.report(map(json.loads, ledger.read_text().splitlines()))
            self.assertEqual(report["failures"], 2)
            self.assertEqual(report["timings"][1]["slot"], 2)

    def test_saturated_mac_skips_process_inventory(self):
        from unittest.mock import patch
        with patch.object(worker, "sys", platform="darwin"), patch.object(worker, "os") as system, \
                patch.object(worker, "output") as output:
            system.cpu_count.return_value = 10
            system.getloadavg.return_value = (15, 0, 0)
            output.return_value = "CPU usage: 70.0% user, 10.0% sys, 20.0% idle"
            hot = worker.pressure()
            output.assert_called_once()
        self.assertEqual(hot["unavailable"], "low-idle")
        self.assertIsNone(fleet.choose("full", {"air": hot}))
        run = dict(dispatch=dict(host="mini", elapsed=1), finished=dict(exit=0, elapsed=100, slotWait=0),
                   sample=dict(readings=dict(air=hot)))
        self.assertEqual(evaluate.grades(run)["issueGrade"], "A")
        run["sample"]["readings"]["air"] = {"unavailable": "reserved"}
        self.assertEqual(evaluate.grades(run)["issueGrade"], "A")
        run["sample"]["readings"]["air"] = {"unavailable": "TimeoutExpired"}
        self.assertEqual(evaluate.grades(run)["issueGrade"], "B")

    def test_lane_wait_and_issues_are_independent(self):
        for seconds, grade in [(5, "A"), (15, "B"), (30, "C"), (50, "D"), (51, "F")]:
            with self.subTest(wait=seconds):
                result = evaluate.grades(dict(dispatch=dict(host="mini", elapsed=1),
                                              finished=dict(exit=1, elapsed=100, slotWait=seconds-1)))
                self.assertEqual((result["resourceGrade"], result["issueGrade"]), (grade, "D"))
                self.assertEqual(result["waitPercent"], seconds)

    def test_missing_evidence_and_admission(self):
        for end, issue in [({}, "N/A"), (dict(exit=75), "D"), (dict(exit=0, elapsed=10), "B"),
                           (dict(exit=0, elapsed=10, slotWait=12), "B")]:
            result = evaluate.grades(dict(dispatch=dict(host="air", elapsed=1), finished=end))
            self.assertEqual((result["resourceGrade"], result["issueGrade"]), ("N/A", issue))
        run = dict(dispatch=dict(host="linux", elapsed=.1), finished=dict(exit=0, elapsed=20))
        self.assertEqual(evaluate.grades(run)["issueGrade"], "A")
        run["finished"]["resamples"] = 1
        self.assertEqual(evaluate.grades(run)["issueGrade"], "B")

    def test_pressure_and_queue(self):
        ok = dict(load=.2, idle=75, memoryFree=50, pressure=1, slots=3, busy=0, queuedEstimate=0, power="ac")
        for key, value in dict(idle=24, memoryFree=10, pressure=2, busy=3, queuedEstimate=2).items():
            hot = dict(ok, **{key: value})
            self.assertEqual(fleet.choose("focused", dict(air=hot, mini=ok)), "mini")
            self.assertIsNone(fleet.choose("full", dict(air=hot, mini={"unavailable": "ssh"})))
        self.assertEqual(fleet.choose("full", dict(air=ok, mini=ok)), "mini")
        # A high load average alone, as simulators cause, does not rule a Mac out or down.
        self.assertEqual(fleet.choose("full", dict(air=ok, mini=dict(ok, load=18, idle=45))), "mini")
        self.assertEqual(fleet.choose("full", dict(air=ok, mini=dict(ok, idle=26))), "air")
        self.assertIsNone(fleet.choose("portable", dict(linux=dict(ok, load=1.5))))
        self.assertEqual(fleet.choose("portable", dict(air=ok, linux=ok)), "linux")
        self.assertIsNone(fleet.choose("full", dict(linux=ok)))

    def test_failed_and_interrupted(self):
        def event(run, at, stage="requested", code=None):
            return dict(sha="a", job="full", run=run, stage=stage, at=at, exit=code)
        row, = evaluate.report([event(1, 0), event(1, 4, "finished", 75), event(2, 5),
                                event(3, 9), event(3, 12, "finished", 0)])
        self.assertEqual((row["firstVerifiedSeconds"], row["failures"],
                          row["incomplete"], row["retries"]), (12, 1, 1, 2))


class ControllerTests(unittest.TestCase):
    ready = dict(load=.2, idle=75, memoryFree=50, pressure=1, slots=3, busy=0, queuedEstimate=0)

    def test_only_a_known_mac_can_schedule(self):
        self.assertEqual(fleet.controller("air\n"), "air")
        self.assertEqual(fleet.controller("Mini"), "mini")
        for name in ("", "linux", "macbook-air", "air-2"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                fleet.controller(name)

    def test_only_the_other_mac_is_reached_over_ssh(self):
        for local, other, address in [("air", "mini", "malpern@mini"), ("mini", "air", "air")]:
            with self.subTest(controller=local):
                self.assertNotIn("ssh", fleet.command(local, local, "status"))
                for host, target in [(other, address), ("linux", "linux")]:
                    remote = fleet.command(host, local, "status")
                    self.assertEqual(remote[0], "ssh")
                    self.assertIn("-oBatchMode=yes", remote)
                    self.assertIn(target, remote)

    def test_air_needs_mains_power_unless_overridden(self):
        busy = dict(self.ready, busy=3, power="ac")
        for source in ("battery", None):
            air = dict(self.ready, power=source)
            for job in ("full", "focused"):
                with self.subTest(power=source, job=job):
                    self.assertIsNone(fleet.choose(job, dict(air=air, mini=busy)))
                    self.assertEqual(fleet.choose(job, dict(air=air, mini=busy), True), "air")
        self.assertIsNone(fleet.choose("full", dict(air=self.ready)))  # Field missing entirely.
        self.assertEqual(fleet.choose("full", dict(air=dict(self.ready, power="ac"))), "air")
        self.assertEqual(fleet.choose("full", dict(mini=dict(self.ready, power=None))), "mini")

    def test_override_keeps_every_other_limit(self):
        air = dict(self.ready, power="battery")
        for key, value in dict(idle=24, memoryFree=10, pressure=2, busy=3, queuedEstimate=2).items():
            with self.subTest(key=key):
                self.assertIsNone(fleet.choose("full", dict(air=dict(air, **{key: value})), True))

    def test_skipped_air_is_explained_and_recorded(self):
        from contextlib import redirect_stderr
        from io import StringIO
        for source, why in [("battery", "on battery"), (None, "power state unknown")]:
            readings = dict(air=dict(self.ready, power=source), mini={"unavailable": "low-idle"})
            args = SimpleNamespace(wait=0, implemented=1, filter="", controller="mini", allow_battery=False)
            errors = StringIO()
            with self.subTest(power=source), TemporaryDirectory() as directory, redirect_stderr(errors):
                ledger = Path(directory) / "events"
                self.assertEqual(fleet.dispatch("full", args, "a" * 40, "branch", ledger, "batch",
                                                readings.get, self.fail), 75)
                events = {e["stage"]: e for e in map(json.loads, ledger.read_text().splitlines())}
            self.assertIn(f"air: {why}, skipped", errors.getvalue())
            self.assertEqual(events["sample"]["held"], {"air": why})
            self.assertEqual(events["requested"]["controller"], "mini")

    def test_power_reading(self):
        from unittest.mock import patch
        for text, expected in [("Now drawing from 'AC Power'\n -InternalBattery-0 100%", "ac"),
                               ("Now drawing from 'Battery Power'", "battery"),
                               ("Now drawing from 'UPS Power'", None), ("", None)]:
            with self.subTest(text=text), patch.object(worker, "output", return_value=text):
                self.assertEqual(worker.power(), expected)
        with patch.object(worker, "output", side_effect=OSError):
            self.assertIsNone(worker.power())


class FixtureTests(unittest.TestCase):
    @contextmanager
    def exclusive(self):
        if self.locked:
            raise BlockingIOError
        self.locked = True
        try:
            yield
        finally:
            self.locked = False

    def setUp(self):
        self.locked = False
        self.operations = []

    def Provider(self, lease):
        return lease

    def route(self, provider, controller, operation):
        with controller.exclusive():
            self.assertTrue(self.locked)
            self.operations.append(operation)
            if operation == "detach":
                raise OSError("lost receipt")

    def test_release_even_on_error(self):
        with self.assertRaises(OSError):
            with reservation.guest_route(self, "fake", self):
                with self.assertRaises(BlockingIOError):
                    with reservation.reserve(self):
                        self.fail()
                raise BlockingIOError("body must never repeat")
        self.assertFalse(self.locked)
        self.assertEqual(self.operations, ["verify-host", "attach", "detach", "verify-host"])

    def test_attach_failure_checks_return_once(self):
        def route(provider, controller, action):
            self.operations.append(action)
            if action == "attach":
                raise ValueError("lost receipt")
        self.route = route
        with self.assertRaises(ValueError):
            with reservation.guest_route(self, "fake", self):
                self.fail()
        self.assertEqual(self.operations, ["verify-host", "attach", "verify-host"])
        self.assertFalse(self.locked)

    def test_contention_never_routes(self):
        with self.exclusive():
            with self.assertRaises(BlockingIOError):
                with reservation.guest_route(self, "fake", self):
                    self.fail()
        self.assertEqual(self.operations, [])
