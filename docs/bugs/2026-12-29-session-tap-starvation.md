# A slow batch can keep the capture callback waiting

On the Mini, internal build 2536f08f0 lost 22 of 144 characters during a save.
A no-save control at 20:39 PST on December 29 reproduced the loss with Hammerspoon
paused and the capture window focused. The fixture completed 288 reports.
The HID counters rose by 144 down and 144 up. The combined session and AppKit
each received 125 down and 126 up. The application received 125 characters.

The worker recorded 47 inputs and 40 outputs 2.78 seconds into the measurement.
At 3.78 seconds the input count was still 47 and output had reached 46. The
report already showed an inactive tap. The worker subsequently exited with
`tap-disabled-observed`. That observation cannot identify a Quartz timeout or
the particular slow operation. A separate process measured pauses of up to
326 ms and a console query of 311 ms. These are host observations, not timings
inside KeyPath. Neither a save nor another specific app was necessary.

## Ordering constraint

Input callbacks and the 5 ms output timer share a run loop. Each output
can require two live console checks, ledger I/O and an event post. The
32-event ceiling bounds the count but allows those delays to accumulate.
An experimental time limit introduced a second failure. After a slow post,
the worker could yield with an ordinary letter or a Shift press still buffered.
An unmapped physical key passed through before either. Snapshotting flags and
waiting for held modifiers to clear did not protect a pending press.

Keep one queue in the engine. Drain it synchronously up to the original
32-event bound or an empty read. Only an empty read retires replay and burst
debt. Preserve the existing physical modifier policy and check capture and
Secure Input again at the live console checkpoints before posting.

A provisional press belongs in the keyboard crash report before it is sent.
It enters the worker’s shutdown list only after a successful post. If the
final session check stops the worker, shutdown releases only its previously
posted keys and media actions. A failed release stays on the cleanup list.
Repeats reuse the existing press without publishing it again.

## Verification and limits

SessionOutputDrainTests simulates a native key immediately after a slow drain.
The experimental scheduler produced A,C instead of A,B,C or A,Shift,B,C.
Check both order and the native key's flags, plus empty and count boundaries.
This does not guarantee ordering across batches or for output the engine
has yet to produce. The physical loss on 2536f08f0 predates the experiment.

On tap loss look for the worker log line starting with
`[SessionWorker] Tap loss durations (ms)`. Each triple gives the last completed
duration, worker lifetime maximum for completed calls and elapsed time in
an active call, rounded down to milliseconds. A dash means inactive.
Input and tick totals include their nested operations. Checks include
notification polling and console access. Report includes encoding, atomic
replacement and permissions. Post includes event creation. Timings include
descheduling. A lifetime maximum alone cannot identify the cause of a loss.
No key content is recorded. An abrupt process death may leave no line.

For physical qualification, reserve the USB fixture, use the focused signed
capture window, compare both ordinary and overlapping typing, alternate live
saves and controls, and retain counts and relative times only. Require the
original worker, matching USB and session counts, exact destination text and
balanced releases. Exclude incomplete or interrupted measurements and keep
testing with the release candidate under comparable load.
