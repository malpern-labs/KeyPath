#![cfg(all(feature = "passthru-output-spike", target_os = "macos"))]
use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
use kanata_state_machine::{Kanata, OsCode, ValidatedArgs};

// Separate test executable because the embedded engine owns a process-wide capture table.
#[test]
fn session_repeat_has_one_owner_and_does_not_replay_lost_time() {
    let path = std::env::temp_dir().join(format!(
        "kp-repeat-{}-{}.kbd",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::write(&path,"(defcfg managed-repeat yes managed-repeat-unlisted no)(defrepeat (bspc 210 20))(defsrc bspc a b)(deflayer base bspc a bspc)").unwrap();
    let (tx, rx) = std::sync::mpsc::channel();
    let runtime = Kanata::new_with_output_channel_and_input_policy(
        &ValidatedArgs {
            paths: vec![path.clone()],
            tcp_server_address: None,
            nodelay: true,
        },
        Some(tx),
        None,
    )
    .unwrap();
    std::fs::remove_file(path).unwrap();
    let mut k = runtime.lock();
    for (key, ms, n, stalled, expected) in [
        (OsCode::KEY_BACKSPACE, 67, 0, false, (1, 0)),
        (OsCode::KEY_BACKSPACE, 379, 4, false, (10, 0)),
        (OsCode::KEY_BACKSPACE, 659, 13, false, (24, 0)),
        (OsCode::KEY_B, 659, 13, false, (24, 0)),
        (OsCode::KEY_A, 659, 13, false, (1, 13)),
        (OsCode::KEY_BACKSPACE, 2800, 0, true, (1, 0)),
    ] {
        k.handle_input_event(&KeyEvent::new(key, KeyValue::Press))
            .unwrap();
        if stalled {
            k.tick_elapsed(ms, &None).unwrap();
        } else {
            for tick in 0..ms {
                if tick >= 253 && (tick - 253) % 33 == 0 && (tick - 253) / 33 < n {
                    k.handle_input_event(&KeyEvent::new(key, KeyValue::Repeat))
                        .unwrap();
                }
                k.tick_elapsed(1, &None).unwrap();
            }
        }
        k.handle_input_event(&KeyEvent::new(key, KeyValue::Release))
            .unwrap();
        k.tick_ms(500, &None).unwrap();
        let mut counts = [0; 3];
        for e in rx.try_iter() {
            counts[e.value as usize] += 1;
        }
        println!("ms={ms} hardware={n} output up/down/repeat={counts:?}");
        assert_eq!((counts[1], counts[2]), expected);
        assert!(counts[0] >= counts[1]);
    }
}
