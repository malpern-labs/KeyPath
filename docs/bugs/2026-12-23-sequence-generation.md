# A saved sequence could have no effect

The editor persisted a name, a path and a layer. The generator used the
pause limit but emitted only paths parsed from an earlier configuration.
A new path had no physical trigger or virtual destination. The session
validator also rejected the action that starts sequence entry.

A match taps a virtual key, so a momentary layer is released before the
user can press the next key. The generated action needs to arm a one-shot
layer. The session bridge accepts hidden, suppressed entry and still
validates the actions behind the virtual keys.

Rebuilding handwritten paths from a flat list lost their destinations
and could change nested modifiers, overlapping chords and comments.
Reading the last cached list could also restore a shortcut deleted on disk.
The [save pipeline](../architecture/configuration-save-pipeline.md#key-sequences)
describes which source ranges the editor may replace.

## Regression checks

- `SequenceConfigurationTests` exercises the real save and validation paths,
  including app-specific saves, edits, deletion and conflicts.
- `ConfigGoldenFileTests.testSequences_Golden` produces the configuration
  that `Rust/KeyPathKanataHostBridge/tests/session_sequences.rs` executes.
  Tap F17, Space, N, H, H to get Left then H. F17, Space, P runs the
  handwritten F4 action. The test also covers cancellation, timeouts and
  the regular hold-Space shortcut without capturing the keyboard.
