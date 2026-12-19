from contextlib import contextmanager
import unittest

from . import evaluate, fleet, reservation


class SchedulingTests(unittest.TestCase):
    def test_pressure_and_queue(self):
        ok = dict(load=.2, idle=75, memoryFree=50, pressure=1, slots=3, busy=0, queuedEstimate=0)
        for key, value in dict(load=6, idle=5, memoryFree=10, pressure=2, busy=3, queuedEstimate=2).items():
            hot = dict(ok, **{key: value})
            self.assertEqual(fleet.choose("focused", dict(air=hot, mini=ok)), "mini")
            self.assertIsNone(fleet.choose("full", dict(air=hot, mini={"unavailable": "ssh"})))
        self.assertEqual(fleet.choose("full", dict(air=ok, mini=ok)), "mini")
        self.assertEqual(fleet.choose("portable", dict(air=ok, linux=ok)), "linux")
        self.assertIsNone(fleet.choose("full", dict(linux=ok)))

    def test_failed_and_interrupted(self):
        def event(run, at, stage="requested", code=None):
            return dict(sha="a", job="full", run=run, stage=stage, at=at, exit=code)
        row, = evaluate.report([event(1, 0), event(1, 4, "finished", 75), event(2, 5),
                                event(3, 9), event(3, 12, "finished", 0)])
        self.assertEqual((row["firstVerifiedSeconds"], row["failures"],
                          row["incomplete"], row["retries"]), (12, 1, 1, 2))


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

    def test_contention_never_routes(self):
        with self.exclusive():
            with self.assertRaises(BlockingIOError):
                with reservation.guest_route(self, "fake", self):
                    self.fail()
        self.assertEqual(self.operations, [])
