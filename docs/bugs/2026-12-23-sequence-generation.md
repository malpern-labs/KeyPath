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

## Updating from 1.5.2

1.5.2 saved Space in front of its presets to stand for Leader, and never ran
them. An update test on December 24 found two problems in 1.6:

- `space, w` compiled literally, so it needed Leader, Space, W. `SequencesConfig`
  now writes `pathsStartAfterLeader`. A file without that marker loses a leading
  Space, unless the shorter path would clash with another one.
- A path whose layer was off failed validation, which refused every later rule
  change. `SequencesConfig.active` now leaves that path out of the generated
  configuration. It stays saved and returns with its layer.

`RuleCollectionConfigurationSequencesTests` and `SequenceConfigurationTests`
cover both.
