"""Mini only. Reserve the same controller used by vm-lab and Try Omarchy."""
from contextlib import contextmanager
from pathlib import Path
import sys
import time


@contextmanager
def reserve(transport, wait=0):
    """Retry only lock contention before admission. Never replay the body."""
    deadline = time.monotonic() + wait
    from contextlib import ExitStack
    with ExitStack() as stack:
        while True:
            try:
                stack.enter_context(transport.exclusive())
                break
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise
                time.sleep(min(remaining, 1))
        yield transport


class HeldRoute:
    """Borrow an already-held controller for vm-lab's nested route operations."""
    def __init__(self, controller):
        self.controller = controller

    @contextmanager
    def exclusive(self):
        if not self.controller.locked:
            raise RuntimeError("reservation lost")
        yield

    @property
    def client(self):
        return self.controller.client

    def record(self, *args):
        return self.controller.record(*args)


@contextmanager
def guest_route(lab, lease, controller, wait=0):
    """Only for an owned disposable guest. Caller retains all input guards."""
    with reserve(controller, wait):
        provider = lab.Provider(lease)
        held = HeldRoute(controller)
        lab.route(provider, held, "verify-host")
        try:
            # vm-lab owns rollback for partial attachment. Never repeat a mutation.
            lab.route(provider, held, "attach")
            try:
                yield controller
            finally:
                lab.route(provider, held, "detach")
        finally:
            lab.route(provider, held, "verify-host")


def installed_lab():
    sys.path.insert(0, str(Path.home() / "local-code/vm-lab-prepared/lib/public-consent"))
    import fixture_route
    return fixture_route


if __name__ == "__main__":
    # No USB routing, fixture input or guest allocation in the availability check.
    lab = installed_lab()
    try:
        with reserve(lab.fixture_transport.Transport(None)):
            print("Controller available now. Acquire guest_route before scheduling input.")
    except BlockingIOError:
        sys.exit(75)
