# Setup alternated between Accessibility and Summary after consent

A macOS 27 guest running `c40da15c3` repeatedly switched pages within a
fraction of a second after granting Accessibility. Each return to the
permission page started a new poll before the previous one-second interval
could elapse. The wizard kept checking capabilities and taking focus.

The page awaited a callback that only **scheduled** a debounced refresh.
It then advanced to Summary using the previous inspection. Summary still
had a blocking permission issue, so it immediately routed back.

After a grant, wait for a fresh installer inspection and publish its issues
before routing from that same result. A denied worker still needs relaunch
guidance. An unverified worker needs a service check. A failed, stale or
superseded inspection cannot advance the page. Keep the regular polling
interval and timed manual fallback while waiting.

`WizardAccessibilityRefreshTests` exercises the handoff with a local
detector, without changing macOS permissions or starting the worker.
