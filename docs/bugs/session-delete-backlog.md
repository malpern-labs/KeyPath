# Repeating Delete could interrupt the next word

The Air recorded an output queue stop after nine events, four erase presses
and no hardware repeats. Capture resumed about three seconds later. The
engine represents managed repeats as alternating releases and presses, so
the hardware repeat count alone misses them.

## Reproduction

Use an isolated passthrough engine with Backspace and Forward Delete set to
a 210 ms initial delay and 20 ms interval. Hold one key, drain after 255 ms,
and pause output reads for 105 ms. On the Air each direction produced five
release/press pairs. The fifth press hit the four-erase guard and terminated
the worker before it could deliver the next letter. This reproduces the
failure mechanism. The source of the original delay is unknown.

## Invariants

Keep at most four erases per uninterrupted drain. For a run of alternating
edges on the same erase key, suppress further presses together with their
matching releases. A release can arrive after an empty read. Never publish
a suppressed press to the held-key ledger. Continue delivering other keys.
The engine output carries no source tag, so an identical sequence from a
macro also gets trimmed. Mixed or malformed over-limit bursts still stop.
All edges count toward the 256-event runaway limit, including skipped ones.

SessionOutputDrainTests exercises both directions, the following letter,
a delayed release, mixed output and the runaway limit. Installed verification
still needs physical input in an isolated capture window.
