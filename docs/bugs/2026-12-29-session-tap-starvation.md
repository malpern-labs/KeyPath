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

## Distinguishing repeated delays from one slow operation

Two December 29 Mini controls on 2536f08f0 show the input count staying
fixed across several fresh worker reports. On the 20:39 run, output advanced
by six in 1,096 ms up to the first inactive report. The 18:35 run advanced
by twenty in 1,032 ms. That run aborted and is diagnostic only. The reports
cannot prove these outputs occurred within one timer firing.

On tap loss, compare `currentTick` (if the timer is still executing) with
`previousBusyTick` (the latest completed timer firing with an output session
check, possibly much earlier). Each gives elapsed milliseconds and counts
paired with cumulative milliseconds for completed output checks, reports
and post calls. These counters exclude unfinished calls. Compare them with
the active durations above. A post count counts attempts, not successful
delivery. Idle checks, engine reads, media posts and other work can account
for the remaining time. Descheduling is included in each elapsed duration.

## Report writes on the key thread, and the held-key record

On December 30 a lab build timed each operation in a clean VM, using a virtual
keyboard to type 144 letters. With no added delay but heavy disk writing by
other processes, one run lost 31 letters. One timer firing took 1,021 ms, of
which 1,002 ms was 27 report writes. The console checks took 14 ms and the
posts 2 ms. macOS then turned the tap off. Two shorter stalls lost one letter
each, because a tap-hold key was held long enough to become a hold. The worker's
input and output counts were complete, so the counts alone miss this case.

Each key press and release replaced the JSON report on the key thread. That
report did two jobs. The app needs the held keys to release them if the worker
dies, so they must be recorded before a press is posted. The status only has to
be recent.

`SessionHeldKeyLedger` now does the first job. It is a small memory-mapped file
beside the report, written on the key thread with no file system call per key.
`SessionReportWriter` writes the running status on a background queue. Changes
of state are still written before the worker continues. `SessionReportReader`
combines the two. The report names the worker's own record file. The app opens
that file with the first running report and keeps it open, so recovery releases
exactly the worker's keys even if the file is deleted or replaced.

Results with every report write slowed by a fixed time:

| Added per write | Before | After |
| --- | --- | --- |
| 20 ms | 144 of 144 | 144 of 144 |
| 40 to 90 ms | 111 to 118 of 144 in six runs | 144 of 144 in eight runs |
| 120 ms | not run | 144 of 144 |

The runs after the change include one with a rule save and one with heavy disk
writing. When the worker was killed with a key down, the JSON report was out of
date in three of four tries and the held-key record was right in all four. No
key stayed down. In two of the tries a second release, beyond the physical one,
shows the app's own release arriving.

Removing `fsync` from the report write did not help. Neither does yielding on a
time limit, for the ordering reason above. Do not move console checks or posts
off the key thread to save time: their order is what protects Secure Input.

This shows one cause that is enough to lose letters. It does not prove that
the December 29 physical losses had the same cause. The tap loss log line above
gives the split between checks, reports and posts if one happens again.
