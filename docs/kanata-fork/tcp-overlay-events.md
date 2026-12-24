# TCP Overlay Events - KeyPath Fork

The session worker uses Kanata’s event protocol on the
[private engine socket](../adr/adr-046-session-engine-control-channel.md).
The app never opens a TCP listener for these events.

## Implemented Events

| Event | Purpose | Protocol | Emission | Swift |
|-------|---------|----------|----------|-------|
| `KeyInput` | Physical key press/release | ✅ | ✅ | ✅ |
| `KeyOutput` | Synthetic key output (what Kanata emits) | ✅ | ✅ | ✅ |
| `HoldActivated` | Tap-hold key enters hold state | ✅ | ✅ | ✅ |
| `TapActivated` | Tap-hold key triggers tap action | ✅ | ✅ | ✅ |
| `OneShotActivated` | One-shot modifier activated | ✅ | ⏳ Future | ✅ |
| `ChordResolved` | Chord/combo resolved to action | ✅ | ⏳ Future | ✅ |
| `TapDanceResolved` | Tap-dance resolved to action | ✅ | ⏳ Future | ✅ |
| `SeqState` | Valid next keys for an active sequence | ✅ | ✅ | ✅ |
| `LayerChange` | Active layer changed | ✅ Upstream | ✅ Upstream | ✅ |

**Legend:**
- Protocol: TCP message type defined in `tcp_protocol/src/lib.rs`
- Emission: Kanata emits the event in keyberon/processing code
- Swift: KeyPath can receive and handle the event

## Event Details

### KeyInput
```json
{"KeyInput": {"key": "caps", "action": "press", "t": 12345}}
```
Sent when the user physically presses or releases a key. The `key` is the raw physical key name.

### KeyOutput
```json
{"KeyOutput": {"key": "esc", "action": "press", "t": 12346}}
```
Sent when Kanata emits a synthetic key to the OS. Useful for understanding what remapping occurred.

### HoldActivated
```json
{"HoldActivated": {"key": "caps", "action": "lctl+lmet+lalt+lsft", "t": 12400}}
```
Sent when a tap-hold key crosses the hold threshold. The overlay shows ✦ (Hyper) indicator on the physical key.

### TapActivated
```json
{"TapActivated": {"key": "caps", "action": "esc", "t": 12350}}
```
Sent when a tap-hold key triggers its tap action. The overlay suppresses the output key (ESC) since the physical key (caps) is already shown.

### OneShotActivated
```json
{"OneShotActivated": {"key": "lsft", "modifiers": "lsft", "t": 12500}}
```
Sent when a one-shot modifier key is activated. Could show a special indicator like HoldActivated.

**Status:** Protocol defined, Swift handler ready. Kanata emission point in keyberon one-shot logic not yet implemented.

### ChordResolved
```json
{"ChordResolved": {"keys": "s+d", "action": "esc", "t": 12600}}
```
Sent when a chord (multi-key combo like `sd` pressed together) resolves to an action.

**Status:** Protocol defined, Swift handler ready. Kanata emission point in keyberon chord logic not yet implemented.

### TapDanceResolved
```json
{"TapDanceResolved": {"key": "q", "tap_count": 2, "action": "alt+tab", "t": 12700}}
```
Sent when a tap-dance resolves to a specific action based on tap count.

**Status:** Protocol defined, Swift handler ready. Kanata emission point in keyberon tap-dance logic not yet implemented.

### SeqState

```json
{"SeqState":{"sequence_id":3,"prefix":"space","next_keys":["n","p"],"phase":"Advanced","remaining_ms":499}}
```

The existing keylogging permission applies. KeyPath subscribes to `SeqState`
only when sequence hints are enabled for the current app and the engine
advertises `subscribe` and `seq-state-next-keys-v1`. The ordinary layer
display preference is independent. A settings change replaces the event
subscription on the existing socket. Never send an unadvertised option
because an unknown name can invalidate the whole subscription.

Kanata executes the action even if the UI never reads a notification.
The matcher probes the distinct configured key elements at the current
standard and overlapping prefixes and reports the union of valid next
keys. Work is independent of the number of matching paths. This
notification and menu code compiles out without `tcp_server`.

### Sequence browsing in the bundled session

The restricted session host can also advertise `seq-browse-v1`. The app
then adds `SeqBrowse` to the same subscription. Kanata requires `SeqState`,
the private host policy and the host’s keylogging authorization.
`SeqState` alone retains the passive protocol. There is no remote command
for choosing a row or dispatching an action.

```json
{"SeqState":{"sequence_id":3,"prefix":"space","next_keys":["n","p"],"phase":"Advanced","remaining_ms":30000,"menu":{"selected":0,"branches":[0]}}}
```

`menu.selected` and `menu.branches` use zero-based indices into `next_keys`.
`menu.layer` identifies a generated one-shot destination. Its shortcuts
are read from the actual layer at subscription or reload. Kanata reports
that last page as `Advanced` until the one-shot ends. Unsupported
destinations and handwritten actions retain normal completion semantics.
Cursor updates reuse the current choices. The app never reorders them.

A new subscriber starts at `Started`. Each `Advanced` replaces the
choices even when an overlap preserves the prefix. `Completed`, `Cancelled`
and `TimedOut` end the session. Reload, disconnect, opting out and local
expiry clear the presentation. See [the shortcut HUD](../features/shortcut-hud.md)
for display timing and how typed input and browsing interact.

The bridge test `sequence_output_does_not_wait_for_the_subscriber_to_read`
queues complete paths from the [shared fixture](../../Tests/KeyPathTests/Integration/GoldenConfigs/sequences.kbd).
It verifies output before reading progress, for passive and browsing
subscriptions, including a trip back from a one-shot layer.

## Current Capabilities Advertised

The session worker includes the following capabilities in `HelloOk`.
```json
{
  "capabilities": [
    "reload",
    "subscribe",
    "seq-state-next-keys-v1",
    "seq-browse-v1",
    "hold-activated",
    "tap-activated",
    "caps-word-changed",
    "request-caps-word",
    "chord-resolved",
    "tap-dance-resolved",
    "key-input"
  ]
}
```

## Usage in KeyPath

The `KeyboardVisualizationViewModel` handles these events:

1. **KeyInput** → Updates `tcpPressedKeyCodes` (physical keys currently pressed)
2. **HoldActivated** → Shows ✦ indicator, stores in `holdLabels`
3. **TapActivated** → Populates `dynamicTapHoldOutputMap`, suppresses output keys
4. **LayerChange** → Updates `currentLayerName` for layer-specific emphasis

## Future Work: Kanata Emission Points

The following events need emission points added to keyberon:

### OneShotActivated
Location: `keyberon/src/layout.rs` in the one-shot state machine
- When a one-shot key is activated and the modifier is applied
- Similar pattern to `tap_activated` but for `OneShot` action type

### ChordResolved
Location: `keyberon/src/layout.rs` in chord/combo resolution logic
- When a chord is recognized and its action is executed
- Need to emit the constituent keys and resolved action

### TapDanceResolved
Location: `keyberon/src/layout.rs` in tap-dance timeout/resolution
- When tap-dance timer expires and action is chosen
- Need to emit key, tap count, and resolved action

These are complex changes because:
1. Each feature has its own state machine in keyberon
2. Need to pass TCP sender through the call chain
3. Must be careful about performance (these are in hot paths)
