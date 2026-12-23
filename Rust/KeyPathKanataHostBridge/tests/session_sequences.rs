#![cfg(all(feature = "passthru-output-spike", target_os = "macos"))]
use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
use kanata_state_machine::{Kanata, OsCode, ValidatedArgs};

// Each test binary has its own Kanata capture table. This read-only fixture is
// generated and checked by ConfigGoldenFileTests.testSequences_Golden.
#[test]
fn generated_and_handwritten_sequences_share_a_trigger() {
    use OsCode::*;
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../Tests/KeyPathTests/Integration/GoldenConfigs/sequences.kbd");
    let (tx, rx) = std::sync::mpsc::channel();
    let runtime = Kanata::new_with_output_channel_and_input_policy(
        &ValidatedArgs {
            paths: vec![path],
            tcp_server_address: None,
            nodelay: true,
        },
        Some(tx),
        None,
    )
    .unwrap();
    let input = |key, value| {
        let mut k = runtime.lock();
        k.handle_input_event(&KeyEvent::new(key, value)).unwrap();
        k.tick_ms(8, &None).unwrap();
    };
    let tap = |key| {
        input(key, KeyValue::Press);
        input(key, KeyValue::Release);
    };
    let wait = |ms| runtime.lock().tick_ms(ms, &None).unwrap();
    let presses = || {
        rx.try_iter()
            .filter(|e| e.value != 0)
            .map(|e| e.code)
            .collect::<Vec<_>>()
    };
    let prefix = || {
        tap(KEY_F17);
        tap(KEY_SPACE);
    };
    const LEFT: u32 = 80;
    const H: u32 = 11;
    const N: u32 = 17;
    const F4: u32 = 61;

    prefix();
    tap(KEY_N);
    tap(KEY_H);
    tap(KEY_H);
    assert_eq!(presses(), [LEFT, H]);

    prefix();
    tap(KEY_P);
    assert_eq!(presses(), [F4]);

    prefix();
    tap(KEY_Q);
    tap(KEY_H);
    assert_eq!(presses(), [H]);

    prefix();
    wait(600);
    tap(KEY_N);
    tap(KEY_H);
    assert_eq!(presses(), [N, H]);

    prefix();
    tap(KEY_N);
    wait(5100);
    tap(KEY_H);
    assert_eq!(presses(), [H]);

    input(KEY_SPACE, KeyValue::Press);
    wait(225);
    tap(KEY_H);
    input(KEY_SPACE, KeyValue::Release);
    tap(KEY_H);
    assert_eq!(presses(), [LEFT, H]);
    assert_eq!(runtime.lock().layout.b().keycodes().count(), 0);
}
